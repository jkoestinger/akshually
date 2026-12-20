defmodule Akshually.Reviewing.Thread do
  @moduledoc """
  A Thread: a conversation anchored to one place in a Changeset.

  Its `number` names it within its Session (`T1`, `T2`, …) and counts up for good: a
  discarded Thread's number is never given again. It keeps the code it was written
  against as its `excerpt`. Threads are only started through `start`, and go when their
  opening Draft is discarded.

  It is Resolved once either party marks it (`resolved_by`), and the human can reopen it:
  the next Round tells the agent of a reopening, even without a new Comment, and
  `reopened_round_id` says which Round did. Who may do what is in `ConversationRules`.
  """

  use Ash.Resource,
    otp_app: :akshually,
    domain: Akshually.Reviewing,
    data_layer: AshSqlite.DataLayer,
    notifiers: [Ash.Notifier.PubSub]

  alias Akshually.Reviewing.Changes
  alias Akshually.Reviewing.Comment
  alias Akshually.Reviewing.Session
  alias Akshually.Reviewing.Walkthrough

  sqlite do
    table "threads"
    repo Akshually.Repo
    # So the migration can add the columns to a table that already holds Threads.
    migration_defaults outdated: "false", reopened: "false", walkthrough_requested: "false"
  end

  actions do
    defaults [:read]

    destroy :discard do
      description "Takes the Thread away with its opening Draft. Only `Comment.discard` calls it."
    end

    update :resolve do
      description "Either party marks the Thread as dealt with."
      require_atomic? false
      argument :by, :atom, allow_nil?: false, constraints: [one_of: [:human, :agent]]
      change {Changes.CheckThreadAction, action: :resolve}
      change set_attribute(:resolved_by, arg(:by))
      # A reopening not yet handed over no longer needs telling.
      change set_attribute(:reopened, false)
    end

    update :reopen do
      description "The human reopens a Resolved Thread; the next Round tells the agent."
      require_atomic? false
      change {Changes.CheckThreadAction, action: :reopen}
      change set_attribute(:resolved_by, nil)
      change set_attribute(:reopened, true)
    end

    update :carry_reopening do
      description "A Round tells the agent of the reopening. Only handing over a Round calls it."
      require_atomic? false
      argument :round_id, :uuid, allow_nil?: false
      change set_attribute(:reopened, false)
      change set_attribute(:reopened_round_id, arg(:round_id))
    end

    update :withdraw_reopening do
      description "The Round that told of the reopening is withdrawn: it needs telling again, unless the Thread is Resolved again."
      require_atomic? false

      change fn changeset, _context ->
        changeset
        |> Ash.Changeset.force_change_attribute(:reopened_round_id, nil)
        |> Ash.Changeset.force_change_attribute(:reopened, changeset.data.resolved_by == nil)
      end
    end

    update :reanchor do
      description "The Thread follows its code in a new Changeset, or becomes Outdated."
      accept [:start_line, :end_line, :outdated]
    end

    update :mark_step_outdated do
      description "Marks a Walkthrough Step Thread Outdated when its Step is removed (or clears it if restored), keeping its captured title or excerpt."
      accept [:outdated, :excerpt]
    end

    create :reply_in_forge_thread do
      description "The human's first reply Draft in a Thread already on the Forge opens this Thread for the replies in it."
      accept []
      argument :session_id, :uuid, allow_nil?: false
      argument :remote, :map, allow_nil?: false
      argument :body, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false]
      argument :suggestion, :string, constraints: [allow_empty?: true, trim?: false]
      change Changes.ReplyInForgeThread
    end

    create :resolve_in_forge_thread do
      description "The human marks a Thread already on the Forge Resolved or reopens it, with no reply: opens this Thread for what Publish does there."
      accept []
      argument :session_id, :uuid, allow_nil?: false
      argument :remote, :map, allow_nil?: false
      argument :resolution, :atom, allow_nil?: false, constraints: [one_of: [:resolve, :reopen]]
      change Changes.ReplyInForgeThread
    end

    update :ask_forge_resolution do
      description "What Publish does to this Forge Thread's Resolved state: nothing (`nil`) when the human wants what the Forge has."
      require_atomic? false
      argument :resolution, :atom, constraints: [one_of: [:resolve, :reopen]]
      change Changes.CheckSessionOpen
      change set_attribute(:forge_resolution, arg(:resolution))
    end

    create :start do
      description "The human opens a Thread at an Anchor with a first Comment, a Draft."
      accept []
      argument :session_id, :uuid, allow_nil?: false
      argument :anchor, :map, allow_nil?: false
      argument :body, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false]
      argument :suggestion, :string, constraints: [allow_empty?: true, trim?: false]

      # Who writes the opening Comment: the agent's is a co-Reviewer's Draft for the human to keep.
      argument :by, :atom, default: :human, constraints: [one_of: [:human, :agent]]
      argument :walkthrough_requested, :boolean, default: false
      change Changes.StartThread
    end
  end

  pub_sub do
    module Akshually.PubSub
    prefix "session"
    publish_all :create, [:session_id], event: "changed"
    publish_all :update, [:session_id], event: "changed"
    publish_all :destroy, [:session_id], event: "changed"
  end

  attributes do
    uuid_v7_primary_key :id

    attribute :number, :integer, allow_nil?: false, public?: true

    attribute :kind, :atom,
      allow_nil?: false,
      public?: true,
      constraints: [one_of: [:lines, :file, :review, :walkthrough, :step, :step_lines]]

    attribute :path, :string, public?: true
    attribute :side, :atom, public?: true, constraints: [one_of: [:old, :new]]
    attribute :start_line, :integer, public?: true
    attribute :end_line, :integer, public?: true
    attribute :walkthrough_number, :integer, public?: true
    attribute :step_id, :string, public?: true

    attribute :excerpt, :string,
      allow_nil?: false,
      default: "",
      public?: true,
      constraints: [allow_empty?: true, trim?: false]

    # Who marked it Resolved, while it is.
    attribute :resolved_by, :atom, public?: true, constraints: [one_of: [:human, :agent]]

    # The human reopened it and no Round has told the agent yet.
    attribute :reopened, :boolean, allow_nil?: false, default: false, public?: true

    # The Round that told the agent of the reopening, until it is withdrawn.
    attribute :reopened_round_id, :uuid

    # Whether its Anchor no longer exists in the Changeset: it keeps its last Anchor and its
    # excerpt. Set by `reanchor`.
    attribute :outdated, :boolean, allow_nil?: false, default: false, public?: true

    # The human started this Thread via "Ask for walkthrough" to request a Walkthrough from the agent.
    attribute :walkthrough_requested, :boolean, allow_nil?: false, default: false, public?: true

    # The Forge's id of the Thread this one replies in, on a Pull Request: such a Thread holds
    # only the human's reply Drafts, and the Forge's own Comments are shown from the Forge.
    attribute :forge_id, :string, public?: true

    # On such a Thread: whether the human wants Publish to mark it Resolved or reopen it on
    # the Forge (when the Forge's own state isn't that already). Cleared once Published.
    attribute :forge_resolution, :atom, public?: true, constraints: [one_of: [:resolve, :reopen]]

    create_timestamp :inserted_at
  end

  relationships do
    belongs_to :session, Session, allow_nil?: false, public?: true
    belongs_to :walkthrough, Walkthrough, allow_nil?: true, public?: true
    has_many :comments, Comment, sort: [inserted_at: :asc, id: :asc]
  end

  calculations do
    calculate :open?, :boolean, expr(is_nil(session.ending)) do
      description "Whether its Session is still open: an ended one takes no more from either party."
      public? true
    end

    calculate :co_review?,
              :boolean,
              expr(session.source == :pull_request or session.agent == :co_reviewer) do
      description "Whether the agent co-reviews its Session (always on a Pull Request): only questions on the agent's Drafts go to it, and a reopened Thread is not told."
      public? true
    end

    calculate :on_pull_request?, :boolean, expr(session.source == :pull_request) do
      description "Whether its Session is on a Pull Request, where only questions on the agent's Drafts go to the agent."
      public? true
    end
  end

  identities do
    # A Forge Thread has one row for the replies in it (nil ids are all distinct).
    identity :forge_thread, [:session_id, :forge_id]
  end
end
