defmodule Akshually.Repo do
  @moduledoc """
  The SQLite repo behind the `Akshually.Reviewing` domain.

  Its database path is given when `Akshually.Storage` starts it, since the state directory
  is only known at runtime. It runs on a single connection (`pool_size: 1`, set there).
  """

  use AshSqlite.Repo,
    otp_app: :akshually

  # Let Ash wrap write actions in a transaction, so a multi-step action rolls back as a
  # unit. This is the one switch for every resource: AshSqlite asks the repo, not the
  # resource. It needs the busy timeout the driver sets by default.
  @impl true
  def write_transactions?, do: true

  # exqlite bundles a newer SQLite than this; it is the oldest AshSqlite supports.
  @impl true
  def min_sqlite_version, do: %Version{major: 3, minor: 38, patch: 0}
end
