defmodule Akshually.E2E.ShellContractTest do
  @moduledoc """
  What the Tauri shell relies on from the real backend release: it ends, and frees its socket
  and port, when the shell closes its stdin or goes away, and it refuses the pages to anything
  without the shell's token.
  """

  # The release is one OS process per test, each with its own directory.
  use ExUnit.Case, async: false

  alias Akshually.{E2E, Poll, TestRepo}

  @moduletag :e2e

  setup do
    dir = TestRepo.dir!()
    {:ok, listener} = :gen_tcp.listen(0, ip: {127, 0, 0, 1})
    {:ok, port} = :inet.port(listener)
    :gen_tcp.close(listener)

    release = E2E.release!()

    backend =
      Port.open({:spawn_executable, Path.join(release, "bin/akshually")}, [
        :binary,
        :exit_status,
        args: ["start"],
        env: [
          {~c"AKSHUALLY_STATE_DIR", String.to_charlist(dir)},
          {~c"AKSHUALLY_RUNTIME_DIR", String.to_charlist(dir)},
          {~c"AKSHUALLY_PORT", String.to_charlist("#{port}")},
          {~c"AKSHUALLY_TOKEN", ~c"the-launch-token"},
          {~c"AKSHUALLY_EXIT_ON_STDIN_EOF", ~c"1"}
        ]
      ])

    {:os_pid, os_pid} = Port.info(backend, :os_pid)
    on_exit(fn -> System.cmd("kill", ["-9", to_string(os_pid)], stderr_to_stdout: true) end)

    Poll.until("the backend to serve", fn ->
      match?({:ok, _}, :gen_tcp.connect({127, 0, 0, 1}, port, [], 200)) and
        File.exists?(Path.join(dir, "akshually.sock"))
    end)

    {:ok, dir: dir, port: port, backend: backend, os_pid: os_pid}
  end

  defp get(port, path) do
    {:ok, _} = Application.ensure_all_started(:inets)

    :httpc.request(:get, {~c"http://127.0.0.1:#{port}#{path}", []}, [autoredirect: false], [])
  end

  test "a request without the shell's token gets a 401, and with it, a redirect", %{port: port} do
    assert {:ok, {{_, 401, _}, _, _}} = get(port, "/")
    assert {:ok, {{_, 302, _}, _, _}} = get(port, "/?token=the-launch-token")
  end

  test "it stops, freeing its port and socket, when the shell closes its stdin", ctx do
    %{backend: backend, dir: dir, port: port} = ctx

    # Closing a port closes the pipe to the program's stdin, as the shell's end does.
    Port.close(backend)

    Poll.until("the backend to stop", fn ->
      :gen_tcp.connect({127, 0, 0, 1}, port, [], 200) == {:error, :econnrefused} and
        not File.exists?(Path.join(dir, "akshually.sock"))
    end)
  end
end
