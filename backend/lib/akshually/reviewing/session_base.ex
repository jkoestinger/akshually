defmodule Akshually.Reviewing.SessionBase do
  @moduledoc """
  A Session base: a snapshot of the working tree on one branch of a repository, taken by
  the agent's `start`, so that its Review shows only what changed since.

  It is recorded before the Session exists, so it belongs to the repository and branch and
  not to a Session. Recording another replaces it; it is dropped when the Session on that
  branch ends and the agent has its outcome. It is a tree in git's object database, and
  stays in the database across restarts.
  """

  use Ash.Resource,
    otp_app: :akshually,
    domain: Akshually.Reviewing,
    data_layer: AshSqlite.DataLayer

  sqlite do
    table "session_bases"
    repo Akshually.Repo
  end

  actions do
    defaults [:read, :destroy]

    read :for_branch do
      description "The Session base of `branch` in `repo`, if there is one."
      argument :repo, :string, allow_nil?: false
      argument :branch, :string, allow_nil?: false
      get? true
      filter expr(repo == ^arg(:repo) and branch == ^arg(:branch))
    end

    create :record do
      description "Records `tree` as the Session base of the branch, replacing the one it had."
      accept [:repo, :branch, :tree]
      upsert? true
      upsert_identity :branch_in_repo
      upsert_fields [:tree]
    end
  end

  attributes do
    uuid_v7_primary_key :id

    attribute :repo, :string, allow_nil?: false, public?: true
    attribute :branch, :string, allow_nil?: false, public?: true
    # The id of the tree object that snapshots the working tree.
    attribute :tree, :string, allow_nil?: false, public?: true

    create_timestamp :inserted_at
    update_timestamp :updated_at
  end

  identities do
    identity :branch_in_repo, [:repo, :branch]
  end
end
