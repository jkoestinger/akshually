defmodule Akshually.Reviewing.Session do
  @moduledoc """
  A Session: one continuous sitting between the human and at most one agent, here the
  Review of the local work on one branch of a repository, or of a Pull Request.

  The agent in it (`agent`) is the Author of local work, or a co-Reviewer of a Pull Request who
  raises Drafts for the human to keep, and whose questions-and-answers go in Rounds.

  Its Turn is whose move it waits on, and changes only through `hand_over_round`,
  `give_turn_to_human` and `take_turn_back`. Its Ending is how it ended, and only `approve`, `abandon` and `publish` (a Pull Request's) set it.
  Closing a Session is abandoning it: it ends as Abandoned, or as Closed for a co-review of
  local work. An ended Session stays the
  agent's current one until the agent acknowledges its outcome, so a call that died before
  printing it is told the outcome by the next `review` call.
  """

  use Ash.Resource,
    otp_app: :akshually,
    domain: Akshually.Reviewing,
    data_layer: AshSqlite.DataLayer,
    notifiers: [Ash.Notifier.PubSub]

  alias Akshually.Reviewing.Changes
  alias Akshually.Reviewing.Review
  alias Akshually.Reviewing.Round
  alias Akshually.Reviewing.Thread
  alias Akshually.Reviewing.Walkthrough

  sqlite do
    table "sessions"
    repo Akshually.Repo
    # So the migration can add the columns to a table that already holds Sessions.
    migration_defaults turn: "\"human\"", threads_opened: "0", source: "\"local\""
  end

  actions do
    defaults [:read]

    read :get do
      description "One Session by its id."
      argument :id, :uuid, allow_nil?: false
      get? true
      filter expr(id == ^arg(:id))
    end

    read :current do
      description "The Session the agent's next `review` call on this branch gets: not yet acknowledged."
      argument :repo, :string, allow_nil?: false
      argument :branch, :string, allow_nil?: false
      get? true

      filter expr(
               source == :local and repo == ^arg(:repo) and branch == ^arg(:branch) and
                 is_nil(acknowledged_at)
             )

      prepare build(sort: [inserted_at: :desc, id: :desc], limit: 1)
    end

    read :for_pull_request do
      description "The Sessions on Pull Request number `number` of `host` the agent hasn't acknowledged the end of, whatever their repository's case."
      argument :host, :string, allow_nil?: false
      argument :number, :integer, allow_nil?: false

      filter expr(
               source == :pull_request and forge_host == ^arg(:host) and number == ^arg(:number) and
                 is_nil(acknowledged_at)
             )

      prepare build(sort: [inserted_at: :desc, id: :desc])
    end

    read :listed do
      description "The Sessions the Window lists: every one the agent hasn't acknowledged the end of."
      filter expr(is_nil(acknowledged_at))
      prepare build(sort: [inserted_at: :desc, id: :desc])
    end

    create :open do
      description "Opens the Session for the local work on `branch` of `repo`, with its one Review."
      accept [:repo, :branch]
      argument :base_ref, :string
      argument :range, :string
      argument :untracked, :boolean
      # The agent that opens it: the Author of the work under Review (its `review` call), or a
      # co-Reviewer (its `draft`), who starts in its own Turn, out of the human's way. When
      # `walkthrough --review` opens a Session before `draft` or `review`, `agent` stays `nil`
      # and `turn` starts as `:agent` so the role is set cleanly by whichever command follows.
      argument :agent, :atom, constraints: [one_of: [:author, :co_reviewer]]
      argument :turn, :atom, constraints: [one_of: [:human, :agent]]
      change Changes.StartForAgent
      change Changes.OpenReview
    end

    create :open_pull_request do
      description "Opens the Session on a Pull Request, with its one Review pinned to the head the Forge had when it was opened."
      accept [:repo, :branch, :title, :forge_host, :number, :url]
      argument :head_sha, :string, allow_nil?: false
      argument :base_sha, :string, allow_nil?: false
      # An agent that opens it, as co-Reviewer, starts in its own Turn: out of the human's way.
      argument :agent, :atom, constraints: [one_of: [:co_reviewer]]
      change set_attribute(:source, :pull_request)
      change Changes.StartForAgent
      change Changes.OpenPullRequestReview
    end

    create :open_walkthrough do
      description "Opens a standalone Walkthrough Session, keyed by its Session ID."
      accept [:repo, :branch, :title]
      change set_attribute(:source, :walkthrough)
      change set_attribute(:agent, :author)
    end

    update :join do
      description "An agent takes part in the Session in a role. A Session has at most one agent, in one role."
      require_atomic? false
      argument :role, :atom, allow_nil?: false, constraints: [one_of: [:author, :co_reviewer]]
      validate attribute_equals(:ending, nil), message: "this Session has ended"
      change Changes.JoinAgent
    end

    update :request_again do
      description "The agent's `review` call attaches to the open Session, with its own options."
      require_atomic? false
      argument :base_ref, :string
      argument :range, :string
      argument :untracked, :boolean
      validate attribute_equals(:ending, nil), message: "this Session has ended"

      change fn changeset, _context ->
        if is_nil(changeset.data.agent) do
          Ash.Changeset.force_change_attribute(changeset, :agent, :author)
        else
          changeset
        end
      end

      change Changes.SetReviewOptions
    end

    update :approve do
      description "The human's Verdict on local work: gives the Review its Verdict and ends the Session as Approved."
      require_atomic? false
      validate attribute_equals(:ending, nil), message: "this Session has ended"

      validate attribute_equals(:source, :local),
        message: "a Pull Request's Verdict is given by Publishing, not by approving"

      validate attribute_does_not_equal(:agent, :co_reviewer),
        message: "a co-review has no Verdict: close it"

      validate attribute_equals(:turn, :human),
        message: "it's the agent's Turn: take the Turn back first"

      change set_attribute(:ending, :approved)
      change Changes.GiveVerdict
    end

    update :count_thread do
      description "A Thread was started: the next one gets the next number. Only `Thread.start` calls it."
      accept []
      require_atomic? false

      change fn changeset, _context ->
        Ash.Changeset.force_change_attribute(
          changeset,
          :threads_opened,
          changeset.data.threads_opened + 1
        )
      end
    end

    update :hand_over_round do
      description "The human hands every Draft over as a Round, and the Turn passes to the agent."
      require_atomic? false
      argument :tree, :string
      validate attribute_equals(:ending, nil), message: "this Session has ended"
      validate attribute_equals(:turn, :human), message: "it is the agent's Turn"
      change set_attribute(:turn, :agent)
      change Changes.HandOverRound
    end

    update :give_turn_to_human do
      description "The agent asks for review again: the Turn is the human's."
      require_atomic? false
      change set_attribute(:turn, :human)
    end

    update :retitle do
      description "Updates a standalone Walkthrough Session's title when its Walkthrough is revised."
      accept [:title]
      require_atomic? false
      validate attribute_equals(:ending, nil), message: "this Session has ended"
    end

    update :take_turn_back do
      description "The human takes the Turn back from an agent that works on, to go on drafting. Rounds the agent never got go back to being Drafts."
      require_atomic? false
      validate attribute_equals(:ending, nil), message: "this Session has ended"
      validate attribute_equals(:turn, :agent), message: "it's already your Turn"
      change set_attribute(:turn, :human)
      change Changes.WithdrawRounds
    end

    update :abandon do
      description "The human closes the Session without a Verdict. It ends as Abandoned and the agent is told to stop; except a co-review of local work, which ends as Closed, a normal end."
      require_atomic? false
      validate attribute_equals(:ending, nil), message: "this Session has ended"
      change Changes.EndWithoutVerdict
    end

    update :publish do
      description "The Forge took the human's review of the Pull Request: it has its Verdict and the Drafts sent are Published, and the Session ends as Published. Only `Reviewing.publish` calls it, after the Forge answered."
      require_atomic? false
      argument :verdict, :atom, allow_nil?: false
      argument :url, :string, allow_nil?: false
      argument :comment_ids, {:array, :uuid}, allow_nil?: false, default: []

      validate attribute_equals(:source, :pull_request),
        message: "only a Pull Request is published: local work ends with a Verdict"

      validate attribute_does_not_equal(:ending, :published),
        message: "this Pull Request is Published already: it takes no more Drafts or Publish"

      validate attribute_equals(:ending, nil),
        where: attribute_does_not_equal(:ending, :published),
        message: "this Session has ended"

      change set_attribute(:ending, :published)
      change Changes.PublishReview
    end

    update :release do
      description "An agent opening a Session on the Pull Request lets go of an ended one no agent was in: nobody is to be told how it ended."
      require_atomic? false
      validate present(:ending), message: "this Session hasn't ended"
      change Changes.ReleaseUnattended
    end

    update :acknowledge do
      description "The agent got the outcome: the next `review` call opens a new Session."
      require_atomic? false
      validate present(:ending), message: "this Session hasn't ended"

      validate attribute_equals(:acknowledged_at, nil),
        message: "this Session's outcome was acknowledged already"

      change set_attribute(:acknowledged_at, &DateTime.utc_now/0)
      change Changes.DiscardSessionBase
    end
  end

  pub_sub do
    module Akshually.PubSub
    prefix "session"
    # The Window shows Sessions without a reload: a page for one Session listens to
    # "session:<id>", the list of them to "session:changed".
    publish_all :update, [[:id, nil]], event: "changed"
    publish_all :create, ["changed"], event: "changed"
    publish_all :update, ["changed"], event: "changed"
  end

  attributes do
    uuid_v7_primary_key :id

    # The Review of local work, of a Pull Request on a Forge, or a standalone Walkthrough.
    attribute :source, :atom,
      allow_nil?: false,
      default: :local,
      public?: true,
      constraints: [one_of: [:local, :pull_request, :walkthrough]]

    # Local work: the repository's root and the branch. A Pull Request: `owner/repo` on its
    # Forge and its head branch.
    attribute :repo, :string, allow_nil?: false, public?: true
    attribute :branch, :string, allow_nil?: false, public?: true

    # Only a Pull Request's: its title, the Forge host (lower case), its number and web page.
    attribute :title, :string, public?: true
    attribute :forge_host, :string, public?: true
    attribute :number, :integer, public?: true
    attribute :url, :string, public?: true

    # The agent taking part, and in which role: a co-Reviewer raises Drafts for the human to
    # keep. Set by `join` and when an agent opens the Session, and by nothing else.
    attribute :agent, :atom, constraints: [one_of: [:author, :co_reviewer]], public?: true

    # Set by `approve`, `abandon` and `publish`, and by nothing else.
    attribute :ending, :atom,
      constraints: [one_of: [:approved, :abandoned, :closed, :published]],
      public?: true

    # Whose move the Session waits on. Set by `hand_over_round` and `give_turn_to_human`.
    attribute :turn, :atom,
      allow_nil?: false,
      default: :human,
      public?: true,
      constraints: [one_of: [:human, :agent]]

    # How many Threads were ever started, so a discarded Thread's number is never reused.
    attribute :threads_opened, :integer, allow_nil?: false, default: 0, public?: true

    attribute :acknowledged_at, :utc_datetime_usec, public?: true

    create_timestamp :inserted_at
    update_timestamp :updated_at
  end

  relationships do
    has_many :reviews, Review
    has_many :threads, Thread, sort: [number: :asc]
    has_many :rounds, Round, sort: [number: :asc]
    has_many :walkthroughs, Walkthrough, sort: [number: :asc]
  end
end
