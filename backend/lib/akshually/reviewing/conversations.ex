defmodule Akshually.Reviewing.Conversations do
  @moduledoc """
  Threads, Comments, Drafts, Rounds, Turns, and agent conversation actions.
  `Akshually.Reviewing` delegates here.
  """

  require Ash.Query
  require Logger

  alias Akshually.Forge
  alias Akshually.Git
  alias Akshually.Reviewing
  alias Akshually.Reviewing.Anchor
  alias Akshually.Reviewing.Comment
  alias Akshually.Reviewing.ConversationRules
  alias Akshually.Reviewing.PullRequests
  alias Akshually.Reviewing.Round
  alias Akshually.Reviewing.Session
  alias Akshually.Reviewing.Sessions
  alias Akshually.Reviewing.Thread

  @doc """
  The human starts a Thread on `session` at `anchor` with a first Comment in markdown, a
  Draft; `suggestion` is code proposed for new-side lines. Reads the anchored code from git.

  Errors when the Comment is empty, takes a suggestion where it can't, the Anchor doesn't
  fit the Changeset, or the Session has ended.
  """
  @spec start_thread(Session.t(), Anchor.t(), String.t(), String.t() | nil) ::
          {:ok, Thread.t()} | {:error, Exception.t()}
  def start_thread(%Session{id: id}, anchor, body, suggestion \\ nil),
    do: do_start_thread(id, anchor, body, suggestion, :human)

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
    with {:ok, session} <- PullRequests.open_co_review(url) do
      do_start_thread(session.id, anchor, body, suggestion, :agent)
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
         {:ok, _settings} <- Sessions.settings(),
         {:ok, session} <- open_local_co_review(repo, branch) do
      do_start_thread(session.id, anchor, body, suggestion, :agent)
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

  @doc """
  The human writes a reply Draft in `remote`, a Thread already on the Pull Request's Forge.
  Every reply in it goes in one Thread of the Session, opened by the first and numbered like
  the others; Publish sends them as replies in the Forge's Thread. Errors when the reply is
  empty, the Session is not a Pull Request or has ended.
  """
  @spec reply_in_forge_thread(
          Session.t(),
          Forge.RemoteThread.t(),
          String.t(),
          String.t() | nil
        ) :: {:ok, Thread.t()} | {:error, Exception.t()}
  def reply_in_forge_thread(
        %Session{id: id},
        %Forge.RemoteThread{} = remote,
        body,
        suggestion \\ nil
      ) do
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
          body: body,
          suggestion: suggestion
        })
        |> Ash.create()

      %Thread{} = thread ->
        with {:ok, _comment} <-
               Comment
               |> Ash.Changeset.for_create(:reply_in_forge_thread, %{
                 thread_id: thread.id,
                 session_id: thread.session_id,
                 body: body,
                 suggestion: suggestion
               })
               |> Ash.create() do
          {:ok, thread}
        end
    end
  end

  @doc """
  The human wants `remote`, a Thread already on the Pull Request's Forge, Resolved (`true`) or
  open (`false`) there once Publish sends the review. Asking for what the Forge's Thread is
  already takes back an earlier ask. Errors when the Session is not a Pull Request or has
  ended.
  """
  @spec set_forge_resolution(Session.t(), Forge.RemoteThread.t(), boolean()) ::
          {:ok, Thread.t() | nil} | {:error, Exception.t()}
  def set_forge_resolution(%Session{id: id}, %Forge.RemoteThread{} = remote, resolved?) do
    on_forge? = remote.resolved_by != nil

    resolution =
      cond do
        resolved? == on_forge? -> nil
        resolved? -> :resolve
        true -> :reopen
      end

    existing =
      Thread
      |> Ash.Query.filter(session_id == ^id and forge_id == ^remote.id)
      |> Ash.read_one!()

    case {existing, resolution} do
      {nil, nil} ->
        {:ok, nil}

      {nil, resolution} ->
        Thread
        |> Ash.Changeset.for_create(:resolve_in_forge_thread, %{
          session_id: id,
          remote: remote,
          resolution: resolution
        })
        |> Ash.create()

      {%Thread{} = thread, resolution} ->
        thread
        |> Ash.Changeset.for_update(:ask_forge_resolution, %{resolution: resolution})
        |> Ash.update()
    end
  end

  @doc "Every Thread of `session`, by number, with its Comments and Session flags (`open?`, `on_pull_request?`, `co_review?`)."
  @spec threads(Session.t()) :: [Thread.t()]
  def threads(%Session{} = session) do
    Thread
    |> Ash.Query.filter(session_id == ^session.id)
    |> Ash.Query.sort(number: :asc)
    |> Ash.Query.load([:comments, :open?, :on_pull_request?, :co_review?])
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

  `tree` is the git tree of the Changeset the human was shown; when `nil`, it falls back to
  the current Changeset's tree on disk (blocking on `git`), or `nil` if unavailable.
  Errors when there is no Draft, it isn't the human's Turn or the Session has ended.
  """
  @spec hand_over_round(Session.t(), String.t() | nil) ::
          {:ok, Round.t()} | {:error, Exception.t()}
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
  How many things handing over now would carry (see `hand_over_round/2`): the human's Drafts,
  and the Threads they reopened. `threads` come from `threads/1`.
  """
  @spec to_hand_over([Thread.t()]) :: non_neg_integer()
  def to_hand_over(threads) do
    Enum.sum(
      for thread <- threads do
        length(ConversationRules.to_carry(thread)) +
          if(ConversationRules.reopening_to_carry?(thread), do: 1, else: 0)
      end
    )
  end

  @doc """
  The human replies in `thread`, a Draft that goes with the next Round. Errors when the
  Comment is empty, the Thread is still all Drafts, or the Session has ended.
  """
  @spec reply_in_thread(Thread.t(), String.t(), String.t() | nil) ::
          {:ok, Comment.t()} | {:error, Exception.t()}
  def reply_in_thread(%Thread{id: id}, body, suggestion \\ nil),
    do: reply(Ash.get!(Thread, id), :human, body, suggestion)

  @doc "The human marks `thread` Resolved. Errors when it is Resolved already, or is still all Drafts."
  @spec resolve_thread(Thread.t()) :: {:ok, Thread.t()} | {:error, Exception.t()}
  def resolve_thread(%Thread{id: id}), do: resolve(Ash.get!(Thread, id), :human)

  @doc "The human reopens a Resolved `thread`, whoever resolved it. The next Round tells the agent."
  @spec reopen_thread(Thread.t()) :: {:ok, Thread.t()} | {:error, Exception.t()}
  def reopen_thread(%Thread{id: id}) do
    Thread |> Ash.get!(id) |> Ash.Changeset.for_update(:reopen) |> Ash.update()
  end

  @doc """
  The agent replies to the Thread `name` (`"T3"`) in the Session of the work in `cwd`. The
  human sees it at once. Only a Thread a Round carried is the agent's to answer.
  """
  @spec agent_reply(Path.t(), String.t(), String.t()) ::
          {:ok, Comment.t()} | {:error, Reviewing.agent_error() | String.t() | Exception.t()}
  def agent_reply(cwd, name, body) do
    with {:ok, thread} <- agent_thread(cwd, name), do: reply(thread, :agent, body)
  end

  @doc "The agent marks the Thread `name` in the Session of the work in `cwd` Resolved."
  @spec agent_resolve(Path.t(), String.t()) ::
          {:ok, Thread.t()} | {:error, Reviewing.agent_error() | String.t() | Exception.t()}
  def agent_resolve(cwd, name) do
    with {:ok, thread} <- agent_thread(cwd, name), do: resolve(thread, :agent)
  end

  @doc """
  The agent, as co-Reviewer, replies to the Thread `name` of the Pull Request at `url`: one the
  human's question was handed over in. Never opens a Session, and asks no Forge.
  """
  @spec agent_reply_in_pull_request(String.t(), String.t(), String.t()) ::
          {:ok, Comment.t()} | {:error, Reviewing.agent_error() | String.t() | Exception.t()}
  def agent_reply_in_pull_request(url, name, body) do
    with {:ok, thread} <- agent_pull_request_thread(url, name), do: reply(thread, :agent, body)
  end

  @doc "The agent, as co-Reviewer, marks the Thread `name` of the Pull Request at `url` Resolved."
  @spec agent_resolve_in_pull_request(String.t(), String.t()) ::
          {:ok, Thread.t()} | {:error, Reviewing.agent_error() | String.t() | Exception.t()}
  def agent_resolve_in_pull_request(url, name) do
    with {:ok, thread} <- agent_pull_request_thread(url, name), do: resolve(thread, :agent)
  end

  @doc "The agent replies to Thread `name` in the Session with `session_id` (for standalone Walkthroughs)."
  @spec agent_reply_in_session(String.t(), String.t(), String.t()) ::
          {:ok, Comment.t()} | {:error, Reviewing.agent_error() | String.t() | Exception.t()}
  def agent_reply_in_session(session_id, name, body) do
    with {:ok, thread} <- agent_session_thread(session_id, name), do: reply(thread, :agent, body)
  end

  @doc "The agent marks Thread `name` Resolved in the Session with `session_id` (for standalone Walkthroughs)."
  @spec agent_resolve_in_session(String.t(), String.t()) ::
          {:ok, Thread.t()} | {:error, Reviewing.agent_error() | String.t() | Exception.t()}
  def agent_resolve_in_session(session_id, name) do
    with {:ok, thread} <- agent_session_thread(session_id, name), do: resolve(thread, :agent)
  end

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
    # A Pull Request has no work of the agent's to read again. A Changeset that can't be
    # computed (git failing, a config file in the way) must not stop the agent's call from
    # reaching the human, so it is logged and the Turn passes all the same.
    if session.ending == nil and session.source == :local do
      with {:error, reason} <- Sessions.reanchor(session, :agent),
           do: Logger.warning("can't follow the Threads of #{session.id}: #{inspect(reason)}")
    end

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

  defp do_start_thread(session_id, anchor, body, suggestion, by) do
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

  defp open_local_co_review(repo, branch) do
    Sessions.with_branch_lock(repo, branch, fn ->
      case Reviewing.current_session(repo, branch) do
        {:ok, nil} -> Reviewing.open_session(%{repo: repo, branch: branch, agent: :co_reviewer})
        {:ok, %Session{ending: nil} = session} -> join(session, :co_reviewer)
        # An ended one is kept for the agent to be told how: it joins nothing.
        {:ok, session} -> {:ok, session}
        {:error, error} -> {:error, error}
      end
    end)
  end

  defp reply(%Thread{id: id, session_id: session_id}, author, body, suggestion \\ nil) do
    Comment
    |> Ash.Changeset.for_create(:reply, %{
      thread_id: id,
      session_id: session_id,
      author: author,
      body: body,
      suggestion: suggestion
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

  defp agent_pull_request_thread(url, name) do
    with {:ok, {host, place}} <- Forge.locate(url),
         {:ok, session} <- open_pull_request_session(host, place, url) do
      find_carried_thread(session, name)
    end
  end

  defp agent_session_thread(session_id, name) do
    case Reviewing.get_session(session_id) do
      {:ok, %Session{ending: nil} = session} -> find_carried_thread(session, name)
      {:ok, %Session{}} -> {:error, :ended}
      {:error, _not_found} -> {:error, {:no_session_id, session_id}}
    end
  end

  # The open Session on the Pull Request, if there is one: the agent's call never opens it.
  defp open_pull_request_session(host, place, url) do
    found =
      host.host
      |> String.downcase()
      |> Reviewing.pull_request_sessions!(place.number)
      |> Enum.find(&(String.downcase(&1.repo) == String.downcase(place.repo)))

    case found do
      nil -> {:error, {:no_session, url}}
      %Session{ending: nil} = session -> {:ok, session}
      %Session{} -> {:error, :ended}
    end
  end

  defp agent_session(repo, branch) do
    case Reviewing.current_session(repo, branch) do
      {:ok, nil} -> {:error, {:no_session, repo, branch}}
      {:ok, %Session{ending: nil} = session} -> {:ok, session}
      {:ok, _ended} -> {:error, :ended}
      {:error, error} -> {:error, error}
    end
  end

  defp find_carried_thread(session, name) do
    with {:ok, number} <- thread_number(name),
         [thread] <- threads(session) |> Enum.filter(&(&1.number == number)),
         true <- ConversationRules.carried?(thread) do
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
end
