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
  alias Akshually.Reviewing.CommentRules
  alias Akshually.Reviewing.Drafts
  alias Akshually.Reviewing.PullRequests
  alias Akshually.Reviewing.Round
  alias Akshually.Reviewing.Session
  alias Akshually.Reviewing.Sessions
  alias Akshually.Reviewing.Thread
  alias Akshually.Reviewing.ThreadRules

  @doc "Starts a human Thread on `session` at `anchor` with `body` and optional `suggestion`."
  @spec start_thread(Session.t(), Anchor.t(), String.t(), String.t() | nil) ::
          {:ok, Thread.t()} | {:error, Exception.t()}
  def start_thread(%Session{id: id}, anchor, body, suggestion \\ nil),
    do: do_start_thread(id, anchor, body, suggestion, :human)

  @doc """
  Adds a co-Reviewer agent Draft at `anchor` on the Pull Request at `url`, opening its
  Session if needed. Blocks on the Forge.
  """
  @spec agent_draft(String.t(), Anchor.t(), String.t(), String.t() | nil) ::
          {:ok, Thread.t()} | {:error, String.t() | Exception.t()}
  def agent_draft(url, anchor, body, suggestion \\ nil) do
    with {:ok, session} <- PullRequests.open_co_review(url) do
      do_start_thread(session.id, anchor, body, suggestion, :agent)
    end
  end

  @doc """
  Adds a co-Reviewer agent Draft at `anchor` on the local branch containing `cwd`, opening
  its Session if needed. Blocks on `git`.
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

  @doc "Joins an agent to `session` in `role` (`:author` or `:co_reviewer`)."
  @spec join(Session.t(), :author | :co_reviewer) :: {:ok, Session.t()} | {:error, Exception.t()}
  def join(%Session{id: id}, role) do
    Session |> Ash.get!(id) |> Ash.Changeset.for_update(:join, %{role: role}) |> Ash.update()
  end

  @doc "Writes a human reply Draft in `remote`, a Thread already on the Pull Request's Forge."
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
        reply_again(thread, body, suggestion)
    end
  end

  @doc "Records the human's desired Resolved state (`resolved?`) on `remote` for Publish."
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
        with :ok <- Drafts.check_open(id) |> as_error() do
          thread
          |> Ash.Changeset.for_update(:ask_forge_resolution, %{resolution: resolution})
          |> Ash.update()
        end
    end
  end

  @doc "Lists every Thread of `session` by number, with its Comments and Session flags loaded."
  @spec threads(Session.t()) :: [Thread.t()]
  def threads(%Session{} = session) do
    Thread
    |> Ash.Query.filter(session_id == ^session.id)
    |> Ash.Query.sort(number: :asc)
    |> Ash.Query.load([:comments, :open?, :on_pull_request?, :co_review?])
    |> Ash.read!()
  end

  @doc "Lists the Comments of `thread`, oldest first."
  @spec comments(Thread.t()) :: [Comment.t()]
  def comments(%Thread{id: id}) do
    Comment
    |> Ash.Query.filter(thread_id == ^id)
    |> Ash.Query.sort(inserted_at: :asc, id: :asc)
    |> Ash.read!()
  end

  @doc "Marks a co-Reviewer's Draft `comment` as kept by the human."
  @spec keep_draft(Comment.t()) :: {:ok, Comment.t()} | {:error, Exception.t()}
  def keep_draft(%Comment{id: id}) do
    Comment |> Ash.get!(id) |> Ash.Changeset.for_update(:keep) |> Ash.update()
  end

  @doc "Rewrites a Draft `comment` with `body` and `suggestion`."
  @spec edit_draft(Comment.t(), String.t(), String.t() | nil) ::
          {:ok, Comment.t()} | {:error, Exception.t()}
  def edit_draft(%Comment{id: id}, body, suggestion) do
    Comment
    |> Ash.get!(id)
    |> Ash.Changeset.for_update(:edit, %{body: body, suggestion: suggestion})
    |> Ash.update()
  end

  @doc "Discards a Draft `comment`; discarding the opening Comment removes its Thread."
  @spec discard_draft(Comment.t()) :: :ok | {:error, Exception.t()}
  def discard_draft(%Comment{id: id}) do
    Comment |> Ash.get!(id) |> Ash.Changeset.for_destroy(:discard) |> Ash.destroy()
  end

  @doc "Hands over the human's pending Drafts on `session` as the next Round."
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

  @doc "Takes the Turn back from the agent on `session`, withdrawing unacknowledged Rounds."
  @spec take_turn_back(Session.t()) :: {:ok, Session.t()} | {:error, Exception.t()}
  def take_turn_back(%Session{id: id}) do
    Session |> Ash.get!(id) |> Ash.Changeset.for_update(:take_turn_back) |> Ash.update()
  end

  @doc "Counts how many Drafts and reopened Threads in `threads` the next Round would carry."
  @spec to_hand_over([Thread.t()]) :: non_neg_integer()
  def to_hand_over(threads) do
    Enum.sum(
      for thread <- threads do
        length(Drafts.to_carry(thread)) + if(Drafts.reopening_to_carry?(thread), do: 1, else: 0)
      end
    )
  end

  @doc "Adds a human reply Draft to `thread`."
  @spec reply_in_thread(Thread.t(), String.t(), String.t() | nil) ::
          {:ok, Comment.t()} | {:error, Exception.t()}
  def reply_in_thread(%Thread{id: id}, body, suggestion \\ nil),
    do: reply(Ash.get!(Thread, id), :human, body, suggestion)

  @doc "Marks `thread` Resolved on behalf of the human."
  @spec resolve_thread(Thread.t()) :: {:ok, Thread.t()} | {:error, Exception.t()}
  def resolve_thread(%Thread{id: id}), do: resolve(Ash.get!(Thread, id), :human)

  @doc "Reopens a Resolved `thread`."
  @spec reopen_thread(Thread.t()) :: {:ok, Thread.t()} | {:error, Exception.t()}
  def reopen_thread(%Thread{id: id}) do
    Thread |> Ash.get!(id) |> Ash.Changeset.for_update(:reopen) |> Ash.update()
  end

  @doc "Replies as the agent to Thread `name` in the local Session of `cwd`."
  @spec agent_reply(Path.t(), String.t(), String.t()) ::
          {:ok, Comment.t()} | {:error, Reviewing.agent_error() | String.t() | Exception.t()}
  def agent_reply(cwd, name, body) do
    with {:ok, thread} <- agent_thread(cwd, name), do: reply(thread, :agent, body)
  end

  @doc "Marks Thread `name` Resolved as the agent in the local Session of `cwd`."
  @spec agent_resolve(Path.t(), String.t()) ::
          {:ok, Thread.t()} | {:error, Reviewing.agent_error() | String.t() | Exception.t()}
  def agent_resolve(cwd, name) do
    with {:ok, thread} <- agent_thread(cwd, name), do: resolve(thread, :agent)
  end

  @doc "Replies as the co-Reviewer agent to Thread `name` of the Pull Request at `url`."
  @spec agent_reply_in_pull_request(String.t(), String.t(), String.t()) ::
          {:ok, Comment.t()} | {:error, Reviewing.agent_error() | String.t() | Exception.t()}
  def agent_reply_in_pull_request(url, name, body) do
    with {:ok, thread} <- agent_pull_request_thread(url, name), do: reply(thread, :agent, body)
  end

  @doc "Marks Thread `name` Resolved as the co-Reviewer agent on the Pull Request at `url`."
  @spec agent_resolve_in_pull_request(String.t(), String.t()) ::
          {:ok, Thread.t()} | {:error, Reviewing.agent_error() | String.t() | Exception.t()}
  def agent_resolve_in_pull_request(url, name) do
    with {:ok, thread} <- agent_pull_request_thread(url, name), do: resolve(thread, :agent)
  end

  @doc "Passes the Turn of `session` to the human when it is not already theirs."
  @spec give_turn_to_human(Session.t()) :: {:ok, Session.t()} | {:error, Exception.t()}
  def give_turn_to_human(%Session{id: id}) do
    case Ash.get!(Session, id) do
      %Session{turn: :human} = session -> {:ok, session}
      session -> session |> Ash.Changeset.for_update(:give_turn_to_human) |> Ash.update()
    end
  end

  @doc """
  Reanchors a local `session` and passes the Turn to the human when no Ending or pending
  Round is waiting for the agent.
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

  @doc "Returns the oldest unacknowledged Round of `session`, or `nil`."
  @spec pending_round(Session.t()) :: Round.t() | nil
  def pending_round(%Session{id: id}) do
    Round
    |> Ash.Query.filter(session_id == ^id and is_nil(acknowledged_at))
    |> Ash.Query.sort(number: :asc)
    |> Ash.Query.limit(1)
    |> Ash.read_one!()
  end

  @doc "Marks `round` as acknowledged by the agent."
  @spec acknowledge_round(Round.t()) :: {:ok, Round.t()} | {:error, Exception.t()}
  def acknowledge_round(%Round{} = round),
    do: round |> Ash.Changeset.for_update(:acknowledge) |> Ash.update()

  @doc "Returns the Threads carried by `round`, ordered by number, with their carried Comments."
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

  defp as_error(:ok), do: :ok

  defp as_error({:error, message}) when is_binary(message),
    do: {:error, Ash.Error.to_ash_error(message)}

  defp reply_again(thread, body, suggestion) do
    with :ok <- Drafts.check_open(thread.session_id),
         :ok <- CommentRules.check(%{kind: :review}, body, suggestion),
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
end
