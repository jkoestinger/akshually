defmodule Akshually.Reviewing.Round do
  @moduledoc """
  A Round: one batch of feedback handed from the human to the agent in one go. It does not
  end the Review.

  Its `number` counts up from 1 within the Session. It stays the agent's next outcome
  until the agent acknowledges it, so a `review` call that died before printing it doesn't
  lose it.
  """

  use Ash.Resource,
    otp_app: :akshually,
    domain: Akshually.Reviewing,
    data_layer: AshSqlite.DataLayer

  alias Akshually.Reviewing.Comment
  alias Akshually.Reviewing.Session

  sqlite do
    table "rounds"
    repo Akshually.Repo
  end

  actions do
    defaults [:read]

    create :open do
      description "Opens the Round that carries the Drafts. Only `Session.hand_over_round` calls it."
      accept [:session_id, :number, :tree]
    end

    destroy :withdraw do
      description "The human took the Turn back before the agent got the Round. Only `Session.take_turn_back` calls it."
    end

    update :acknowledge do
      description "The agent got the Round."
      require_atomic? false

      validate attribute_equals(:acknowledged_at, nil),
        message: "this Round was acknowledged already"

      change set_attribute(:acknowledged_at, &DateTime.utc_now/0)
    end
  end

  attributes do
    uuid_v7_primary_key :id

    attribute :number, :integer, allow_nil?: false, public?: true
    attribute :acknowledged_at, :utc_datetime_usec, public?: true

    # The tree of the Changeset the human had in front of them when they handed it over, to
    # show what changed since. `nil` for a Round handed over before that was kept.
    attribute :tree, :string, public?: true

    create_timestamp :inserted_at
  end

  relationships do
    belongs_to :session, Session, allow_nil?: false, public?: true
    has_many :comments, Comment
  end
end
