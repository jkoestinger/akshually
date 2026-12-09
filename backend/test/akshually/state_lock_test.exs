defmodule Akshually.StateLockTest do
  # One backend per state directory, whatever runtime directory each was given: the socket
  # alone can't tell, since two backends with different sockets would migrate and write the
  # same database.
  use ExUnit.Case, async: true

  alias Akshually.StateLock

  @moduletag :tmp_dir

  test "a second backend on the same state directory is refused while the first runs", %{
    tmp_dir: dir
  } do
    assert :ok = StateLock.acquire(dir)

    assert {:error, {:already_running, ^dir}} = StateLock.acquire(dir)
  end

  test "the state directory is free again once the first backend released it", %{tmp_dir: dir} do
    :ok = StateLock.acquire(dir)

    :ok = StateLock.release(dir)

    assert :ok = StateLock.acquire(dir)
  end

  test "a lock left by a backend that died is taken over", %{tmp_dir: dir} do
    File.write!(Path.join(dir, "akshually.lock"), "#{dead_os_pid()}\n")

    assert :ok = StateLock.acquire(dir)
  end

  test "another state directory is not affected", %{tmp_dir: dir} do
    other = Path.join(dir, "other")
    File.mkdir_p!(other)
    :ok = StateLock.acquire(dir)

    assert :ok = StateLock.acquire(other)
  end

  # The OS pid of a process that has ended.
  defp dead_os_pid do
    port =
      Port.open({:spawn_executable, "/bin/sh"}, [:binary, :exit_status, args: ["-c", "echo $$"]])

    receive do
      {^port, {:data, pid}} -> receive(do: ({^port, {:exit_status, 0}} -> String.trim(pid)))
    end
  end
end
