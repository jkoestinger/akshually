defmodule Akshually.Reviewing do
  @moduledoc """
  The Ash domain for reviewing: Sessions and their Reviews (Rounds, Threads and Comments
  come in later slices).

  Its code interface is the single entry point to the review logic. LiveView and the
  socket call it and never touch the repo or the database. State changes only through its
  actions, named after the glossary's verbs.
  """

  use Ash.Domain, otp_app: :akshually

  alias Akshually.Changeset
  alias Akshually.Forge
  alias Akshually.Forge.PullRequest
  alias Akshually.Git
  alias Akshually.Reviewing.Anchor
  alias Akshually.Reviewing.Comment
  alias Akshually.Reviewing.CommentRules
  alias Akshually.Reviewing.Drafts
  alias Akshually.Reviewing.Publishing
  alias Akshually.Reviewing.Reanchor
  alias Akshually.Reviewing.Review
  alias Akshually.Reviewing.Round
  alias Akshually.Reviewing.Session
  alias Akshually.Reviewing.SessionBase
  alias Akshually.Reviewing.Thread
  alias Akshually.Reviewing.ThreadRules
  alias Akshually.Reviewing.ViewedFile

  require Ash.Query

  resources do
    resource Session do
      define :open_session, action: :open
      define :request_again, action: :request_again

      define :current_session,
        action: :current,
        args: [:repo, :branch],
        get?: true,
        not_found_error?: false

      define :get_session, action: :get, args: [:id], get?: true
      define :list_sessions, action: :listed
      define :pull_request_sessions, action: :for_pull_request, args: [:host, :number]
      define :create_pull_request_session, action: :open_pull_request
      define :approve, action: :approve
      define :abandon, action: :abandon
      define :acknowledge, action: :acknowledge
    end

    resource Review

    resource Thread do
      define :get_thread, action: :read, get_by: [:id]
    end

    resource Comment do
      define :get_comment, action: :read, get_by: [:id]
    end

    resource Round

    resource ViewedFile

    resource SessionBase do
      define :record_session_base, action: :record, args: [:repo, :branch, :tree]

      define :get_session_base,
        action: :for_branch,
        args: [:repo, :branch],
        get?: true,
        not_found_error?: false

      define :discard_session_base, action: :destroy
    end
  end

  @typedoc "How a Session ended, as the agent's `review` call receives it."
  @type outcome :: :approved | :abandoned | :closed | :published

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
  @spec request_review(Path.t(), keyword()) ::
          {:ok, Session.t()} | {:error, term()}
  def request_review(cwd, opts \\ []) do
    options = %{base_ref: opts[:base], range: opts[:range], untracked: opts[:untracked]}

    with {:ok, repo} <- Git.toplevel(cwd),
         {:ok, branch} <- Git.branch(repo),
         :ok <- Changeset.validate(repo, Keyword.take(opts, [:base, :range])),
         {:ok, _settings} <- settings() do
      case current_session(repo, branch) do
        {:ok, nil} ->
          open_session(Map.merge(options, %{repo: repo, branch: branch, agent: :author}))

        {:ok, %Session{ending: nil} = session} ->
          attach(session, options, opts[:claim])

        {:ok, session} ->
          {:ok, session}

        {:error, error} ->
          {:error, error}
      end
    end
  end

  defp attach(session, options, nil), do: request_again(session, options)

  defp attach(session, options, claim) do
    with :ok <- claim.(session), do: request_again(session, options)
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
         {:ok, _base} <- record_session_base(repo, branch, tree) do
      :ok
    end
  end

  @doc "How `session` ended, or `nil` while it is open."
  @spec outcome(Session.t()) :: outcome() | nil
  def outcome(%Session{ending: ending}), do: ending

  @doc "The Reviews of `session`."
  @spec reviews(Session.t()) :: [Review.t()]
  def reviews(%Session{} = session), do: session |> Ash.load!(:reviews) |> Map.fetch!(:reviews)

  @doc """
  The Changeset of `session`, computed from git now: it is never stored, so it follows the
  work as it changes. It is made of what the agent's latest `review` call asked for, and
  of untracked files as the human's `untracked` setting says when the call didn't. Blocks
  on `git`.
  """
  @spec changeset(Session.t(), :full | :since_last_round) ::
          {:ok, Changeset.t()} | {:error, String.t()}
  def changeset(session, view \\ :full)

  # A Pull Request's is the Forge's, at the head its Review was pinned to, and blocks on the
  # network. There are no Rounds on it to show the changes since.
  def changeset(%Session{source: :pull_request} = session, _view) do
    with {:ok, host, pr} <- forge_pull_request(session),
         {:ok, changeset} <- Forge.changeset(host, pr) do
      {:ok, changeset}
    else
      {:error, reason} -> {:error, forge_message(reason)}
    end
  end

  def changeset(%Session{repo: repo} = session, view) do
    with {:ok, settings} <- settings(),
         {:ok, base} <- get_session_base(repo, session.branch),
         [review | _] <- reviews(session) do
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
    case reviews(session) do
      [%{range: range} | _] when not is_nil(range) -> {:ok, nil}
      _branch -> Changeset.snapshot(repo)
    end
  end

  # --- Pull Requests ---

  @doc """
  Opens a Session on the Pull Request at `url`, or returns the one already open on it, which
  any page of the same Pull Request names. The Pull Request is fetched from its Forge first
  (nothing is stored when that fails), and the Session's Review is pinned to the head the
  Forge had then. Blocks on the network.

  The error says what to check: the URL, the credentials, the network.
  """
  @spec open_pull_request(String.t(), keyword()) :: {:ok, Session.t()} | {:error, String.t()}
  def open_pull_request(url, opts \\ []) do
    with {:ok, {host, place}} <- Forge.locate(url) do
      case open_on(host, place, opts[:agent]) do
        {:ok, session} -> {:ok, session}
        {:error, reason} -> {:error, forge_message(reason)}
      end
    end
  end

  # One call at a time per Pull Request: two at once would both find no Session and open two.
  defp open_on(host, place, agent) do
    lock = {{__MODULE__, :open, String.downcase(host.host), place.number}, self()}
    :global.trans(lock, fn -> find_or_open(host, place, agent) end, [node()], :infinity)
  end

  defp find_or_open(host, place, agent) do
    hostname = String.downcase(host.host)

    found =
      hostname
      |> pull_request_sessions!(place.number)
      |> Enum.filter(&(String.downcase(&1.repo) == String.downcase(place.repo)))
      |> Enum.reject(&released?(&1, agent))

    case List.first(found) do
      %Session{} = session ->
        {:ok, session}

      nil ->
        # The network comes before the transaction: SQLite has one writer.
        with {:ok, pr} <- Forge.pull_request(host, place) do
          create_pull_request_session(%{
            repo: pr.repo,
            branch: pr.head_branch || "",
            title: pr.title,
            forge_host: hostname,
            number: pr.number,
            url: pr.url,
            head_sha: pr.head_sha,
            base_sha: pr.base_sha,
            agent: agent
          })
        end
    end
  end

  # An agent opening a Session is not told how an ended one nobody was in ended: that one is let go.
  defp released?(%Session{ending: ending, agent: nil} = session, agent)
       when not is_nil(ending) and not is_nil(agent) do
    session |> Ash.Changeset.for_update(:release) |> Ash.update!()
    true
  end

  defp released?(_session, _agent), do: false

  @doc """
  The human reloads a Pull Request after a push: the Review is pinned to the head the Forge
  has now, and the Threads follow their code or become Outdated, as `reanchor/2` does for
  local work (it says so to the Window). The Forge is asked first, so a failure leaves the
  Session as it was. Blocks on the network.
  """
  @spec reload_pull_request(Session.t(), :human | :agent) :: :ok | {:error, String.t()}
  def reload_pull_request(%Session{source: :pull_request} = session, by) do
    with {:ok, host, pinned} <- forge_pull_request(session),
         {:ok, now} <- Forge.pull_request(host, pinned),
         :ok <- repin(session, now) do
      reanchor(session, by)
    else
      {:error, reason} -> {:error, forge_message(reason)}
    end
  end

  @doc """
  Asks the Forge whether the Pull Request of `session` received a push, or was merged or
  closed, since its Review was pinned. `etag` is the one the last answer came with: the answer
  is `:unchanged` while the Forge says nothing changed since, which costs no rate limit.
  Blocks on the network.
  """
  @spec check_pull_request(Session.t(), String.t() | nil) ::
          {:ok, :unchanged}
          | {:ok, %{pushed?: boolean(), state: :open | :merged | :closed}, String.t() | nil}
          | {:error, String.t()}
  def check_pull_request(%Session{source: :pull_request} = session, etag) do
    with {:ok, host, pinned} <- forge_pull_request(session),
         {:ok, now, etag} <- Forge.update(host, pinned, etag) do
      {:ok, %{pushed?: now.head_sha != pinned.head_sha, state: now.state}, etag}
    else
      {:ok, :unchanged} -> {:ok, :unchanged}
      {:error, reason} -> {:error, forge_message(reason)}
    end
  end

  defp repin(session, pr) do
    [review | _] = reviews(session)

    review
    |> Ash.Changeset.for_update(:repin, %{head_sha: pr.head_sha, base_sha: pr.base_sha})
    |> Ash.update!()

    :ok
  end

  @doc "How `session` is named: its branch for local work, `acme/web #482` for a Pull Request."
  @spec name(Session.t()) :: String.t()
  def name(%Session{source: :pull_request, repo: repo, number: number}), do: "#{repo} ##{number}"
  def name(%Session{branch: branch}), do: branch

  @doc """
  The Threads already on the Pull Request of `session`, from anyone, as the Forge has them
  now, with their Resolved and Outdated states. Blocks on the network, so it is not part of
  `threads/1`; call it from a task.
  """
  @spec remote_threads(Session.t()) :: {:ok, [Forge.RemoteThread.t()]} | {:error, String.t()}
  def remote_threads(%Session{source: :pull_request} = session) do
    with {:ok, host, pr} <- forge_pull_request(session),
         {:ok, threads} <- Forge.threads(host, pr) do
      {:ok, threads}
    else
      {:error, reason} -> {:error, forge_message(reason)}
    end
  end

  def remote_threads(%Session{}), do: {:ok, []}

  # The Pull Request as the Session's Review pinned it.
  defp forge_pull_request(session) do
    [review | _] = reviews(session)

    with {:ok, host} <- Forge.host(session.forge_host) do
      {:ok, host,
       %PullRequest{
         host: session.forge_host,
         repo: session.repo,
         number: session.number,
         url: session.url,
         title: session.title,
         head_branch: session.branch,
         head_sha: review.head_sha,
         base_sha: review.base_sha
       }}
    end
  end

  defp forge_message(reason) when is_tuple(reason), do: Forge.error_message(reason)
  defp forge_message(error), do: message(error)

  # What the Changeset shows the changes since: the Changeset the last Round was handed over
  # with in that view, else the Session base, if there is one.
  defp since(:since_last_round, session, base) do
    case last_round_tree(session) do
      nil -> base && base.tree
      tree -> tree
    end
  end

  defp since(:full, _session, base), do: base && base.tree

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
    with {:ok, changeset} <- changeset(session) do
      for thread <- threads(session), do: follow(thread, changeset)

      AkshuallyWeb.Endpoint.broadcast("session:" <> session.id, "changeset", %{by: by})
      :ok
    end
  end

  # The replies in a Thread of the Forge go where the Forge's Thread is, which is not ours to move.
  defp follow(%Thread{forge_id: id}, _changeset) when is_binary(id), do: :ok

  defp follow(thread, changeset) do
    {start, last, outdated} =
      case locate(thread, changeset) do
        {start, last} -> {start, last, false}
        :kept -> {thread.start_line, thread.end_line, false}
        nil -> {thread.start_line, thread.end_line, true}
      end

    if {start, last, outdated} != {thread.start_line, thread.end_line, thread.outdated} do
      thread
      |> Ash.Changeset.for_update(:reanchor, %{
        start_line: start,
        end_line: last,
        outdated: outdated
      })
      |> Ash.update!()
    end
  end

  # A File Thread goes Outdated only when its file leaves the Changeset, a Review Thread never.
  defp locate(%Thread{kind: :review}, _changeset), do: :kept

  defp locate(%Thread{kind: :file, path: path}, changeset),
    do: if(Enum.any?(changeset.files, &(&1.path == path)), do: :kept)

  defp locate(%Thread{kind: :lines} = thread, changeset) do
    with %{} = file <- Enum.find(changeset.files, &(&1.path == thread.path)),
         {:ok, text} <- Anchor.side_text(changeset, file, thread.side) do
      Reanchor.locate(thread.excerpt, text, thread.start_line)
    else
      _gone -> nil
    end
  end

  defp settings do
    case Akshually.Config.load_settings() do
      {:ok, settings} -> {:ok, settings}
      {:error, error} -> {:error, message(error)}
    end
  end

  # An Ash error wraps the one message the settings gave; the wrapper's own text is noise.
  defp message(%{errors: [first | _]}), do: Exception.message(first)
  defp message(error), do: Exception.message(error)

  # --- Publish ---

  @doc """
  What Publish would do on the Pull Request of `session` now, for the Publish dialog: where
  the review goes, the Verdicts the Forge takes, and the Drafts sent and left out. Blocks on
  the Forge, which says who the human is and who wrote the Pull Request.
  """
  @spec publish_plan(Session.t()) :: {:ok, Publishing.Plan.t()} | {:error, String.t()}
  def publish_plan(%Session{id: id}) do
    session = Ash.get!(Session, id)

    with :ok <- publishable(session),
         {:ok, host, pr, own?} <- publishing_context(session),
         {:ok, verdicts} <- forge_call(Forge.verdicts(host, pr, own?)) do
      {:ok, plan(session, host, own?, verdicts)}
    end
  end

  defp plan(session, host, own?, verdicts) do
    %{kept: kept, discarded: discarded} = Publishing.sort(threads(session))

    %Publishing.Plan{
      host: host.host,
      reference: name(session),
      own?: own?,
      verdicts: verdicts,
      kept: kept,
      discarded: discarded
    }
  end

  @doc """
  The human Publishes the Drafts that are kept (`publish_plan/1`) and the `summary` (markdown,
  may be empty) with `verdict` to the Pull Request of `session`, as one review. The Session
  then ends as Published, its Review has the Verdict, and the Drafts sent are Published
  Comments that take no more edits.

  Errors, saying why and changing nothing, when the Session is local work or has ended, a
  Publish of it is under way, the Forge doesn't take the Verdict (your own Pull Request takes
  feedback only), the review is empty and not an approval, or the Forge refuses it: new
  commits on the Pull Request, say. Blocks on the Forge, outside any transaction.
  """
  @spec publish(Session.t(), Forge.Review.verdict(), String.t()) ::
          {:ok, Session.t()} | {:error, String.t()}
  def publish(%Session{id: id}, verdict, summary) do
    # Held for the Forge's whole answer: the Window's double click, or two Windows.
    result =
      :global.trans(
        {{__MODULE__, id}, self()},
        fn -> do_publish(id, verdict, summary) end,
        [node()],
        0
      )

    if result == :aborted, do: {:error, "this Session is being published"}, else: result
  end

  defp do_publish(id, verdict, summary) do
    session = Ash.get!(Session, id)

    with :ok <- publishable(session),
         {:ok, host, pr, own?} <- publishing_context(session),
         {:ok, offered} <- forge_call(Forge.verdicts(host, pr, own?)),
         :ok <- offered?(offered, verdict),
         %{kept: kept} = plan = plan(session, host, own?, offered),
         review = Publishing.review(verdict, summary, plan.kept),
         :ok <- not_empty(review),
         {:ok, url} <- forge_call(Forge.publish(host, pr, review)) do
      record_publication(session, verdict, url, kept)
    end
  end

  defp record_publication(session, verdict, url, kept) do
    ids = for {_thread, comments} <- kept, comment <- comments, do: comment.id

    session
    |> Ash.Changeset.for_update(:publish, %{verdict: verdict, url: url, comment_ids: ids})
    |> Ash.update()
    |> case do
      {:ok, session} -> {:ok, session}
      {:error, error} -> {:error, message(error)}
    end
  end

  defp publishable(%Session{source: :local}),
    do: {:error, "only a Pull Request is published: local work ends with a Verdict"}

  defp publishable(%Session{ending: :published}),
    do: {:error, "this Pull Request is Published already: it takes no more Drafts or Publish"}

  defp publishable(%Session{ending: nil}), do: :ok
  defp publishable(%Session{}), do: {:error, "this Session has ended"}

  defp offered?(offered, verdict) do
    if verdict in offered,
      do: :ok,
      else: {:error, "the Forge doesn't accept the Verdict #{verdict_name(verdict)} here"}
  end

  defp verdict_name(verdict), do: verdict |> Atom.to_string() |> String.replace("_", " ")

  defp not_empty(%Forge.Review{verdict: :approve}), do: :ok

  defp not_empty(review) do
    if Publishing.empty?(review),
      do: {:error, "only an approval can be published without a summary or a Comment"},
      else: :ok
  end

  # The host, the Pull Request as the Session pinned it (with its author, as the Forge has it
  # now) and whether the human wrote it.
  defp publishing_context(session) do
    with {:ok, host, pinned} <- forge_pull_request(session),
         {:ok, now} <- forge_call(Forge.pull_request(host, pinned)),
         {:ok, viewer} <- forge_call(Forge.viewer(host)) do
      own? = String.downcase(viewer) == String.downcase(now.author || "")
      {:ok, host, %{pinned | author: now.author}, own?}
    end
  end

  defp forge_call({:error, reason}) when is_tuple(reason), do: {:error, forge_message(reason)}
  defp forge_call({:error, message}) when is_binary(message), do: {:error, message}
  defp forge_call(ok), do: ok

  @doc """
  The Verdict and the Forge's page of the review `session` was Published with, or `nil` when
  it wasn't.
  """
  @spec publication(Session.t()) :: %{verdict: Forge.Review.verdict(), url: String.t()} | nil
  def publication(%Session{ending: :published} = session) do
    [review | _] = reviews(session)
    %{verdict: review.verdict, url: review.published_url}
  end

  def publication(%Session{}), do: nil

  @doc """
  The ending of `session` as the agent's `review` call receives it: its outcome, and for a
  Published one the Verdict and the review's page (`akshually-core`'s `Outcome::Published`).
  """
  @spec wire_ending(Session.t(), outcome()) :: map()
  def wire_ending(%Session{} = session, :published) do
    %{verdict: verdict, url: url} = publication(session)
    %{outcome: :published, verdict: verdict, url: url}
  end

  def wire_ending(%Session{}, outcome), do: %{outcome: outcome}

  @doc "Whether `comment` is a Draft: no Round carried it and no Publish sent it."
  @spec draft?(Comment.t()) :: boolean()
  defdelegate draft?(comment), to: Drafts

  @doc "Whether `thread`, whose Comments are loaded, is more than the human's Drafts."
  @spec sent?(Thread.t()) :: boolean()
  defdelegate sent?(thread), to: ThreadRules

  @doc "Splits what the human wrote into the Comment's body and the code it suggests, if any."
  @spec read_suggestion(String.t()) :: {String.t(), String.t() | nil}
  defdelegate read_suggestion(text), to: Akshually.Reviewing.SuggestionMarkdown, as: :read

  @doc "The text the human edits for a Comment: its body, with its suggestion written in."
  @spec write_suggestion(String.t(), String.t() | nil) :: String.t()
  defdelegate write_suggestion(body, suggestion),
    to: Akshually.Reviewing.SuggestionMarkdown,
    as: :write

  # --- Threads, Comments and Rounds ---

  @doc "Whose move `session` waits on, as of when it was read."
  @spec turn(Session.t()) :: :human | :agent
  def turn(%Session{turn: turn}), do: turn

  @doc """
  The human starts a Thread on `session` at `anchor` with a first Comment in markdown, a
  Draft; `suggestion` is code proposed for new-side lines. Reads the anchored code from git.

  Errors when the Comment is empty, takes a suggestion where it can't, the Anchor doesn't
  fit the Changeset, or the Session has ended.
  """
  @spec start_thread(Session.t(), Anchor.t(), String.t(), String.t() | nil) ::
          {:ok, Thread.t()} | {:error, Exception.t()}
  def start_thread(%Session{id: id}, anchor, body, suggestion \\ nil),
    do: start_thread(id, anchor, body, suggestion, :human)

  defp start_thread(session_id, anchor, body, suggestion, by) do
    Thread
    |> Ash.Changeset.for_create(:start, %{
      session_id: session_id,
      anchor: anchor,
      body: body,
      suggestion: suggestion,
      by: by
    })
    |> Ash.create()
  end

  # --- Viewed files ---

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

  @doc """
  The agent, as co-Reviewer of the Pull Request at `url`, adds a Draft at `anchor` for the
  human to keep, edit, discard or question; `suggestion` is code proposed for new-side lines.
  Opens the Pull Request's Session if it isn't open, in the agent's Turn, and takes the human's
  Turn from nobody. Errors when the Anchor isn't in the Changeset, the Comment is empty or
  takes no suggestion there, or the Session has ended. Blocks on the Forge.
  """
  @spec agent_draft(String.t(), Anchor.t(), String.t(), String.t() | nil) ::
          {:ok, Thread.t()} | {:error, String.t() | Exception.t()}
  def agent_draft(url, anchor, body, suggestion \\ nil) do
    with {:ok, session} <- open_co_review(url) do
      start_thread(session.id, anchor, body, suggestion, :agent)
    end
  end

  @doc """
  The agent, as co-Reviewer of the local work on the branch `cwd` is on, adds a Draft at
  `anchor` for the human to keep, edit, discard or question; `suggestion` is code proposed for
  new-side lines. Opens the branch's Session if it isn't open, in the agent's Turn. Errors when
  `cwd` is not in a repository, the Anchor isn't in the Changeset, the Comment is empty or
  takes no suggestion there, the Session has ended, or its Author is another agent.
  """
  @spec agent_draft_local(Path.t(), Anchor.t(), String.t(), String.t() | nil) ::
          {:ok, Thread.t()} | {:error, term()}
  def agent_draft_local(cwd, anchor, body, suggestion \\ nil) do
    with {:ok, repo} <- Git.toplevel(cwd),
         {:ok, branch} <- Git.branch(repo),
         {:ok, _settings} <- settings(),
         {:ok, session} <- open_local_co_review(repo, branch) do
      start_thread(session.id, anchor, body, suggestion, :agent)
    end
  end

  defp open_local_co_review(repo, branch) do
    case current_session(repo, branch) do
      {:ok, nil} -> open_session(%{repo: repo, branch: branch, agent: :co_reviewer})
      {:ok, %Session{ending: nil} = session} -> join(session, :co_reviewer)
      # An ended one is kept for the agent to be told how: it joins nothing.
      {:ok, session} -> {:ok, session}
      {:error, error} -> {:error, error}
    end
  end

  @doc """
  The Session of the agent's `review --pr` call on the Pull Request at `url`: opened if it isn't
  yet (in the agent's Turn), the agent in it as co-Reviewer. Blocks on the Forge.
  """
  @spec open_co_review(String.t()) :: {:ok, Session.t()} | {:error, String.t() | Exception.t()}
  def open_co_review(url) do
    case open_pull_request(url, agent: :co_reviewer) do
      # An ended one is kept for the agent to be told how: it joins nothing.
      {:ok, %Session{ending: nil} = session} -> join(session, :co_reviewer)
      other -> other
    end
  end

  @doc """
  The agent joins `session` in `role`. Errors when the Session has ended or another agent is in it
  in another role.
  """
  @spec join(Session.t(), :author | :co_reviewer) :: {:ok, Session.t()} | {:error, Exception.t()}
  def join(%Session{id: id}, role) do
    Session |> Ash.get!(id) |> Ash.Changeset.for_update(:join, %{role: role}) |> Ash.update()
  end

  @doc "Whether `comment` is a co-Reviewer's Draft the human hasn't kept, edited or discarded yet."
  @spec agent_draft?(Comment.t()) :: boolean()
  defdelegate agent_draft?(comment), to: Drafts

  @doc """
  The human writes a reply Draft in `remote`, a Thread already on the Pull Request's Forge.
  Every reply in it goes in one Thread of the Session, opened by the first and numbered like
  the others; Publish sends them as replies in the Forge's Thread. Errors when the reply is
  empty, the Session is not a Pull Request or has ended.
  """
  @spec reply_in_forge_thread(Session.t(), Forge.RemoteThread.t(), String.t()) ::
          {:ok, Thread.t()} | {:error, Exception.t()}
  def reply_in_forge_thread(%Session{id: id}, %Forge.RemoteThread{} = remote, body) do
    existing =
      Thread
      |> Ash.Query.filter(session_id == ^id and forge_id == ^remote.id)
      |> Ash.read_one!()

    case existing do
      nil ->
        Thread
        |> Ash.Changeset.for_create(:reply_in_forge_thread, %{
          session_id: id,
          remote: remote,
          body: body
        })
        |> Ash.create()

      %Thread{} = thread ->
        reply_again(thread, body)
    end
  end

  defp reply_again(thread, body) do
    with :ok <- Drafts.check_open(thread.session_id),
         :ok <- CommentRules.check(%{kind: :file}, body, nil),
         {:ok, _comment} <-
           Ash.create(
             Comment,
             %{thread_id: thread.id, session_id: thread.session_id, author: :human, body: body},
             action: :write
           ) do
      {:ok, thread}
    else
      {:error, message} when is_binary(message) -> {:error, Ash.Error.to_ash_error(message)}
      {:error, error} -> {:error, error}
    end
  end

  @doc "Every Thread of `session`, by number, with its Comments and whether its Session is open (`open?`)."
  @spec threads(Session.t()) :: [Thread.t()]
  def threads(%Session{} = session) do
    Thread
    |> Ash.Query.filter(session_id == ^session.id)
    |> Ash.Query.sort(number: :asc)
    |> Ash.Query.load([:comments, :open?, :on_pull_request?])
    |> Ash.read!()
  end

  @doc "The Comments of `thread`, oldest first."
  @spec comments(Thread.t()) :: [Comment.t()]
  def comments(%Thread{id: id}) do
    Comment
    |> Ash.Query.filter(thread_id == ^id)
    |> Ash.Query.sort(inserted_at: :asc, id: :asc)
    |> Ash.read!()
  end

  @doc "How the agent and the Window name `thread`: `T1`, `T2`, …"
  @spec thread_id(Thread.t()) :: String.t()
  def thread_id(%Thread{number: number}), do: "T#{number}"

  @doc "The Anchor of `thread`."
  @spec anchor(Thread.t()) :: Anchor.t()
  defdelegate anchor(thread), to: Drafts

  @doc "The human keeps a co-Reviewer's Draft `comment`: it is theirs, and Publish sends it. Errors for any other Comment."
  @spec keep_draft(Comment.t()) :: {:ok, Comment.t()} | {:error, Exception.t()}
  def keep_draft(%Comment{id: id}) do
    Comment |> Ash.get!(id) |> Ash.Changeset.for_update(:keep) |> Ash.update()
  end

  @doc """
  The human rewrites their own Draft `comment`, or a co-Reviewer's, which is then theirs;
  errors once a Round carries it.
  """
  @spec edit_draft(Comment.t(), String.t(), String.t() | nil) ::
          {:ok, Comment.t()} | {:error, Exception.t()}
  def edit_draft(%Comment{id: id}, body, suggestion) do
    Comment
    |> Ash.get!(id)
    |> Ash.Changeset.for_update(:edit, %{body: body, suggestion: suggestion})
    |> Ash.update()
  end

  @doc "The human discards their own Draft `comment`; the one that opened a Thread removes it."
  @spec discard_draft(Comment.t()) :: :ok | {:error, Exception.t()}
  def discard_draft(%Comment{id: id}) do
    Comment |> Ash.get!(id) |> Ash.Changeset.for_destroy(:discard) |> Ash.destroy()
  end

  @doc """
  The human hands every Draft over as the next Round, and the Turn passes to the agent. On a
  Pull Request only the questions on the co-Reviewer's Drafts go: the human's own Drafts wait
  for Publish.
  Errors when there is no Draft, it isn't the human's Turn or the Session has ended.
  """
  @spec hand_over_round(Session.t()) :: {:ok, Round.t()} | {:error, Exception.t()}
  def hand_over_round(%Session{id: id}, tree \\ nil) do
    with {:ok, session} <-
           Session
           |> Ash.get!(id)
           |> Ash.Changeset.for_update(:hand_over_round, %{tree: tree})
           |> Ash.update() do
      {:ok, session.__metadata__.round}
    end
  end

  @doc """
  The human takes the Turn back from an agent that works on, to go on drafting, hand over
  another Round or close the Session. Rounds the agent never got are withdrawn: their
  Comments are Drafts again. Errors unless the Session is open and it is the agent's Turn.
  """
  @spec take_turn_back(Session.t()) :: {:ok, Session.t()} | {:error, Exception.t()}
  def take_turn_back(%Session{id: id}) do
    Session |> Ash.get!(id) |> Ash.Changeset.for_update(:take_turn_back) |> Ash.update()
  end

  @doc """
  How many things handing over now would carry (see `hand_over_round/2`): the human's Drafts, and the Threads they
  reopened. `threads` come from `threads/1`.
  """
  @spec to_hand_over([Thread.t()]) :: non_neg_integer()
  def to_hand_over(threads) do
    Enum.sum(
      for thread <- threads do
        length(Drafts.to_carry(thread)) + if(thread.reopened, do: 1, else: 0)
      end
    )
  end

  @doc """
  The human replies in `thread`, a Draft that goes with the next Round. Errors when the
  Comment is empty, the Thread is still all Drafts, or the Session has ended.
  """
  @spec reply_in_thread(Thread.t(), String.t()) :: {:ok, Comment.t()} | {:error, Exception.t()}
  def reply_in_thread(%Thread{id: id}, body), do: reply(Ash.get!(Thread, id), :human, body)

  @doc "The human marks `thread` Resolved. Errors when it is Resolved already, or is still all Drafts."
  @spec resolve_thread(Thread.t()) :: {:ok, Thread.t()} | {:error, Exception.t()}
  def resolve_thread(%Thread{id: id}), do: resolve(Ash.get!(Thread, id), :human)

  @doc "The human reopens a Resolved `thread`, whoever resolved it. The next Round tells the agent."
  @spec reopen_thread(Thread.t()) :: {:ok, Thread.t()} | {:error, Exception.t()}
  def reopen_thread(%Thread{id: id}) do
    Thread |> Ash.get!(id) |> Ash.Changeset.for_update(:reopen) |> Ash.update()
  end

  @typedoc "Why the agent's `reply` or `resolve` was refused, beside an exception."
  @type agent_error ::
          :ended
          | {:no_session, Path.t(), String.t()}
          | {:unknown_thread, String.t()}

  @doc """
  The agent replies to the Thread `name` (`"T3"`) in the Session of the work in `cwd`. The
  human sees it at once. Only a Thread a Round carried is the agent's to answer.
  """
  @spec agent_reply(Path.t(), String.t(), String.t()) ::
          {:ok, Comment.t()} | {:error, agent_error() | String.t() | Exception.t()}
  def agent_reply(cwd, name, body) do
    with {:ok, thread} <- agent_thread(cwd, name), do: reply(thread, :agent, body)
  end

  @doc "The agent marks the Thread `name` in the Session of the work in `cwd` Resolved."
  @spec agent_resolve(Path.t(), String.t()) ::
          {:ok, Thread.t()} | {:error, agent_error() | String.t() | Exception.t()}
  def agent_resolve(cwd, name) do
    with {:ok, thread} <- agent_thread(cwd, name), do: resolve(thread, :agent)
  end

  defp reply(%Thread{id: id, session_id: session_id}, author, body) do
    Comment
    |> Ash.Changeset.for_create(:reply, %{
      thread_id: id,
      session_id: session_id,
      author: author,
      body: body
    })
    |> Ash.create()
  end

  defp resolve(thread, by) do
    thread |> Ash.Changeset.for_update(:resolve, %{by: by}) |> Ash.update()
  end

  # The Thread the agent's call names, in the Session it is working on: never a new Session.
  defp agent_thread(cwd, name) do
    with {:ok, repo} <- Git.toplevel(cwd),
         {:ok, branch} <- Git.branch(repo),
         {:ok, session} <- agent_session(repo, branch) do
      find_carried_thread(session, name)
    end
  end

  @doc """
  The agent, as co-Reviewer, replies to the Thread `name` of the Pull Request at `url`: one the
  human's question was handed over in. Never opens a Session, and asks no Forge.
  """
  @spec agent_reply_in_pull_request(String.t(), String.t(), String.t()) ::
          {:ok, Comment.t()} | {:error, agent_error() | String.t() | Exception.t()}
  def agent_reply_in_pull_request(url, name, body) do
    with {:ok, thread} <- agent_pull_request_thread(url, name), do: reply(thread, :agent, body)
  end

  @doc "The agent, as co-Reviewer, marks the Thread `name` of the Pull Request at `url` Resolved."
  @spec agent_resolve_in_pull_request(String.t(), String.t()) ::
          {:ok, Thread.t()} | {:error, agent_error() | String.t() | Exception.t()}
  def agent_resolve_in_pull_request(url, name) do
    with {:ok, thread} <- agent_pull_request_thread(url, name), do: resolve(thread, :agent)
  end

  defp agent_pull_request_thread(url, name) do
    with {:ok, {host, place}} <- Forge.locate(url),
         {:ok, session} <- open_pull_request_session(host, place, url) do
      find_carried_thread(session, name)
    end
  end

  # The open Session on the Pull Request, if there is one: the agent's call never opens it.
  defp open_pull_request_session(host, place, url) do
    found =
      host.host
      |> String.downcase()
      |> pull_request_sessions!(place.number)
      |> Enum.find(&(String.downcase(&1.repo) == String.downcase(place.repo)))

    case found do
      nil -> {:error, {:no_session, url}}
      %Session{ending: nil} = session -> {:ok, session}
      %Session{} -> {:error, :ended}
    end
  end

  defp agent_session(repo, branch) do
    case current_session(repo, branch) do
      {:ok, nil} -> {:error, {:no_session, repo, branch}}
      {:ok, %Session{ending: nil} = session} -> {:ok, session}
      {:ok, _ended} -> {:error, :ended}
      {:error, error} -> {:error, error}
    end
  end

  defp find_carried_thread(session, name) do
    with {:ok, number} <- thread_number(name),
         [thread] <- threads(session) |> Enum.filter(&(&1.number == number)),
         true <- ThreadRules.carried?(thread) do
      {:ok, thread}
    else
      _unknown -> {:error, {:unknown_thread, name}}
    end
  end

  defp thread_number("T" <> digits) do
    case Integer.parse(digits) do
      {number, ""} -> {:ok, number}
      _not_a_number -> :error
    end
  end

  defp thread_number(_name), do: :error

  @doc "The agent asks for review again: the Turn becomes the human's."
  @spec give_turn_to_human(Session.t()) :: {:ok, Session.t()} | {:error, Exception.t()}
  def give_turn_to_human(%Session{id: id}) do
    case Ash.get!(Session, id) do
      %Session{turn: :human} = session -> {:ok, session}
      session -> session |> Ash.Changeset.for_update(:give_turn_to_human) |> Ash.update()
    end
  end

  @doc """
  The agent's `review` call is waiting on `session`. It is the human's Turn again, unless
  there is something to give the agent first: an Ending or a Round it hasn't got.
  """
  @spec agent_asks_for_review(Session.t()) :: :ok
  def agent_asks_for_review(%Session{id: id}) do
    session = Ash.get!(Session, id)

    # The agent has worked since the last Round: Threads follow their code, and the Window
    # shows the new Changeset, before the Turn is the human's.
    # A Pull Request has no work of the agent's to read again.
    if session.ending == nil and session.source == :local, do: _ = reanchor(session, :agent)

    if session.ending == nil and pending_round(session) == nil,
      do: {:ok, _} = give_turn_to_human(session)

    :ok
  end

  @doc "The oldest Round of `session` the agent hasn't acknowledged, or `nil`."
  @spec pending_round(Session.t()) :: Round.t() | nil
  def pending_round(%Session{id: id}) do
    Round
    |> Ash.Query.filter(session_id == ^id and is_nil(acknowledged_at))
    |> Ash.Query.sort(number: :asc)
    |> Ash.Query.limit(1)
    |> Ash.read_one!()
  end

  @doc "The agent got `round`: it is not given again."
  @spec acknowledge_round(Round.t()) :: {:ok, Round.t()} | {:error, Exception.t()}
  def acknowledge_round(%Round{} = round),
    do: round |> Ash.Changeset.for_update(:acknowledge) |> Ash.update()

  @doc "The Threads `round` carries, by number, each with the Comments it carries."
  @spec round_threads(Round.t()) :: [{Thread.t(), [Comment.t()]}]
  def round_threads(%Round{id: id}) do
    carried =
      Comment
      |> Ash.Query.filter(round_id == ^id)
      |> Ash.Query.sort(inserted_at: :asc, id: :asc)
      |> Ash.Query.load(:thread)
      |> Ash.read!()
      |> Enum.group_by(& &1.thread.id)

    # A reopened Thread goes with the Round even when no Comment of it does.
    Thread
    |> Ash.Query.filter(id in ^Map.keys(carried) or reopened_round_id == ^id)
    |> Ash.Query.sort(number: :asc)
    |> Ash.read!()
    |> Enum.map(&{&1, Map.get(carried, &1.id, [])})
  end

  @doc """
  `round` as the agent's `review` call receives it: the outcome `round` with its number and
  Threads, in the shape the CLI reads (`akshually-core`'s `Outcome::Round`).
  """
  @spec wire(Round.t()) :: map()
  def wire(%Round{number: number} = round) do
    threads =
      for {thread, comments} <- round_threads(round) do
        base = %{
          id: thread_id(thread),
          anchor: anchor(thread),
          excerpt: thread.excerpt,
          comments: Enum.map(comments, &wire_comment(&1, number))
        }

        # The CLI reads what is missing as unset: not Resolved, not Outdated, not Reopened.
        base
        |> put_if(:resolved, thread.resolved_by)
        |> put_if(:reopened, thread.reopened_round_id == round.id || nil)
        |> put_if(:outdated, thread.outdated || nil)
      end

    %{outcome: :round, number: number, threads: threads}
  end

  defp wire_comment(comment, round) do
    %{author: comment.author, body: comment.body, round: round}
    |> put_if(:suggestion, comment.suggestion)
  end

  # What the CLI reads as absent when it is left out.
  defp put_if(map, _key, nil), do: map
  defp put_if(map, key, value), do: Map.put(map, key, value)
end
