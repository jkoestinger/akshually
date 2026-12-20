defmodule Akshually.DataCase do
  @moduledoc """
  The setup for tests that use the domain: the real database, emptied before each test.

  Tests using it must not run async, since they share the one database.
  """

  use ExUnit.CaseTemplate

  use Boundary, top_level?: true, check: [in: false, out: false]

  setup do
    Akshually.DataCase.empty_tables()
    :ok
  end

  @doc "Deletes every Session and what hangs on it."
  @spec empty_tables() :: :ok
  def empty_tables do
    # Break the walkthroughs <-> threads FK link before deleting both tables.
    Akshually.Repo.query!("update walkthroughs set requested_by_thread_id = null")

    # Straight to the tables: the domain has no way to delete, and tests must start clean.
    Enum.each(
      [
        "viewed_files",
        "comments",
        "threads",
        "steps",
        "walkthroughs",
        "rounds",
        "reviews",
        "sessions",
        "session_bases",
        "preferences"
      ],
      &Akshually.Repo.query!("delete from #{&1}")
    )
  end
end
