defmodule Akshually.E2E.CliTest do
  # The real `akshually` binary against the backend, over the socket. What an agent sees:
  # blocking, stdout, exit codes and attaching to the running app.
  use Akshually.DataCase

  import Akshually.SocketClient

  alias Akshually.E2E
  alias Akshually.Forge.Fake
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
      session = await_session()
      assert Task.yield(cli, 200) == nil

      {:ok, _} = Reviewing.approve(session)

      assert Task.await(cli, 10_000) == {"Approved.\n", 0}
    end

    test "closing the Session prints Abandoned and exits 0", %{dir: dir, repo: repo} do
      cli = Task.async(fn -> E2E.cli(repo, ["review"], env(dir)) end)
      {:ok, _} = Reviewing.abandon(await_session())

      assert {out, 0} = Task.await(cli, 10_000)
      assert out =~ ~r/\AAbandoned: .*Stop working on this change\.\n\z/
    end

    test "draft prints the Thread ID, review hands the Drafts over, and closing prints Closed and exits 0",
         %{dir: dir, repo: repo} do
      TestRepo.write!(repo, "lib.rs", "fn a() {}\nfn b() {}\n")

      assert E2E.cli(repo, ["draft", "--lines", "lib.rs:2", "Name it."], env(dir)) == {"T1\n", 0}
      assert E2E.cli(repo, ["draft", "--review", "Small."], env(dir)) == {"T2\n", 0}
      session = await_session()
      assert session.agent == :co_reviewer

      cli = Task.async(fn -> E2E.cli(repo, ["review"], env(dir)) end)
      Poll.until("the human's Turn", fn -> Reviewing.get_session!(session.id).turn == :human end)
      {:ok, _} = Reviewing.abandon(session)

      assert {out, 0} = Task.await(cli, 10_000)
      assert out =~ ~r/\AClosed: /
    end

    test "start records the Session base, and the next review shows only what changed since",
         %{dir: dir, repo: repo} do
      TestRepo.write!(repo, "before.txt", "the human's work\n")

      assert {out, 0} = E2E.cli(repo, ["start"], env(dir))
      assert out =~ "Session base recorded"

      TestRepo.write!(repo, "after.txt", "the agent's work\n")
      cli = Task.async(fn -> E2E.cli(repo, ["review"], env(dir)) end)
      session = await_session()
      {:ok, changeset} = Reviewing.changeset(session)
      {:ok, _} = Reviewing.approve(session)

      assert Enum.map(changeset.files, & &1.path) == ["after.txt"]
      assert {"Approved.\n", 0} = Task.await(cli, 10_000)
    end

    test "start outside a repository exits 1 and says why", %{dir: dir} do
      {out, status} = E2E.cli(TestRepo.dir!(), ["start"], env(dir))

      assert status == 1
      assert out =~ "not a git repository"
    end

    test "review options reach the Changeset: --base, a range, and --no-untracked", %{
      dir: dir,
      repo: repo
    } do
      TestRepo.git!(repo, ["checkout", "-q", "-b", "topic"])
      TestRepo.write!(repo, "topic.txt", "topic\n")
      TestRepo.commit!(repo, "topic work")
      TestRepo.git!(repo, ["checkout", "-q", "-b", "feature"])
      TestRepo.write!(repo, "feature.txt", "feature\n")
      TestRepo.commit!(repo, "feature work")
      TestRepo.write!(repo, "untracked.txt", "u\n")

      reviewed = fn args ->
        cli = Task.async(fn -> E2E.cli(repo, ["review" | args], env(dir)) end)
        session = await_session()
        {:ok, changeset} = Reviewing.changeset(session)
        {:ok, _ended} = Reviewing.approve(session)
        Task.await(cli, 10_000)
        # The CLI acknowledges what it printed; the next call opens a new Session after that.
        Poll.until("the outcome to be acknowledged", fn -> Reviewing.list_sessions!() == [] end)
        changeset.files |> Enum.map(& &1.path) |> Enum.sort()
      end

      assert reviewed.([]) == ["feature.txt", "topic.txt", "untracked.txt"]
      assert reviewed.(["--base", "topic"]) == ["feature.txt", "untracked.txt"]
      assert reviewed.(["--no-untracked"]) == ["feature.txt", "topic.txt"]
      assert reviewed.(["HEAD~1..HEAD"]) == ["feature.txt"]
      assert reviewed.(["topic...feature"]) == ["feature.txt"]
    end

    test "review options that can't be used exit 1, or 2 when the CLI refuses them", %{
      dir: dir,
      repo: repo
    } do
      assert {out, 1} = E2E.cli(repo, ["review", "--base", "no-such-ref"], env(dir))
      assert out =~ "no-such-ref"
      assert {_, 1} = E2E.cli(repo, ["review", "HEAD"], env(dir))

      for args <- [
            ["--base", "main", "HEAD~1..HEAD"],
            ["--untracked", "--no-untracked"],
            ["--untracked", "HEAD~1..HEAD"],
            ["--no-untracked", "HEAD~1..HEAD"]
          ] do
        assert {_, 2} = E2E.cli(repo, ["review" | args], env(dir))
      end

      assert Reviewing.list_sessions!() == []
    end

    test "an invalid config file is an error that names the file", %{dir: dir, repo: repo} do
      config = Path.join(dir, "config.toml")
      File.write!(config, "untracked = [")
      previous = Application.get_env(:akshually, :config_file)
      Application.put_env(:akshually, :config_file, config)
      on_exit(fn -> Application.put_env(:akshually, :config_file, previous) end)

      {out, status} = E2E.cli(repo, ["review"], env(dir))

      assert status == 1
      assert out =~ config
      assert out =~ "is not a valid akshually config"
      assert Reviewing.list_sessions!() == []
    end

    test "review --format json prints the outcome as JSON", %{dir: dir, repo: repo} do
      cli = Task.async(fn -> E2E.cli(repo, ["review", "--format", "json"], env(dir)) end)
      {:ok, _} = Reviewing.approve(await_session())

      assert Task.await(cli, 10_000) == {~s({"outcome":"approved"}\n), 0}
    end

    test "review acknowledges what it printed, so the next call is a new Review", %{
      dir: dir,
      repo: repo
    } do
      first = Task.async(fn -> E2E.cli(repo, ["review"], env(dir)) end)
      session = await_session()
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
      :ok = send_line(socket, %{v: Akshually.Socket.version(), op: "review", cwd: repo})
      {:ok, _} = Reviewing.approve(await_session())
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
      session = await_session()

      for {anchor, body} <- threads,
          do: {:ok, _} = Reviewing.start_thread(session, anchor, body)

      assert session.repo == repo
      {:ok, _round} = Reviewing.hand_over_round(session)
    end

    # Runs a `review` that gets Round 1 with T1 and prints it, so the Thread is the agent's.
    defp handed_over_thread(dir, repo) do
      cli = Task.async(fn -> E2E.cli(repo, ["review"], env(dir)) end)

      hand_over(repo, [
        {%{kind: :lines, side: :new, path: "lib.rs", start: 2, end: 3}, "Why two?"}
      ])

      assert {_round, 0} = Task.await(cli, 10_000)

      Poll.until("the Round to be acknowledged", fn ->
        Reviewing.pending_round(await_session()) == nil
      end)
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
      :ok = send_line(socket, %{v: Akshually.Socket.version(), op: "review", cwd: repo})
      hand_over(repo, [{%{kind: :review}, "Add a changelog entry."}])
      assert %{"ok" => %{"outcome" => "round"}} = read(socket)
      :gen_tcp.close(socket)

      {out, 0} = E2E.cli(repo, ["review"], env(dir))

      assert out =~ "# Round 1\n"
      assert out =~ "## T1 · whole Review\n\nAdd a changelog entry.\n"
    end

    test "reply and resolve answer at once and change the Thread", %{dir: dir, repo: repo} do
      repo_with_work(repo)
      handed_over_thread(dir, repo)
      session = await_session()

      assert E2E.cli(repo, ["reply", "T1", "Done."], env(dir)) == {"", 0}

      assert E2E.cli(repo, ["reply", "T1", "-"], env(dir), "Second line\nwith `code`\n") ==
               {"", 0}

      assert E2E.cli(repo, ["resolve", "T1"], env(dir)) == {"", 0}

      assert [thread] = Reviewing.threads(session)
      assert thread.resolved_by == :agent

      assert Enum.map(thread.comments, &{&1.author, &1.body}) == [
               human: "Why two?",
               agent: "Done.",
               agent: "Second line\nwith `code`\n"
             ]
    end

    test "a Thread the human reopened comes back in the next Round, marked Reopened", %{
      dir: dir,
      repo: repo
    } do
      repo_with_work(repo)
      handed_over_thread(dir, repo)
      session = await_session()
      {:ok, _} = Reviewing.give_turn_to_human(session)
      {:ok, _} = Reviewing.resolve_thread(hd(Reviewing.threads(session)))
      {:ok, _} = Reviewing.reopen_thread(hd(Reviewing.threads(session)))
      {:ok, _round} = Reviewing.hand_over_round(session)

      {out, 0} = E2E.cli(repo, ["review"], env(dir))

      assert out =~ "# Round 2\n"
      assert out =~ "## T1 · lib.rs, new lines 2-3 · Reopened\n"
      assert out =~ "The human reopened this Thread"
    end

    test "reply or resolve for an unknown Thread exits 1 and says what to run", %{
      dir: dir,
      repo: repo
    } do
      repo_with_work(repo)
      handed_over_thread(dir, repo)

      for args <- [["reply", "T9", "Hi"], ["resolve", "T9"]] do
        assert {out, 1} = E2E.cli(repo, args, env(dir))
        assert out =~ "no Thread T9"
        assert out =~ "run `akshually review`"
      end
    end

    test "reply or resolve with no Session exits 1 and says what to run", %{dir: dir} do
      other = TestRepo.init!()

      for args <- [["reply", "T1", "Hi"], ["resolve", "T1"]] do
        assert {out, 1} = E2E.cli(other, args, env(dir))
        assert out =~ "no Session for"
        assert out =~ "run `akshually review` first"
      end
    end

    test "review outside a repository exits 1 and says why", %{dir: dir} do
      outside = TestRepo.dir!()

      {out, status} = E2E.cli(outside, ["review"], env(dir))

      assert status == 1
      assert out =~ "not a git repository"
    end

    test "review --pr of a URL that is no Pull Request exits 1 and says what to check", %{
      dir: dir,
      repo: repo
    } do
      {out, status} = E2E.cli(repo, ["review", "--pr", "https://example.org/a/b"], env(dir))

      assert status == 1
      assert out =~ "isn't a Pull Request on a Forge akshually knows"
    end

    test "review --pr of a Pull Request the Forge can't find exits 1 and says so", %{
      dir: dir,
      repo: repo
    } do
      Fake.reset()
      url = "https://github.com/acme/web/pull/7"

      {out, status} = E2E.cli(repo, ["review", "--pr", url], env(dir))

      assert status == 1
      assert out =~ "acme/web#7 doesn't exist, or the token can't see it"
    end

    test "review --pr opens the Pull Request's Session and prints how it ended", %{
      dir: dir,
      repo: repo
    } do
      Fake.reset()
      Fake.put(repo: "acme/web", number: 7, title: "Add retries")
      url = "https://github.com/acme/web/pull/7"

      cli = Task.async(fn -> E2E.cli(repo, ["review", "--pr", url], env(dir)) end)
      session = await_session()
      assert Reviewing.name(session) == "acme/web #7"

      {:ok, _} = Reviewing.abandon(session)

      assert {out, 0} = Task.await(cli, 10_000)
      assert out =~ "Abandoned"
    end

    test "review --pr prints the Verdict and the review's page when the human Publishes, and exits 0",
         %{dir: dir, repo: repo} do
      Fake.reset()
      Fake.put(repo: "acme/web", number: 7, title: "Add retries", author: "maria")
      url = "https://github.com/acme/web/pull/7"

      cli = Task.async(fn -> E2E.cli(repo, ["review", "--pr", url], env(dir)) end)
      session = await_session()
      {:ok, _thread} = Reviewing.start_thread(session, %{kind: :review}, "Close.")

      {:ok, _} = Reviewing.publish(session, :request_changes, "")

      assert Task.await(cli, 10_000) ==
               {"Published with the Verdict request changes: " <>
                  "https://github.com/acme/web/pull/7#pullrequestreview-1\n", 0}
    end

    test "draft --pr prints the Thread ID, takes a suggestion fence from stdin, and refuses a stray Anchor",
         %{dir: dir, repo: repo} do
      Fake.reset()

      Fake.put(
        repo: "acme/web",
        number: 7,
        title: "Add SSO",
        head_branch: "sso",
        changeset: %Akshually.Changeset{
          files: [%Akshually.Changeset.FileDiff{path: "login.rs", status: :modified}],
          read: fn _side, _path -> "fn login() {\n    sso();\n}\n" end
        }
      )

      url = "https://github.com/acme/web/pull/7"

      assert E2E.cli(
               repo,
               ["draft", "--pr", url, "--lines", "login.rs:2", "Which provider?"],
               env(dir)
             ) ==
               {"T1\n", 0}

      assert E2E.cli(
               repo,
               ["draft", "--pr", url, "--lines", "login.rs:2-3", "-"],
               env(dir),
               "Name it.\n\n```suggestion\n    okta();\n}\n```\n"
             ) == {"T2\n", 0}

      assert E2E.cli(repo, ["draft", "--pr", url, "--review", "Small."], env(dir)) == {"T3\n", 0}

      assert {out, 1} =
               E2E.cli(repo, ["draft", "--pr", url, "--lines", "login.rs:9", "Hm."], env(dir))

      assert out =~ "login.rs has no new lines 9-9"

      [session] = Reviewing.list_sessions!()
      [_, second, _] = Reviewing.threads(session)
      assert [%{suggestion: "    okta();\n}\n", author: :agent}] = second.comments
    end

    test "a call fails with a clear error when no app runs and launching is off" do
      lonely = TestRepo.dir!()

      {out, status} = E2E.cli(TestRepo.init!(), ["review"], env(lonely))

      assert status == 1
      assert out =~ "the akshually app isn't running"
    end

    test "a request with another protocol version gets the version error", %{dir: dir} do
      assert %{"err" => %{"code" => "version"}} =
               call(dir, %{v: Akshually.Socket.version() + 1, op: "review", cwd: "/"})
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
