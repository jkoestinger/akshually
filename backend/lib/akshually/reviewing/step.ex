defmodule Akshually.Reviewing.Step do
  @moduledoc """
  One ordered stop in a Walkthrough, pairing markdown prose with focused code pointers to
  repository files or Changeset diff hunks.

  `step_id` is stable across Walkthrough revisions so Threads anchored to a Step stay
  attached when Steps are edited or reordered.
  """

  use Ash.Resource,
    otp_app: :akshually,
    domain: Akshually.Reviewing,
    data_layer: AshSqlite.DataLayer

  alias Akshually.Reviewing.Walkthrough

  sqlite do
    table "steps"
    repo Akshually.Repo
  end

  actions do
    defaults [:read]

    create :create do
      description "Creates a Step in a Walkthrough."
      accept [:walkthrough_id, :step_id, :position, :title, :body, :pointers, :visited]
    end

    update :mark_visited do
      description "Marks this Step as visited by the human."
      accept []
      change set_attribute(:visited, true)
    end

    update :revise do
      description "Updates a Step's position, title, prose, and code pointers while keeping its stable `step_id` and `visited` state."
      accept [:position, :title, :body, :pointers]
    end

    destroy :remove do
      description "Removes a Step omitted from a Walkthrough revision."
    end
  end

  attributes do
    uuid_v7_primary_key :id

    attribute :step_id, :string, allow_nil?: false, public?: true
    attribute :position, :integer, allow_nil?: false, public?: true
    attribute :title, :string, allow_nil?: false, public?: true
    attribute :body, :string, allow_nil?: false, default: "", public?: true
    attribute :pointers, {:array, :map}, allow_nil?: false, default: [], public?: true
    attribute :visited, :boolean, allow_nil?: false, default: false, public?: true

    create_timestamp :inserted_at
    update_timestamp :updated_at
  end

  relationships do
    belongs_to :walkthrough, Walkthrough, allow_nil?: false, public?: true
  end

  identities do
    identity :unique_step_id_per_walkthrough, [:walkthrough_id, :step_id]
  end
end
