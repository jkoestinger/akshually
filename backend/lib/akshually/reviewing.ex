defmodule Akshually.Reviewing do
  @moduledoc """
  The Ash domain for reviewing: Sessions, Reviews, Rounds, Threads and Comments.

  Its code interface is the single entry point to the review logic. LiveView and the
  socket call it and never touch the repo or the database. State changes only through its
  actions, named after the glossary's verbs.
  """

  use Ash.Domain, otp_app: :akshually

  use Boundary,
    top_level?: true,
    deps: [
      Akshually.Changeset,
      Akshually.Config,
      Akshually.Forge,
      Akshually.Git,
      Akshually.Highlight,
      Akshually.PubSub,
      Akshually.Repo
    ],
    exports: [
      Anchor,
      Comment,
      Publish.Plan,
      Review,
      Round,
      Session,
      Step,
      Thread,
      Walkthrough
    ]

  alias Akshually.Changeset
  alias Akshually.Forge
  alias Akshually.Reviewing.Anchor
  alias Akshually.Reviewing.Comment
  alias Akshually.Reviewing.ConversationRules
  alias Akshually.Reviewing.Conversations
  alias Akshually.Reviewing.Publish
  alias Akshually.Reviewing.PullRequests
  alias Akshually.Reviewing.Review
  alias Akshually.Reviewing.Round
  alias Akshually.Reviewing.Session
  alias Akshually.Reviewing.SessionBase
  alias Akshually.Reviewing.Sessions
  alias Akshually.Reviewing.Step
  alias Akshually.Reviewing.SuggestionMarkdown
  alias Akshually.Reviewing.Thread
  alias Akshually.Reviewing.Turns
  alias Akshually.Reviewing.ViewedFile
  alias Akshually.Reviewing.Walkthrough
  alias Akshually.Reviewing.Walkthroughs
  alias Akshually.Reviewing.Wire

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
      define :open_walkthrough_session, action: :open_walkthrough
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

    resource Walkthrough
    resource Step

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

  @typedoc "Why the agent's `reply` or `resolve` was refused, beside an exception."
  @type agent_error ::
          :ended
          | {:no_session, repo :: Path.t(), branch :: String.t()}
          | {:no_session, pull_request_url :: String.t()}
          | {:unknown_thread, String.t()}

  # --- Sessions and Changesets ---

  @doc """
  The Session for the agent's `review` call in `cwd`: the current one for the repository's
  branch, or a new one when there is none. Blocks on `git`. See `Akshually.Reviewing.Sessions.request_review/2`.
  """
  @spec request_review(Path.t(), keyword()) :: {:ok, Session.t()} | {:error, term()}
  defdelegate request_review(cwd, opts \\ []), to: Sessions

  @doc "Snapshots the working tree of `cwd` as the Session base. See `Akshually.Reviewing.Sessions.start/1`."
  @spec start(Path.t()) :: :ok | {:error, String.t() | Exception.t()}
  defdelegate start(cwd), to: Sessions

  @doc "How `session` ended, or `nil` while it is open."
  @spec outcome(Session.t()) :: outcome() | nil
  def outcome(%Session{ending: ending}), do: ending

  @doc "The Reviews of `session`."
  @spec reviews(Session.t()) :: [Review.t()]
  def reviews(%Session{} = session), do: session |> Ash.load!(:reviews) |> Map.fetch!(:reviews)

  @doc "The Changeset of `session` for `view`. See `Akshually.Reviewing.Sessions.changeset/2`."
  @spec changeset(Session.t(), :full | :since_last_round | :whole_branch) ::
          {:ok, Changeset.t()} | {:error, String.t()}
  defdelegate changeset(session, view \\ :full), to: Sessions

  @doc "The tree of the work on disk now, or `{:ok, nil}` for a range. See `Akshually.Reviewing.Sessions.work_tree/1`."
  @spec work_tree(Session.t()) :: {:ok, String.t() | nil} | {:error, String.t()}
  defdelegate work_tree(session), to: Sessions

  @doc "Whether the agent's `start` left a Session base for the branch of `session`."
  @spec session_base?(Session.t()) :: boolean()
  defdelegate session_base?(session), to: Sessions

  @doc "The tree of the Changeset handed over with the latest Round of `session`, or `nil`."
  @spec last_round_tree(Session.t()) :: String.t() | nil
  defdelegate last_round_tree(session), to: Sessions

  @doc "Reanchors the Threads of `session`. See `Akshually.Reviewing.Sessions.reanchor/2`."
  @spec reanchor(Session.t(), :human | :agent) :: :ok | {:error, String.t()}
  defdelegate reanchor(session, by), to: Sessions

  # --- Viewed files ---

  @doc "Paths of `session` ticked as viewed matching `changeset`. See `Akshually.Reviewing.Sessions.viewed_paths/2`."
  @spec viewed_paths(Session.t(), Changeset.t()) :: MapSet.t(String.t())
  defdelegate viewed_paths(session, changeset), to: Sessions

  @doc "Ticks `path` of `changeset` as viewed, as the file is now. Blocks on `git`."
  @spec mark_viewed(Session.t(), Changeset.t(), String.t()) :: :ok
  defdelegate mark_viewed(session, changeset, path), to: Sessions

  @doc "Unticks `path`."
  @spec unmark_viewed(Session.t(), String.t()) :: :ok
  defdelegate unmark_viewed(session, path), to: Sessions

  # --- Pull Requests and Publish ---

  @doc "Opens or returns the Session for the Pull Request at `url`. See `Akshually.Reviewing.PullRequests.open_pull_request/2`."
  @spec open_pull_request(String.t(), keyword()) :: {:ok, Session.t()} | {:error, String.t()}
  defdelegate open_pull_request(url, opts \\ []), to: PullRequests

  @doc "The co-Reviewer Session for the Pull Request at `url`. See `Akshually.Reviewing.PullRequests.open_co_review/1`."
  @spec open_co_review(String.t()) :: {:ok, Session.t()} | {:error, String.t() | Exception.t()}
  defdelegate open_co_review(url), to: PullRequests

  @doc "Repins a Pull Request Session and reanchors its Threads. See `Akshually.Reviewing.PullRequests.reload_pull_request/2`."
  @spec reload_pull_request(Session.t(), :human | :agent) :: :ok | {:error, String.t()}
  defdelegate reload_pull_request(session, by), to: PullRequests

  @doc "Polls the Forge with `etag` for updates on `session`. See `Akshually.Reviewing.PullRequests.check_pull_request/2`."
  @spec check_pull_request(Session.t(), String.t() | nil) ::
          {:ok, :unchanged}
          | {:ok, %{pushed?: boolean(), state: :open | :merged | :closed}, String.t() | nil}
          | {:error, String.t()}
  defdelegate check_pull_request(session, etag), to: PullRequests

  @doc "How `session` is named: branch for local work, `owner/repo #N` or `group/project !N` for a Pull Request."
  @spec name(Session.t()) :: String.t()
  defdelegate name(session), to: PullRequests

  @doc "The Threads on the Forge for `session`. See `Akshually.Reviewing.PullRequests.remote_threads/1`."
  @spec remote_threads(Session.t()) :: {:ok, [Forge.RemoteThread.t()]} | {:error, String.t()}
  defdelegate remote_threads(session), to: PullRequests

  @doc "What Publish would do on the Pull Request of `session` now. See `Akshually.Reviewing.Publish.plan/1`."
  @spec publish_plan(Session.t()) :: {:ok, Publish.Plan.t()} | {:error, String.t()}
  defdelegate publish_plan(session), to: Publish, as: :plan

  @doc "The human Publishes the kept Drafts of `session`. See `Akshually.Reviewing.Publish.run/3`."
  @spec publish(Session.t(), Forge.Review.verdict(), String.t()) ::
          {:ok, Session.t()} | {:error, String.t()}
  defdelegate publish(session, verdict, summary), to: Publish, as: :run

  @doc "The Verdict and Forge page of a Published `session`, or `nil` when it wasn't."
  @spec publication(Session.t()) :: %{verdict: Forge.Review.verdict(), url: String.t()} | nil
  defdelegate publication(session), to: PullRequests

  # --- Wire, Drafts and Turns ---

  @doc "The ending of `session` as the agent's `review` call receives it. See `Akshually.Reviewing.Wire.ending/2`."
  @spec wire_ending(Session.t(), outcome()) :: map()
  defdelegate wire_ending(session, outcome), to: Wire, as: :ending

  @doc "`round` as the agent's `review` call receives it. See `Akshually.Reviewing.Wire.round/1`."
  @spec wire(Round.t()) :: map()
  defdelegate wire(round), to: Wire, as: :round

  @doc "Whether `comment` is a Draft: no Round carried it and no Publish sent it."
  @spec draft?(Comment.t()) :: boolean()
  defdelegate draft?(comment), to: ConversationRules

  @doc "Whether `comment` is a co-Reviewer's Draft the human hasn't kept, edited or discarded yet."
  @spec agent_draft?(Comment.t()) :: boolean()
  defdelegate agent_draft?(comment), to: ConversationRules

  @doc "The Anchor of `thread`."
  @spec anchor(Thread.t()) :: Anchor.t()
  defdelegate anchor(thread), to: Anchor, as: :of

  @doc "Whether `thread`, whose Comments are loaded, is more than the human's Drafts."
  @spec sent?(Thread.t()) :: boolean()
  defdelegate sent?(thread), to: ConversationRules

  @doc "Splits what the human wrote into the Comment's body and the code it suggests, if any."
  @spec read_suggestion(String.t()) :: {String.t(), String.t() | nil}
  defdelegate read_suggestion(text), to: SuggestionMarkdown, as: :read

  @doc "The text the human edits for a Comment: its body, with its suggestion written in."
  @spec write_suggestion(String.t(), String.t() | nil) :: String.t()
  defdelegate write_suggestion(body, suggestion), to: SuggestionMarkdown, as: :write

  @doc "Whose move `session` waits on, as of when it was read."
  @spec turn(Session.t()) :: :human | :agent
  def turn(%Session{turn: turn}), do: turn

  @doc "Whose Turn each of `sessions` is, keyed by Session id."
  @spec turns_snapshot([Session.t()]) :: %{String.t() => :human | :agent}
  defdelegate turns_snapshot(sessions), to: Turns, as: :snapshot

  @doc "The open Sessions of `sessions` whose Turn is the human's now and wasn't in `previous`."
  @spec flipped_to_human([Session.t()], %{String.t() => :human | :agent}) :: [Session.t()]
  defdelegate flipped_to_human(sessions, previous), to: Turns

  # --- Threads, Comments and Rounds ---

  @doc "How the agent and the Window name `thread`: `T1`, `T2`, …"
  @spec thread_id(Thread.t()) :: String.t()
  def thread_id(%Thread{number: number}), do: "T#{number}"

  @doc "The human starts a Thread on `session` at `anchor`. See `Akshually.Reviewing.Conversations.start_thread/4`."
  @spec start_thread(Session.t(), Anchor.t(), String.t(), String.t() | nil) ::
          {:ok, Thread.t()} | {:error, Exception.t()}
  defdelegate start_thread(session, anchor, body, suggestion \\ nil), to: Conversations

  @doc "Adds a co-Reviewer Draft on the Pull Request at `url`. See `Akshually.Reviewing.Conversations.agent_draft/4`."
  @spec agent_draft(String.t(), Anchor.t(), String.t(), String.t() | nil) ::
          {:ok, Thread.t()} | {:error, String.t() | Exception.t()}
  defdelegate agent_draft(url, anchor, body, suggestion \\ nil), to: Conversations

  @doc "Adds a co-Reviewer Draft on the local branch of `cwd`. See `Akshually.Reviewing.Conversations.agent_draft_local/4`."
  @spec agent_draft_local(Path.t(), Anchor.t(), String.t(), String.t() | nil) ::
          {:ok, Thread.t()} | {:error, term()}
  defdelegate agent_draft_local(cwd, anchor, body, suggestion \\ nil), to: Conversations

  @doc "The agent joins `session` in `role`."
  @spec join(Session.t(), :author | :co_reviewer) :: {:ok, Session.t()} | {:error, Exception.t()}
  defdelegate join(session, role), to: Conversations

  @doc "Writes a reply Draft in a Forge Thread `remote`. See `Akshually.Reviewing.Conversations.reply_in_forge_thread/4`."
  @spec reply_in_forge_thread(
          Session.t(),
          Forge.RemoteThread.t(),
          String.t(),
          String.t() | nil
        ) :: {:ok, Thread.t()} | {:error, Exception.t()}
  defdelegate reply_in_forge_thread(session, remote, body, suggestion \\ nil), to: Conversations

  @doc "Records the desired Resolved state on `remote`. See `Akshually.Reviewing.Conversations.set_forge_resolution/3`."
  @spec set_forge_resolution(Session.t(), Forge.RemoteThread.t(), boolean()) ::
          {:ok, Thread.t() | nil} | {:error, Exception.t()}
  defdelegate set_forge_resolution(session, remote, resolved?), to: Conversations

  @doc "Every Thread of `session`, by number, with its Comments and Session flags loaded."
  @spec threads(Session.t()) :: [Thread.t()]
  defdelegate threads(session), to: Conversations

  @doc "The Comments of `thread`, oldest first."
  @spec comments(Thread.t()) :: [Comment.t()]
  defdelegate comments(thread), to: Conversations

  @doc "The human keeps a co-Reviewer's Draft `comment`."
  @spec keep_draft(Comment.t()) :: {:ok, Comment.t()} | {:error, Exception.t()}
  defdelegate keep_draft(comment), to: Conversations

  @doc "The human rewrites their own or a co-Reviewer's Draft `comment`."
  @spec edit_draft(Comment.t(), String.t(), String.t() | nil) ::
          {:ok, Comment.t()} | {:error, Exception.t()}
  defdelegate edit_draft(comment, body, suggestion), to: Conversations

  @doc "The human discards their own Draft `comment`; the one that opened a Thread removes it."
  @spec discard_draft(Comment.t()) :: :ok | {:error, Exception.t()}
  defdelegate discard_draft(comment), to: Conversations

  @doc "Hands Drafts over as the next Round. See `Akshually.Reviewing.Conversations.hand_over_round/2`."
  @spec hand_over_round(Session.t(), String.t() | nil) ::
          {:ok, Round.t()} | {:error, Exception.t()}
  defdelegate hand_over_round(session, tree \\ nil), to: Conversations

  @doc "Takes the Turn back, withdrawing unacknowledged Rounds. See `Akshually.Reviewing.Conversations.take_turn_back/1`."
  @spec take_turn_back(Session.t()) :: {:ok, Session.t()} | {:error, Exception.t()}
  defdelegate take_turn_back(session), to: Conversations

  @doc "How many Drafts and reopened Threads in `threads` the next Round would carry."
  @spec to_hand_over([Thread.t()]) :: non_neg_integer()
  defdelegate to_hand_over(threads), to: Conversations

  @doc "The human replies in `thread`. See `Akshually.Reviewing.Conversations.reply_in_thread/3`."
  @spec reply_in_thread(Thread.t(), String.t(), String.t() | nil) ::
          {:ok, Comment.t()} | {:error, Exception.t()}
  defdelegate reply_in_thread(thread, body, suggestion \\ nil), to: Conversations

  @doc "The human marks `thread` Resolved."
  @spec resolve_thread(Thread.t()) :: {:ok, Thread.t()} | {:error, Exception.t()}
  defdelegate resolve_thread(thread), to: Conversations

  @doc "The human reopens a Resolved `thread`, whoever resolved it."
  @spec reopen_thread(Thread.t()) :: {:ok, Thread.t()} | {:error, Exception.t()}
  defdelegate reopen_thread(thread), to: Conversations

  @doc "The agent replies to Thread `name` in the local Session of `cwd`."
  @spec agent_reply(Path.t(), String.t(), String.t()) ::
          {:ok, Comment.t()} | {:error, agent_error() | String.t() | Exception.t()}
  defdelegate agent_reply(cwd, name, body), to: Conversations

  @doc "The agent marks Thread `name` Resolved in the local Session of `cwd`."
  @spec agent_resolve(Path.t(), String.t()) ::
          {:ok, Thread.t()} | {:error, agent_error() | String.t() | Exception.t()}
  defdelegate agent_resolve(cwd, name), to: Conversations

  @doc "The co-Reviewer agent replies to Thread `name` of the Pull Request at `url`."
  @spec agent_reply_in_pull_request(String.t(), String.t(), String.t()) ::
          {:ok, Comment.t()} | {:error, agent_error() | String.t() | Exception.t()}
  defdelegate agent_reply_in_pull_request(url, name, body), to: Conversations

  @doc "The co-Reviewer agent marks Thread `name` Resolved on the Pull Request at `url`."
  @spec agent_resolve_in_pull_request(String.t(), String.t()) ::
          {:ok, Thread.t()} | {:error, agent_error() | String.t() | Exception.t()}
  defdelegate agent_resolve_in_pull_request(url, name), to: Conversations

  @doc "The agent replies to Thread `name` in the Session with `session_id`."
  @spec agent_reply_in_session(String.t(), String.t(), String.t()) ::
          {:ok, Comment.t()} | {:error, agent_error() | String.t() | Exception.t()}
  defdelegate agent_reply_in_session(session_id, name, body), to: Conversations

  @doc "The agent marks Thread `name` Resolved in the Session with `session_id`."
  @spec agent_resolve_in_session(String.t(), String.t()) ::
          {:ok, Thread.t()} | {:error, agent_error() | String.t() | Exception.t()}
  defdelegate agent_resolve_in_session(session_id, name), to: Conversations

  @doc "The agent asks for review again: the Turn becomes the human's."
  @spec give_turn_to_human(Session.t()) :: {:ok, Session.t()} | {:error, Exception.t()}
  defdelegate give_turn_to_human(session), to: Conversations

  @doc "Reanchors a local `session` and passes the Turn when ready. See `Akshually.Reviewing.Conversations.agent_asks_for_review/1`."
  @spec agent_asks_for_review(Session.t()) :: :ok
  defdelegate agent_asks_for_review(session), to: Conversations

  @doc "The oldest Round of `session` the agent hasn't acknowledged, or `nil`."
  @spec pending_round(Session.t()) :: Round.t() | nil
  defdelegate pending_round(session), to: Conversations

  @doc "The agent got `round`: it is not given again."
  @spec acknowledge_round(Round.t()) :: {:ok, Round.t()} | {:error, Exception.t()}
  defdelegate acknowledge_round(round), to: Conversations

  @doc "The Threads `round` carries, by number, each with the Comments it carries."
  @spec round_threads(Round.t()) :: [{Thread.t(), [Comment.t()]}]
  defdelegate round_threads(round), to: Conversations

  # --- Walkthroughs ---

  @doc "How the agent and the Window name `walkthrough`: `W1`, `W2`, …"
  @spec walkthrough_id(Walkthrough.t()) :: String.t()
  defdelegate walkthrough_id(walkthrough), to: Walkthroughs

  @doc "Opens a standalone Walkthrough Session in `cwd`. See `Akshually.Reviewing.Walkthroughs.open_walkthrough/2`."
  @spec open_walkthrough(Path.t(), map()) ::
          {:ok, {Session.t(), Walkthrough.t()}} | {:error, String.t() | Exception.t()}
  defdelegate open_walkthrough(cwd, doc), to: Walkthroughs

  @doc "Attaches or updates a Walkthrough on a local or Pull Request Review Session. See `Akshually.Reviewing.Walkthroughs.attach_walkthrough/3`."
  @spec attach_walkthrough(Path.t() | {:pr, String.t()}, map(), keyword()) ::
          {:ok, {Session.t(), Walkthrough.t()}} | {:error, :ended | String.t() | Exception.t()}
  defdelegate attach_walkthrough(target, doc, opts \\ []), to: Walkthroughs

  @doc "Atomically revises the Walkthrough of `session`. See `Akshually.Reviewing.Walkthroughs.update_walkthrough/2`."
  @spec update_walkthrough(Session.t(), map()) ::
          {:ok, Walkthrough.t()} | {:error, :ended | String.t() | Exception.t()}
  defdelegate update_walkthrough(session, doc), to: Walkthroughs

  @doc "Whether at least one Round has been handed over on `session`."
  @spec has_rounds?(Session.t()) :: boolean()
  defdelegate has_rounds?(session), to: Walkthroughs

  @doc "The primary Walkthrough of `session`, with its Steps in order, or `nil`."
  @spec walkthrough(Session.t()) :: Walkthrough.t() | nil
  defdelegate walkthrough(session), to: Walkthroughs

  @doc "Every Walkthrough of `session`, by number, with its Steps in order."
  @spec walkthroughs(Session.t()) :: [Walkthrough.t()]
  defdelegate walkthroughs(session), to: Walkthroughs

  @doc "Marks `step` as visited by the human."
  @spec mark_step_visited(Step.t()) :: {:ok, Step.t()} | {:error, Exception.t()}
  defdelegate mark_step_visited(step), to: Walkthroughs

  @doc "Resolves a Step's code `pointer` against `session`'s repository. See `Akshually.Reviewing.Walkthroughs.resolve_pointer/3`."
  @spec resolve_pointer(Session.t(), map(), keyword()) :: map()
  defdelegate resolve_pointer(session, pointer, opts \\ []), to: Walkthroughs
end
