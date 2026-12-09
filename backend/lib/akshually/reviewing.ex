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
  alias Akshually.Git
  alias Akshually.Reviewing.Anchor
  alias Akshually.Reviewing.Comment
  alias Akshually.Reviewing.Drafts
  alias Akshually.Reviewing.Review
  alias Akshually.Reviewing.Round
  alias Akshually.Reviewing.Session
  alias Akshually.Reviewing.Thread

  require Ash.Query

  resources do
    resource Session do
      define :open_session, action: :open, args: [:repo, :branch]

      define :current_session,
        action: :current,
        args: [:repo, :branch],
        get?: true,
        not_found_error?: false

      define :get_session, action: :get, args: [:id], get?: true
      define :list_sessions, action: :listed
      define :approve, action: :approve
      define :acknowledge, action: :acknowledge
    end

    resource Review
    resource Thread

    resource Comment do
      define :get_comment, action: :read, get_by: [:id]
    end

    resource Round
  end

  @typedoc "How a Session ended, as the agent's `review` call receives it."
  @type outcome :: :approved

  @doc """
  The Session for the agent's `review` call in `cwd`: the current one for the repository's
  branch, or a new one when there is none.

  The current one is a Session that is open, or that ended and whose outcome the agent has
  not acknowledged yet, so an outcome is never lost. Blocks on `git`. Errors when `cwd` is
  not in a git repository.
  """
  @spec request_review(Path.t()) :: {:ok, Session.t()} | {:error, String.t() | Exception.t()}
  def request_review(cwd) do
    with {:ok, repo} <- Git.toplevel(cwd),
         {:ok, branch} <- Git.branch(repo) do
      case current_session(repo, branch) do
        {:ok, nil} -> open_session(repo, branch)
        {:ok, session} -> {:ok, session}
        {:error, error} -> {:error, error}
      end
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
  work as it changes. Blocks on `git`.
  """
  @spec changeset(Session.t()) :: {:ok, Changeset.t()} | {:error, String.t()}
  def changeset(%Session{repo: repo}), do: Changeset.local(repo)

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
  def start_thread(%Session{id: id}, anchor, body, suggestion \\ nil) do
    Thread
    |> Ash.Changeset.for_create(:start, %{
      session_id: id,
      anchor: anchor,
      body: body,
      suggestion: suggestion
    })
    |> Ash.create()
  end

  @doc "Every Thread of `session`, by number, with its Comments."
  @spec threads(Session.t()) :: [Thread.t()]
  def threads(%Session{} = session) do
    Thread
    |> Ash.Query.filter(session_id == ^session.id)
    |> Ash.Query.sort(number: :asc)
    |> Ash.Query.load(:comments)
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

  @doc "The human rewrites their own Draft `comment`; errors once a Round carries it."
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
  The human hands every Draft over as the next Round, and the Turn passes to the agent.
  Errors when there is no Draft, it isn't the human's Turn or the Session has ended.
  """
  @spec hand_over_round(Session.t()) :: {:ok, Round.t()} | {:error, Exception.t()}
  def hand_over_round(%Session{id: id}) do
    with {:ok, session} <-
           Session |> Ash.get!(id) |> Ash.Changeset.for_update(:hand_over_round) |> Ash.update() do
      {:ok, session.__metadata__.round}
    end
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
    Comment
    |> Ash.Query.filter(round_id == ^id)
    |> Ash.Query.sort(inserted_at: :asc, id: :asc)
    |> Ash.Query.load(:thread)
    |> Ash.read!()
    |> Enum.group_by(& &1.thread)
    |> Enum.sort_by(fn {thread, _comments} -> thread.number end)
  end

  @doc """
  `round` as the agent's `review` call receives it: the outcome `round` with its number and
  Threads, in the shape the CLI reads (`akshually-core`'s `Outcome::Round`).
  """
  @spec wire(Round.t()) :: map()
  def wire(%Round{number: number} = round) do
    threads =
      for {thread, comments} <- round_threads(round) do
        %{
          id: thread_id(thread),
          anchor: anchor(thread),
          excerpt: thread.excerpt,
          comments: Enum.map(comments, &wire_comment(&1, number))
        }
      end

    %{outcome: :round, number: number, threads: threads}
  end

  defp wire_comment(comment, round) do
    base = %{author: comment.author, body: comment.body, round: round}
    if comment.suggestion, do: Map.put(base, :suggestion, comment.suggestion), else: base
  end
end
