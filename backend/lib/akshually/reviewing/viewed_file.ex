defmodule Akshually.Reviewing.ViewedFile do
  @moduledoc """
  A file the human ticked as viewed in a Session, with a fingerprint of the file as it was
  then (see `Akshually.Changeset.fingerprint/2`). The tick counts only while the file still
  has that fingerprint: once the file changes, the tick is dropped for good, even if the file
  changes back. It stays in the database across restarts.
  """

  use Ash.Resource,
    otp_app: :akshually,
    domain: Akshually.Reviewing,
    data_layer: AshSqlite.DataLayer

  alias Akshually.Reviewing.Session

  sqlite do
    table "viewed_files"
    repo Akshually.Repo
  end

  actions do
    defaults [:read, :destroy]

    read :for_session do
      argument :session_id, :uuid, allow_nil?: false
      filter expr(session_id == ^arg(:session_id))
    end

    create :tick do
      description "Ticks `path` as viewed as it is now, replacing an earlier tick of it."
      accept [:session_id, :path, :fingerprint]
      upsert? true
      upsert_identity :path_in_session
      upsert_fields [:fingerprint]
    end
  end

  attributes do
    uuid_v7_primary_key :id

    attribute :path, :string, allow_nil?: false, public?: true
    attribute :fingerprint, :string, allow_nil?: false, public?: true
  end

  relationships do
    belongs_to :session, Session, allow_nil?: false, public?: true
  end

  identities do
    identity :path_in_session, [:session_id, :path]
  end
end
