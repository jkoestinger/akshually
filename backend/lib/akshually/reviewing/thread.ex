defmodule Akshually.Reviewing.Thread do
  @moduledoc """
  A Thread: a conversation anchored to one place in a Changeset.

  Its `number` names it within its Session (`T1`, `T2`, …) and counts up for good: a
  discarded Thread's number is never given again. It keeps the code it was written
  against as its `excerpt`. Threads are only started through `start`, and go when their
  opening Draft is discarded.
  """

  use Ash.Resource,
    otp_app: :akshually,
    domain: Akshually.Reviewing,
    data_layer: AshSqlite.DataLayer,
    notifiers: [Ash.Notifier.PubSub]

  alias Akshually.Reviewing.Changes
  alias Akshually.Reviewing.Comment
  alias Akshually.Reviewing.Session

  sqlite do
    table "threads"
    repo Akshually.Repo
    migration_defaults outdated: "false"
  end

  actions do
    defaults [:read]

    destroy :discard do
      description "Takes the Thread away with its opening Draft. Only `Comment.discard` calls it."
    end

    update :reanchor do
      description "The Thread follows its code in a new Changeset, or becomes Outdated."
      accept [:start_line, :end_line, :outdated]
    end

    create :reply_in_forge_thread do
      description "The human's first reply Draft in a Thread already on the Forge opens this Thread for the replies in it."
      accept []
      argument :session_id, :uuid, allow_nil?: false
      argument :remote, :map, allow_nil?: false
      argument :body, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false]
      change Changes.ReplyInForgeThread
    end

    create :start do
      description "The human opens a Thread at an Anchor with a first Comment, a Draft."
      accept []
      argument :session_id, :uuid, allow_nil?: false
      argument :anchor, :map, allow_nil?: false
      argument :body, :string, allow_nil?: false, constraints: [allow_empty?: true, trim?: false]
      argument :suggestion, :string, constraints: [allow_empty?: true, trim?: false]
      change Changes.StartThread
    end
  end

  pub_sub do
    module AkshuallyWeb.Endpoint
    prefix "session"
    publish_all :create, [:session_id], event: "changed"
    publish_all :destroy, [:session_id], event: "changed"
  end

  attributes do
    uuid_v7_primary_key :id

    attribute :number, :integer, allow_nil?: false, public?: true

    attribute :kind, :atom,
      allow_nil?: false,
      public?: true,
      constraints: [one_of: [:lines, :file, :review]]

    attribute :path, :string, public?: true
    attribute :side, :atom, public?: true, constraints: [one_of: [:old, :new]]
    attribute :start_line, :integer, public?: true
    attribute :end_line, :integer, public?: true

    attribute :excerpt, :string,
      allow_nil?: false,
      default: "",
      public?: true,
      constraints: [allow_empty?: true, trim?: false]

    # Whether its Anchor no longer exists in the Changeset: it keeps its last Anchor and its
    # excerpt. Set by `reanchor`.
    attribute :outdated, :boolean, allow_nil?: false, default: false, public?: true

    # The Forge's id of the Thread this one replies in, on a Pull Request: such a Thread holds
    # only the human's reply Drafts, and the Forge's own Comments are shown from the Forge.
    attribute :forge_id, :string, public?: true

    create_timestamp :inserted_at
  end

  relationships do
    belongs_to :session, Session, allow_nil?: false, public?: true
    has_many :comments, Comment, sort: [inserted_at: :asc, id: :asc]
  end

  identities do
    # A Forge Thread has one row for the replies in it (nil ids are all distinct).
    identity :forge_thread, [:session_id, :forge_id]
  end
end
