defmodule Akshually.Reviewing.Sessions do
  @moduledoc """
  Local Session lifecycle, Changeset computation, Thread reanchoring, and viewed-file
  tracking. `Akshually.Reviewing` delegates here.
  """

  require Ash.Query

  alias Akshually.Changeset
  alias Akshually.Config
  alias Akshually.Forge
  alias Akshually.Git
  alias Akshually.PubSub
  alias Akshually.Reviewing
  alias Akshually.Reviewing.Anchor
  alias Akshually.Reviewing.PullRequests
  alias Akshually.Reviewing.Reanchor
  alias Akshually.Reviewing.Round
  alias Akshually.Reviewing.Session
  alias Akshually.Reviewing.Thread
  alias Akshually.Reviewing.ViewedFile

  @doc """
  The Session for the agent's `review` call in `cwd`: the current one for the repository's
  branch, or a new one when there is none.

  The current one is a Session that is open, or that ended and whose outcome the agent has
  not acknowledged yet, so an outcome is never lost. Blocks on `git`. Errors when `cwd` is
  not in a git repository.

  Options say which local work is reviewed (see `Akshually.Changeset`): `:base`, `:range`
  and `:untracked`, which the Session keeps for as long as it is open. A call that attaches
  to an open Session replaces them with its own. Options that can't be used (a ref that
  doesn't exist, a base together with a range) are an error, and no Session is opened. So is
  a config file that can't be used, since the Session could never show its Changeset.

  `:claim` is a function called with an open Session before a call that attaches to it
  replaces its options; when it answers an error, that is the result and the Session is left
  as it was. The socket uses it to refuse a second waiting call.
  """
  @spec request_review(Path.t(), keyword()) :: {:ok, Session.t()} | {:error, term()}
  def request_review(cwd, opts \\ []) do
    options = %{base_ref: opts[:base], range: opts[:range], untracked: opts[:untracked]}

    with {:ok, repo} <- Git.toplevel(cwd),
         {:ok, branch} <- Git.branch(repo),
         :ok <- Changeset.validate(repo, Keyword.take(opts, [:base, :range])),
         {:ok, _settings} <- settings() do
      with_branch_lock(repo, branch, fn ->
        find_or_open_local(repo, branch, options, opts[:claim])
      end)
    end
  end

  @doc """
  Serialises find-or-open operations for a `{repo, branch}` pair so concurrent calls cannot
  open two Sessions on the same branch.
  """
  @spec with_branch_lock(Path.t(), String.t(), (-> result)) :: result when result: var
  def with_branch_lock(repo, branch, fun) do
    lock = {{Reviewing, :branch, repo, branch}, self()}
    :global.trans(lock, fun, [node()], :infinity)
  end

  @doc "Loads the user settings or returns a formatted error message."
  @spec settings() :: {:ok, Config.Settings.t()} | {:error, String.t()}
  def settings do
    case Config.load_settings() do
      {:ok, settings} -> {:ok, settings}
      {:error, error} -> {:error, Reviewing.message(error)}
    end
  end

  @doc """
  The agent's `start`: snapshots the working tree of the repository containing `cwd` as the
  Session base of its branch, so the Review that follows shows only the changes made after
  it. It is kept until the Session on that branch ends and the agent has its outcome.
  Blocks on `git`.
  """
  @spec start(Path.t()) :: :ok | {:error, String.t() | Exception.t()}
  def start(cwd) do
    with {:ok, repo} <- Git.toplevel(cwd),
         {:ok, branch} <- Git.branch(repo),
         {:ok, tree} <- Changeset.snapshot(repo),
         {:ok, _base} <- Reviewing.record_session_base(repo, branch, tree) do
      :ok
    end
  end

  @doc """
  The Changeset of `session`, computed from git now: it is never stored, so it follows the
  work as it changes. It is made of what the agent's latest `review` call asked for, and
  of untracked files as the human's `untracked` setting says when the call didn't. Blocks
  on `git` for local Sessions and on the Forge for Pull Requests.

  `view` says which changes: `:full` (the default) is all of what the review is about, which
  after the agent's `start` is what changed since it; `:whole_branch` is the whole branch
  whatever `start` was; `:since_last_round` is what changed since the last Round handed over.
  """
  @spec changeset(Session.t(), :full | :since_last_round | :whole_branch) ::
          {:ok, Changeset.t()} | {:error, String.t()}
  def changeset(session, view \\ :full)

  # A Pull Request's is the Forge's, at the head its Review was pinned to, and blocks on the
  # network. There are no Rounds on it to show the changes since.
  def changeset(%Session{source: :pull_request} = session, _view) do
    with {:ok, host, pr} <- PullRequests.forge_pull_request(session),
         {:ok, changeset} <- Forge.changeset(host, pr) do
      {:ok, changeset}
    else
      {:error, reason} -> {:error, PullRequests.forge_message(reason)}
    end
  end

  def changeset(%Session{repo: repo} = session, view) do
    with {:ok, settings} <- settings(),
         {:ok, base} <- Reviewing.get_session_base(repo, session.branch),
         [review | _] <- Reviewing.reviews(session) do
      Changeset.local(repo,
        base: review.base_ref,
        range: review.range,
        untracked: if(is_nil(review.untracked), do: settings.untracked, else: review.untracked),
        since: since(view, session, base)
      )
    end
  end

  @doc """
  The tree of the work on disk now, to tell whether a Changeset read earlier (its `tree`) is
  still what the work is: much cheaper than reading the Changeset again. `{:ok, nil}` for a
  Session reviewing a commit range, which the disk doesn't change.
  """
  @spec work_tree(Session.t()) :: {:ok, String.t() | nil} | {:error, String.t()}
  def work_tree(%Session{repo: repo} = session) do
    case Reviewing.reviews(session) do
      [%{range: range} | _] when not is_nil(range) -> {:ok, nil}
      _branch -> Changeset.snapshot(repo)
    end
  end

  @doc """
  Whether the agent's `start` left a Session base for the branch of `session`, so there is a
  whole branch to see besides what changed since `start`.
  """
  @spec session_base?(Session.t()) :: boolean()
  def session_base?(%Session{source: :local, repo: repo, branch: branch}),
    do: match?({:ok, %{}}, Reviewing.get_session_base(repo, branch))

  def session_base?(%Session{}), do: false

  @doc """
  The tree of the Changeset the human had in front of them when they handed over the latest
  Round of `session`, or `nil` when there is no Round (or none that kept it). The changes
  since the last Round are the Changeset against it.
  """
  @spec last_round_tree(Session.t()) :: String.t() | nil
  def last_round_tree(%Session{id: id}) do
    Round
    |> Ash.Query.filter(session_id == ^id)
    |> Ash.Query.sort(number: :desc)
    |> Ash.Query.limit(1)
    |> Ash.read_one!()
    |> case do
      nil -> nil
      round -> round.tree
    end
  end

  @doc """
  The Threads of `session` follow their code to where it is in the Changeset now, or become
  Outdated when it is gone (and are placed again if it comes back), as the Rust core's
  `reanchor` does. They are anchored in the full Changeset, whatever view the Window shows.
  Once done, the Window is told to show the new Changeset: `by` says who asked, the `:human`
  (a reload) or the `:agent` (a `review` call).
  """
  @spec reanchor(Session.t(), :human | :agent) :: :ok | {:error, String.t()}
  def reanchor(%Session{} = session, by) do
    with {:ok, changeset} <- changeset(session),
         {:ok, moves} <- locate_all(Reviewing.threads(session), changeset) do
      Enum.each(moves, &move/1)

      PubSub.broadcast("session:" <> session.id, "changeset", %{by: by})
      :ok
    end
  end

  @doc """
  The paths of `session`'s files ticked as viewed that still are: a tick whose file changed
  since is dropped here, and for good. `changeset` is any view of the Changeset: a file has the
  same fingerprint in all of them. Blocks on `git`.
  """
  @spec viewed_paths(Session.t(), Changeset.t()) :: MapSet.t(String.t())
  def viewed_paths(%Session{id: id}, changeset) do
    ViewedFile
    |> Ash.Query.for_read(:for_session, %{session_id: id})
    |> Ash.read!()
    |> Enum.reduce(MapSet.new(), fn tick, paths ->
      if tick.fingerprint == Changeset.fingerprint(changeset, tick.path) do
        MapSet.put(paths, tick.path)
      else
        Ash.destroy!(tick)
        paths
      end
    end)
  end

  @doc "Ticks `path` of `changeset` as viewed, as the file is now. Blocks on `git`."
  @spec mark_viewed(Session.t(), Changeset.t(), String.t()) :: :ok
  def mark_viewed(%Session{id: id}, changeset, path) do
    ViewedFile
    |> Ash.Changeset.for_create(:tick, %{
      session_id: id,
      path: path,
      fingerprint: Changeset.fingerprint(changeset, path)
    })
    |> Ash.create!()

    :ok
  end

  @doc "Unticks `path`."
  @spec unmark_viewed(Session.t(), String.t()) :: :ok
  def unmark_viewed(%Session{id: id}, path) do
    ViewedFile
    |> Ash.Query.filter(session_id == ^id and path == ^path)
    |> Ash.read!()
    |> Enum.each(&Ash.destroy!/1)
  end

  defp find_or_open_local(repo, branch, options, claim) do
    case Reviewing.current_session(repo, branch) do
      {:ok, nil} ->
        Reviewing.open_session(Map.merge(options, %{repo: repo, branch: branch, agent: :author}))

      {:ok, %Session{ending: nil} = session} ->
        attach(session, options, claim)

      {:ok, session} ->
        {:ok, session}

      {:error, error} ->
        {:error, error}
    end
  end

  defp attach(session, options, nil), do: Reviewing.request_again(session, options)

  defp attach(session, options, claim) do
    with :ok <- claim.(session), do: Reviewing.request_again(session, options)
  end

  # What the Changeset shows the changes since: the Changeset the last Round was handed over
  # with in that view, else the Session base, if there is one.
  defp since(:since_last_round, session, base) do
    case last_round_tree(session) do
      nil -> base && base.tree
      tree -> tree
    end
  end

  defp since(:full, _session, base), do: base && base.tree

  # The whole branch, whatever the agent's `start` snapshotted.
  defp since(:whole_branch, _session, _base), do: nil

  # Where each Thread goes. A file the Forge can't give is no reason to Outdate anything: the
  # Threads stay as they were, and the error says why.
  defp locate_all(threads, changeset) do
    Enum.reduce_while(threads, {:ok, []}, fn thread, {:ok, moves} ->
      case follow(thread, changeset) do
        {:error, message} -> {:halt, {:error, message}}
        nil -> {:cont, {:ok, moves}}
        move -> {:cont, {:ok, [move | moves]}}
      end
    end)
  end

  # The replies in a Thread of the Forge go where the Forge's Thread is, which is not ours to move.
  defp follow(%Thread{forge_id: id}, _changeset) when is_binary(id), do: nil

  defp follow(thread, changeset) do
    with {:ok, place} <- locate(thread, changeset) do
      {start, last, outdated} =
        case place do
          {start, last} -> {start, last, false}
          :kept -> {thread.start_line, thread.end_line, false}
          :gone -> {thread.start_line, thread.end_line, true}
        end

      if {start, last, outdated} != {thread.start_line, thread.end_line, thread.outdated},
        do: {thread, %{start_line: start, end_line: last, outdated: outdated}}
    end
  end

  defp move({thread, attrs}),
    do: thread |> Ash.Changeset.for_update(:reanchor, attrs) |> Ash.update!()

  # A File Thread goes Outdated only when its file leaves the Changeset, a Review Thread never.
  defp locate(%Thread{kind: :review}, _changeset), do: {:ok, :kept}

  defp locate(%Thread{kind: :file, path: path}, changeset),
    do: {:ok, if(Enum.any?(changeset.files, &(&1.path == path)), do: :kept, else: :gone)}

  defp locate(%Thread{kind: :lines} = thread, changeset) do
    case Enum.find(changeset.files, &(&1.path == thread.path)) do
      nil -> {:ok, :gone}
      file -> locate_lines(thread, changeset, file)
    end
  end

  defp locate_lines(%Thread{side: :old}, _changeset, %{status: :added}), do: {:ok, :gone}
  defp locate_lines(%Thread{side: :new}, _changeset, %{status: :deleted}), do: {:ok, :gone}

  defp locate_lines(thread, changeset, file) do
    case Anchor.side_text(changeset, file, thread.side) do
      {:ok, text} -> {:ok, Reanchor.locate(thread.excerpt, text, thread.start_line) || :gone}
      # A Forge's file that can't be downloaded says nothing about the code; git's own
      # missing side does.
      {:error, message} when is_function(changeset.read) -> {:error, message}
      {:error, _missing_in_git} -> {:ok, :gone}
    end
  end
end
