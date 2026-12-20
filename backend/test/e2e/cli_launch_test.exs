defmodule Akshually.E2E.CliLaunchTest do
  # Launching the real backend release from the `akshually` CLI binary, attaching across calls,
  # restarting with persisted state, config loading, and headless window-guard enforcement.
  use Akshually.DataCase

  import Akshually.SocketClient

  alias Akshually.E2E
  alias Akshually.Poll
  alias Akshually.TestRepo

  @moduletag :e2e
  @moduletag timeout: 300_000

  describe "with the app launched by the CLI" do
    setup do
      dir = TestRepo.dir!()
      release = E2E.release!()

      env = [
        {"AKSHUALLY_STATE_DIR", dir},
        {"AKSHUALLY_RUNTIME_DIR", dir},
        {"AKSHUALLY_BACKEND", release},
        # No Window: the test serves the pages to nobody, and there may be no display.
        {"AKSHUALLY_HEADLESS", "1"},
        {"AKSHUALLY_TEST_CONTROL", "1"},
        # Not the developer's own settings.
        {"AKSHUALLY_CONFIG", Path.join(dir, "no-config.toml")}
      ]

      on_exit(fn -> stop_app(dir) end)
      {:ok, dir: dir, repo: TestRepo.init!(), env: env}
    end

    defp app_state(dir) do
      with {:ok, socket} <- try_connect(dir),
           :ok <- send_line(socket, %{v: Akshually.Socket.version(), op: "test.state"}),
           {:ok, line} <- :gen_tcp.recv(socket, 0, 2_000) do
        :gen_tcp.close(socket)
        with %{"ok" => state} <- Jason.decode!(line), do: state
      end
    end

    defp stop_app(dir) do
      case app_state(dir) do
        %{"pid" => pid} -> System.cmd("kill", [to_string(pid)])
        _ -> :ok
      end
    end

    defp wait_for_state(dir, ready) do
      Poll.until("the launched app to get there", fn ->
        case app_state(dir) do
          %{} = state -> ready.(state) && state
          _ -> nil
        end
      end)
    end

    test "the first review launches the app, the human approves, and a second call attaches",
         ctx do
      %{dir: dir, repo: repo, env: env} = ctx
      first = Task.async(fn -> E2E.cli(repo, ["review"], env) end)
      state = wait_for_state(dir, &(&1["sessions"] != []))
      [%{"id" => id, "repo" => ^repo}] = state["sessions"]

      human = %{v: Akshually.Socket.version(), op: "test.human", cmd: %{approve: %{session: id}}}
      assert %{"ok" => %{}} = call(dir, human)

      assert Task.await(first, 30_000) == {"Approved.\n", 0}

      # The app is still the same process: the second call attached to it.
      second = Task.async(fn -> E2E.cli(repo, ["review", "--format", "json"], env) end)
      again = wait_for_state(dir, &Enum.any?(&1["sessions"], fn s -> s["id"] != id end))
      assert again["pid"] == state["pid"]
      [%{"id" => next}] = Enum.reject(again["sessions"], &(&1["id"] == id))
      assert %{"ok" => %{}} = call(dir, %{human | cmd: %{approve: %{session: next}}})
      assert Task.await(second, 30_000) == {~s({"outcome":"approved"}\n), 0}
    end

    test "a Session base survives a restart of the app", ctx do
      %{dir: dir, repo: repo, env: env} = ctx
      TestRepo.write!(repo, "before.txt", "the human's work\n")
      assert {_, 0} = E2E.cli(repo, ["start"], env)
      %{"pid" => pid} = wait_for_state(dir, &is_map/1)
      {_, 0} = System.cmd("kill", [to_string(pid)])
      Poll.until("the app to stop", fn -> not is_map(app_state(dir)) end)

      TestRepo.write!(repo, "after.txt", "the agent's work\n")
      cli = Task.async(fn -> E2E.cli(repo, ["review"], env) end)

      %{"sessions" => [%{"id" => id, "files" => files}]} =
        wait_for_state(dir, &(&1["sessions"] != []))

      assert files == ["after.txt"]

      call(dir, %{
        v: Akshually.Socket.version(),
        op: "test.human",
        cmd: %{approve: %{session: id}}
      })

      Task.await(cli, 30_000)
    end

    test "the launched app reads the config file AKSHUALLY_CONFIG names", ctx do
      %{dir: dir, repo: repo, env: env} = ctx
      config = Path.join(dir, "config.toml")
      File.write!(config, "untracked = false\n")
      env = List.keystore(env, "AKSHUALLY_CONFIG", 0, {"AKSHUALLY_CONFIG", config})
      TestRepo.write!(repo, "tracked.txt", "t\n")
      TestRepo.commit!(repo, "tracked")
      TestRepo.write!(repo, "tracked.txt", "edited\n")
      TestRepo.write!(repo, "untracked.txt", "u\n")

      cli = Task.async(fn -> E2E.cli(repo, ["review"], env) end)

      %{"sessions" => [%{"id" => id, "files" => files}]} =
        wait_for_state(dir, &(&1["sessions"] != []))

      assert files == ["tracked.txt"]

      call(dir, %{
        v: Akshually.Socket.version(),
        op: "test.human",
        cmd: %{approve: %{session: id}}
      })

      Task.await(cli, 30_000)
    end

    test "the launched headless app serves no page: it has no Window to open one", ctx do
      %{dir: dir, repo: repo, env: env} = ctx
      TestRepo.write!(repo, "README.md", "goodbye\n")
      cli = Task.async(fn -> E2E.cli(repo, ["review"], env) end)
      %{"sessions" => [%{"id" => id}]} = wait_for_state(dir, &(&1["sessions"] != []))
      [_, port] = Regex.run(~r{127\.0\.0\.1:(\d+)}, File.read!(Path.join(dir, "app.log")))

      {:ok, _} = Application.ensure_all_started(:inets)
      url = ~c"http://127.0.0.1:#{port}/sessions/#{id}"

      # Started without a Window token, the backend answers a page as it does a wrong token.
      assert {:ok, {{_, 401, _}, _headers, body}} =
               :httpc.request(:get, {url, []}, [], body_format: :binary)

      refute body =~ "Approve"

      call(dir, %{
        v: Akshually.Socket.version(),
        op: "test.human",
        cmd: %{approve: %{session: id}}
      })

      Task.await(cli, 30_000)
    end
  end
end
