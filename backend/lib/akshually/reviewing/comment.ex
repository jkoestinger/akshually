defmodule Akshually.Reviewing.Comment do
  @moduledoc """
  A Comment: a single message inside a Thread, in markdown, optionally with a code
  suggestion.

  Until a Round carries it, it is a Draft, and the human can edit or discard their own. The
  agent's replies are no Drafts: the human sees them at once and no Round carries them. A
  co-Reviewer's opening Comment is `proposed`, a Draft of the agent's the human keeps, edits
  or discards.
  """

  use Ash.Resource,
    otp_app: :akshually,
    domain: Akshually.Reviewing,
    data_layer: AshSqlite.DataLayer,
    notifiers: [Ash.Notifier.PubSub]

  alias Akshually.Reviewing.Changes
  alias Akshually.Reviewing.ConversationRules
  alias Akshually.Reviewing.Round
  alias Akshually.Reviewing.Session
  alias Akshually.Reviewing.Thread

  sqlite do
    table "comments"
    repo Akshually.Repo
    migration_defaults proposed: "false"
  end

  actions do
    defaults [:read]

    create :write do
      description "Writes a Comment as a Draft. Only `Thread.start` calls it."
      accept [:thread_id, :session_id, :author, :body, :suggestion, :proposed]
    end

    create :reply do
      description "Either party answers in a Thread a Round carried. The human's reply is a Draft."
      accept [:thread_id, :session_id, :author, :body]
      argument :suggestion, :string, constraints: [allow_empty?: true, trim?: false]
      change Changes.Reply
    end

    create :reply_in_forge_thread do
      description "The human adds another reply Draft in a Thread already on the Forge."
      accept [:thread_id, :session_id, :body]
      argument :suggestion, :string, constraints: [allow_empty?: true, trim?: false]
      change set_attribute(:author, :human)

      change fn changeset, _context ->
        Ash.Changeset.before_action(changeset, fn changeset ->
          session_id = Ash.Changeset.get_attribute(changeset, :session_id)
          body = Ash.Changeset.get_attribute(changeset, :body)
          suggestion = Map.get(changeset.arguments, :suggestion)

          with :ok <- ConversationRules.check_open(session_id),
               :ok <- ConversationRules.check_comment(%{kind: :review}, body, suggestion) do
            changeset
          else
            {:error, message} -> Ash.Changeset.add_error(changeset, message)
          end
        end)
      end
    end

    update :withdraw do
      description "A withdrawn Round gives the human's Comment back as a Draft. Only taking the Turn back calls it."
      require_atomic? false
      change set_attribute(:round_id, nil)
    end

    update :edit do
      description "The human rewrites their own Draft."
      require_atomic? false
      accept [:body, :suggestion]
      change Changes.EditDraft
      change Changes.KeepDraft
    end

    update :keep do
      description "The human keeps a co-Reviewer's Draft: it is theirs from now on, and goes out with Publish."
      require_atomic? false
      change {Changes.KeepDraft, only_agent_drafts?: true}
    end

    update :carry do
      description "A Round carries the Draft to the agent. Only handing over a Round calls it."
      require_atomic? false
      argument :round_id, :uuid, allow_nil?: false
      change set_attribute(:round_id, arg(:round_id))
    end

    update :mark_published do
      description "A Publish sent the Draft to the Forge. Only the Session's `publish` calls it."
      accept [:published_at]
    end

    destroy :remove do
      description "Takes a Comment away with the Thread it was in. Only discarding the Draft that opened the Thread calls it."
    end

    destroy :discard do
      description "The human discards their own Draft; the one that opened a Thread takes it along."
      require_atomic? false
      change Changes.DiscardDraft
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

    attribute :author, :atom,
      allow_nil?: false,
      public?: true,
      constraints: [one_of: [:human, :agent]]

    attribute :body, :string,
      allow_nil?: false,
      public?: true,
      constraints: [allow_empty?: true, trim?: false]

    attribute :suggestion, :string, public?: true, constraints: [allow_empty?: true, trim?: false]

    # A co-Reviewer's Draft the human has not kept yet. Keeping or editing it makes it the
    # human's own; the agent's replies are not proposed.
    attribute :proposed, :boolean, allow_nil?: false, default: false, public?: true

    # When a Publish sent it to the Forge; until then, with no Round either, it is a Draft.
    attribute :published_at, :utc_datetime_usec, public?: true

    create_timestamp :inserted_at
  end

  relationships do
    belongs_to :thread, Thread, allow_nil?: false, public?: true
    # Kept beside the Thread's own, so a change to a Comment reaches its Session's page.
    belongs_to :session, Session, allow_nil?: false, public?: true
    # The Round that carried it; `nil` while it is a Draft.
    belongs_to :round, Round, public?: true
  end
end
