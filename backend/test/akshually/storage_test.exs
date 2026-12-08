defmodule Akshually.StorageTest do
  # Starts its own repos, one at a time, beside the application's.
  use ExUnit.Case, async: false

  alias Akshually.Storage

  @moduletag :tmp_dir

  defp start_storage(state_dir) do
    name = :"storage_#{System.unique_integer([:positive])}"

    {:ok, pid} =
      Storage.start_link(
        state_dir: state_dir,
        name: name,
        repo_opts: [pool: DBConnection.ConnectionPool]
      )

    pid
  end

  defp stop(pid) do
    ref = Process.monitor(pid)
    Supervisor.stop(pid)
    assert_receive {:DOWN, ^ref, _, _, _}
  end

  test "starting on a missing directory creates it and the database", %{tmp_dir: tmp} do
    state_dir = Path.join(tmp, "not/yet/there")

    pid = start_storage(state_dir)

    assert File.regular?(Storage.database_path(state_dir))
    stop(pid)
  end

  test "a second start with nothing to migrate succeeds", %{tmp_dir: tmp} do
    stop(start_storage(tmp))

    pid = start_storage(tmp)

    assert Process.alive?(pid)
    assert File.regular?(Storage.database_path(tmp))
    stop(pid)
  end

  test "the old app's files are never read or changed", %{tmp_dir: tmp} do
    old = %{
      "session-bases.json" => ~s({"repo":"abc"}),
      "inbox.json" => "[]",
      "diff-layout.json" => ~s("stacked"),
      "app.lock" => "1234",
      "app.log" => "line\n",
      "sessions/one.json" => "{}"
    }

    for {name, content} <- old do
      path = Path.join(tmp, name)
      File.mkdir_p!(Path.dirname(path))
      File.write!(path, content)
    end

    stop(start_storage(tmp))

    for {name, content} <- old, do: assert(File.read!(Path.join(tmp, name)) == content)
    ours = ~w(akshually.db akshually.db-shm akshually.db-wal)

    assert Enum.sort(File.ls!(tmp) -- ours) ==
             ~w(app.lock app.log diff-layout.json inbox.json session-bases.json sessions)
  end
end
