defmodule Akshually.StdinWatchTest do
  @moduledoc """
  The watch stops the VM when stdin closes, but not before the VM has finished booting: a
  stop during the boot skips the application's shutdown, which leaves the socket file behind.
  """

  use ExUnit.Case, async: true

  alias Akshually.StdinWatch

  # Taking over file descriptor 0 makes the VM log that it stole it from the terminal.
  @moduletag :capture_log

  # Starts a watch whose VM is `booted?` (an Agent holding a boolean) and whose stop reports
  # to the test, then has its stdin "close" by delivering the `:eof` its port would.
  defp watch_with_eof!(booted) do
    test = self()

    pid =
      start_supervised!(
        {StdinWatch,
         stop: fn -> send(test, :stopped) end, booted?: fn -> Agent.get(booted, & &1) end}
      )

    %{port: port} = :sys.get_state(pid)
    send(pid, {port, :eof})
    pid
  end

  test "it stops the VM once stdin closes and the VM has booted" do
    booted = start_supervised!({Agent, fn -> true end})

    watch_with_eof!(booted)

    assert_receive :stopped
  end

  test "it waits for the boot to finish before stopping the VM" do
    booted = start_supervised!({Agent, fn -> false end})

    pid = watch_with_eof!(booted)
    # The watch has handled the eof and is polling for the boot, once it answers a call.
    :sys.get_state(pid)
    refute_received :stopped

    Agent.update(booted, fn _ -> true end)

    assert_receive :stopped
  end
end
