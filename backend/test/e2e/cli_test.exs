defmodule Akshually.E2E.CliTest do
  # The real `akshually` binary against the backend, over the socket. What an agent sees:
  # blocking, stdout, exit codes and attaching to the running app.
  use Akshually.DataCase

  import Akshually.SocketClient

  alias Akshually.E2E
  alias Akshually.Poll
  alias Akshually.Reviewing
  alias Akshually.TestRepo

  @moduletag :e2e
  @moduletag timeout: 300_000

  defp env(dir),
    do: [
      {"AKSHUALLY_STATE_DIR", dir},
      {"AKSHUALLY_RUNTIME_DIR", dir},
      {"AKSHUALLY_NO_LAUNCH", "1"}
    ]

  defp wait_for_session do
    Poll.until("the review call to reach the backend", fn ->
      List.first(Reviewing.list_sessions!())
    end)
  end

  describe "against the backend served in this VM" do
    setup do
      dir = TestRepo.dir!()
      start_supervised!({Akshually.Socket, runtime_dir: dir})
      {:ok, dir: dir, repo: TestRepo.init!()}
    end

    test "review blocks until the human approves, then prints Approved. and exits 0", %{
      dir: dir,
      repo: repo
    } do
      cli = Task.async(fn -> E2E.cli(repo, ["review"], env(dir)) end)
      session = wait_for_session()
      assert Task.yield(cli, 200) == nil

      {:ok, _} = Reviewing.approve(session)

      assert Task.await(cli, 10_000) == {"Approved.\n", 0}
    end

    test "review --format json prints the outcome as JSON", %{dir: dir, repo: repo} do
      cli = Task.async(fn -> E2E.cli(repo, ["review", "--format", "json"], env(dir)) end)
      {:ok, _} = Reviewing.approve(wait_for_session())

      assert Task.await(cli, 10_000) == {~s({"outcome":"approved"}\n), 0}
    end

    test "review acknowledges what it printed, so the next call is a new Review", %{
      dir: dir,
      repo: repo
    } do
      first = Task.async(fn -> E2E.cli(repo, ["review"], env(dir)) end)
      session = wait_for_session()
      {:ok, _} = Reviewing.approve(session)
      Task.await(first, 10_000)

      second = Task.async(fn -> E2E.cli(repo, ["review"], env(dir)) end)

      next =
        Poll.until("the second review to open a new Session", fn ->
          Enum.find(Reviewing.list_sessions!(), &(&1.id != session.id))
        end)

      {:ok, _} = Reviewing.approve(next)
      assert Task.await(second, 10_000) == {"Approved.\n", 0}
    end

    test "an outcome the CLI never printed goes to the next review call", %{dir: dir, repo: repo} do
      # A client that takes the outcome and goes away before acknowledging, as a killed CLI does.
      socket = connect(dir)
      :ok = send_line(socket, %{v: 3, op: "review", cwd: repo})
      {:ok, _} = Reviewing.approve(wait_for_session())
      assert %{"ok" => %{"outcome" => "approved"}} = read(socket)
      :gen_tcp.close(socket)

      assert E2E.cli(repo, ["review"], env(dir)) == {"Approved.\n", 0}
    end

    defp repo_with_work(repo) do
      TestRepo.write!(repo, "lib.rs", "fn a() {}\n")
      TestRepo.commit!(repo, "base")
      TestRepo.write!(repo, "lib.rs", "fn a() {}\nfn b() {}\nfn c() {}\n")
    end

    defp hand_over(repo, threads) do
      session = wait_for_session()

      for {anchor, body} <- threads,
          do: {:ok, _} = Reviewing.start_thread(session, anchor, body)

      assert session.repo == repo
      {:ok, _round} = Reviewing.hand_over_round(session)
    end

    test "review prints the handed over Round as markdown and exits 0", %{dir: dir, repo: repo} do
      repo_with_work(repo)
      cli = Task.async(fn -> E2E.cli(repo, ["review"], env(dir)) end)

      hand_over(repo, [
        {%{kind: :lines, side: :new, path: "lib.rs", start: 2, end: 3},
         "Why two?\n\n- one is enough"},
        {%{kind: :lines, side: :old, path: "lib.rs", start: 1, end: 1}, "Keep `a`."},
        {%{kind: :file, path: "lib.rs"}, "Split this file."},
        {%{kind: :review}, "Add a changelog entry."}
      ])

      assert Task.await(cli, 10_000) ==
               {"# Round 1\n\n" <>
                  "The human handed over 4 Threads. Address each one, answer it with " <>
                  "`akshually reply <thread> \"…\"` or `akshually resolve <thread>`, then run " <>
                  "`akshually review` again.\n\n" <>
                  "## T1 · lib.rs, new lines 2-3\n\n```\nfn b() {}\nfn c() {}\n```\n\n" <>
                  "Why two?\n\n- one is enough\n\n" <>
                  "## T2 · lib.rs, old line 1\n\n```\nfn a() {}\n```\n\nKeep `a`.\n\n" <>
                  "## T3 · lib.rs, whole file\n\nSplit this file.\n\n" <>
                  "## T4 · whole Review\n\nAdd a changelog entry.\n", 0}
    end

    test "review --format json prints the Round as JSON", %{dir: dir, repo: repo} do
      repo_with_work(repo)
      cli = Task.async(fn -> E2E.cli(repo, ["review", "--format", "json"], env(dir)) end)

      hand_over(repo, [
        {%{kind: :lines, side: :new, path: "lib.rs", start: 2, end: 3}, "Why two?"}
      ])

      {out, 0} = Task.await(cli, 10_000)

      assert Jason.decode!(out) == %{
               "outcome" => "round",
               "number" => 1,
               "threads" => [
                 %{
                   "id" => "T1",
                   "anchor" => %{
                     "kind" => "lines",
                     "path" => "lib.rs",
                     "side" => "new",
                     "start" => 2,
                     "end" => 3
                   },
                   "excerpt" => "fn b() {}\nfn c() {}\n",
                   "comments" => [%{"author" => "human", "body" => "Why two?", "round" => 1}],
                   "resolved" => nil,
                   "outdated" => false,
                   "reopened" => false
                 }
               ]
             }
    end

    test "a Round the CLI never printed is printed by the next review call", %{
      dir: dir,
      repo: repo
    } do
      repo_with_work(repo)
      # A client that takes the Round and goes away before acknowledging, as a killed CLI does.
      socket = connect(dir)
      :ok = send_line(socket, %{v: 3, op: "review", cwd: repo})
      hand_over(repo, [{%{kind: :review}, "Add a changelog entry."}])
      assert %{"ok" => %{"outcome" => "round"}} = read(socket)
      :gen_tcp.close(socket)

      {out, 0} = E2E.cli(repo, ["review"], env(dir))

      assert out =~ "# Round 1\n"
      assert out =~ "## T1 · whole Review\n\nAdd a changelog entry.\n"
    end

    test "review outside a repository exits 1 and says why", %{dir: dir} do
      outside = TestRepo.dir!()

      {out, status} = E2E.cli(outside, ["review"], env(dir))

      assert status == 1
      assert out =~ "not a git repository"
    end

    test "a call fails with a clear error when no app runs and launching is off" do
      lonely = TestRepo.dir!()

      {out, status} = E2E.cli(TestRepo.init!(), ["review"], env(lonely))

      assert status == 1
      assert out =~ "the akshually app isn't running"
    end

    test "a request with another protocol version gets the version error", %{dir: dir} do
      assert %{"err" => %{"code" => "version"}} = call(dir, %{v: 2, op: "review", cwd: "/"})
    end
  end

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
        {"AKSHUALLY_TEST_CONTROL", "1"}
      ]

      on_exit(fn -> stop_app(dir) end)
      {:ok, dir: dir, repo: TestRepo.init!(), env: env}
    end

    defp app_state(dir) do
      with {:ok, socket} <- try_connect(dir),
           :ok <- send_line(socket, %{v: 3, op: "test.state"}),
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

      human = %{v: 3, op: "test.human", cmd: %{approve: %{session: id}}}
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

    test "the launched app serves the Session's page", ctx do
      %{dir: dir, repo: repo, env: env} = ctx
      TestRepo.write!(repo, "README.md", "goodbye\n")
      cli = Task.async(fn -> E2E.cli(repo, ["review"], env) end)
      %{"sessions" => [%{"id" => id}]} = wait_for_state(dir, &(&1["sessions"] != []))
      [_, port] = Regex.run(~r{http://127\.0\.0\.1:(\d+)}, File.read!(Path.join(dir, "app.log")))

      {:ok, _} = Application.ensure_all_started(:inets)
      url = ~c"http://127.0.0.1:#{port}/sessions/#{id}"

      assert {:ok, {{_, 200, _}, _headers, body}} =
               :httpc.request(:get, {url, []}, [], body_format: :binary)

      assert body =~ "Approve"

      call(dir, %{v: 3, op: "test.human", cmd: %{approve: %{session: id}}})
      Task.await(cli, 30_000)
    end
  end
end
