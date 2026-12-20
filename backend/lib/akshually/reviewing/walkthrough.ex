defmodule Akshually.Reviewing.Walkthrough do
  @moduledoc """
  A Walkthrough: an ordered sequence of Steps explaining a Changeset, part of a Changeset,
  or a concept in a repository.

  A standalone Walkthrough Session holds one Walkthrough (`number: 1`). A Review Session may
  hold several (`W1`, `W2`, …).
  """

  use Ash.Resource,
    otp_app: :akshually,
    domain: Akshually.Reviewing,
    data_layer: AshSqlite.DataLayer

  alias Akshually.Reviewing.Session
  alias Akshually.Reviewing.Step
  alias Akshually.Reviewing.Thread

  sqlite do
    table "walkthroughs"
    repo Akshually.Repo

    references do
      reference :requested_by_thread, on_delete: :nilify
    end
  end

  actions do
    defaults [:read]

    create :create do
      description "Creates a Walkthrough attached to a Session."
      accept [:session_id, :number, :title, :summary, :requested_by_thread_id]
    end

    update :revise do
      description "Updates a Walkthrough's title and summary during a Step revision."
      accept [:title, :summary]
    end
  end

  attributes do
    uuid_v7_primary_key :id

    attribute :number, :integer, allow_nil?: false, default: 1, public?: true
    attribute :title, :string, allow_nil?: false, public?: true
    attribute :summary, :string, public?: true

    create_timestamp :inserted_at
    update_timestamp :updated_at
  end

  relationships do
    belongs_to :session, Session, allow_nil?: false, public?: true
    belongs_to :requested_by_thread, Thread, allow_nil?: true, public?: true
    has_many :steps, Step, sort: [position: :asc]
  end

  identities do
    identity :unique_number_per_session, [:session_id, :number]
  end
end
