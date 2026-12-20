defmodule Akshually.E2E.CliTest do
  # The real `akshually` binary against the backend, over the socket. What an agent sees:
  # blocking, stdout, exit codes, options, and Pull Request commands.
  use Akshually.DataCase

  import Akshually.SocketClient

  alias Akshually.E2E
  alias Akshually.Forge.Fake
  alias Akshually.Poll
  alias Akshually.Reviewing
  alias Akshually.TestRepo

  @moduletag :e2e
  @moduletag timeout: 300_000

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
      cli = Task.async(fn -> E2E.cli(repo, ["review"], E2E.no_launch_env(dir)) end)
      session = await_session()
      assert Task.yield(cli, 200) == nil

      {:ok, _} = Reviewing.approve(session)

      assert Task.await(cli, 10_000) == {"Approved.\n", 0}
    end

    test "closing the Session prints Abandoned and exits 0", %{dir: dir, repo: repo} do
      cli = Task.async(fn -> E2E.cli(repo, ["review"], E2E.no_launch_env(dir)) end)
      {:ok, _} = Reviewing.abandon(await_session())

      assert {out, 0} = Task.await(cli, 10_000)
      assert out =~ ~r/\AAbandoned: .*Stop working on this change\.\n\z/
    end

    test "draft prints the Thread ID, review hands the Drafts over, and closing prints Closed and exits 0",
         %{dir: dir, repo: repo} do
      TestRepo.write!(repo, "lib.rs", "fn a() {}\nfn b() {}\n")

      assert E2E.cli(repo, ["draft", "--lines", "lib.rs:2", "Name it."], E2E.no_launch_env(dir)) ==
               {"T1\n", 0}

      assert E2E.cli(repo, ["draft", "--review", "Small."], E2E.no_launch_env(dir)) == {"T2\n", 0}
      session = await_session()
      assert session.agent == :co_reviewer

      cli = Task.async(fn -> E2E.cli(repo, ["review"], E2E.no_launch_env(dir)) end)
      Poll.until("the human's Turn", fn -> Reviewing.get_session!(session.id).turn == :human end)
      {:ok, _} = Reviewing.abandon(session)

      assert {out, 0} = Task.await(cli, 10_000)
      assert out =~ ~r/\AClosed: /
    end

    test "start records the Session base, and the next review shows only what changed since",
         %{dir: dir, repo: repo} do
      TestRepo.write!(repo, "before.txt", "the human's work\n")

      assert {out, 0} = E2E.cli(repo, ["start"], E2E.no_launch_env(dir))
      assert out =~ "Session base recorded"

      TestRepo.write!(repo, "after.txt", "the agent's work\n")
      cli = Task.async(fn -> E2E.cli(repo, ["review"], E2E.no_launch_env(dir)) end)
      session = await_session()
      {:ok, changeset} = Reviewing.changeset(session)
      {:ok, _} = Reviewing.approve(session)

      assert Enum.map(changeset.files, & &1.path) == ["after.txt"]
      assert {"Approved.\n", 0} = Task.await(cli, 10_000)
    end

    test "start outside a repository exits 1 and says why", %{dir: dir} do
      {out, status} = E2E.cli(TestRepo.dir!(), ["start"], E2E.no_launch_env(dir))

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
        cli = Task.async(fn -> E2E.cli(repo, ["review" | args], E2E.no_launch_env(dir)) end)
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
      assert {out, 1} =
               E2E.cli(repo, ["review", "--base", "no-such-ref"], E2E.no_launch_env(dir))

      assert out =~ "no-such-ref"
      assert {_, 1} = E2E.cli(repo, ["review", "HEAD"], E2E.no_launch_env(dir))

      for args <- [
            ["--base", "main", "HEAD~1..HEAD"],
            ["--untracked", "--no-untracked"],
            ["--untracked", "HEAD~1..HEAD"],
            ["--no-untracked", "HEAD~1..HEAD"]
          ] do
        assert {_, 2} = E2E.cli(repo, ["review" | args], E2E.no_launch_env(dir))
      end

      assert Reviewing.list_sessions!() == []
    end

    test "an invalid config file is an error that names the file", %{dir: dir, repo: repo} do
      config = Path.join(dir, "config.toml")
      File.write!(config, "untracked = [")
      previous = Application.get_env(:akshually, :config_file)
      Application.put_env(:akshually, :config_file, config)
      on_exit(fn -> Application.put_env(:akshually, :config_file, previous) end)

      {out, status} = E2E.cli(repo, ["review"], E2E.no_launch_env(dir))

      assert status == 1
      assert out =~ config
      assert out =~ "is not a valid akshually config"
      assert Reviewing.list_sessions!() == []
    end

    test "review --format json prints the outcome as JSON", %{dir: dir, repo: repo} do
      cli =
        Task.async(fn ->
          E2E.cli(repo, ["review", "--format", "json"], E2E.no_launch_env(dir))
        end)

      {:ok, _} = Reviewing.approve(await_session())

      assert Task.await(cli, 10_000) == {~s({"outcome":"approved"}\n), 0}
    end

    test "review acknowledges what it printed, so the next call is a new Review", %{
      dir: dir,
      repo: repo
    } do
      first = Task.async(fn -> E2E.cli(repo, ["review"], E2E.no_launch_env(dir)) end)
      session = await_session()
      {:ok, _} = Reviewing.approve(session)
      Task.await(first, 10_000)

      second = Task.async(fn -> E2E.cli(repo, ["review"], E2E.no_launch_env(dir)) end)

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

      assert E2E.cli(repo, ["review"], E2E.no_launch_env(dir)) == {"Approved.\n", 0}
    end

    test "review outside a repository exits 1 and says why", %{dir: dir} do
      outside = TestRepo.dir!()

      {out, status} = E2E.cli(outside, ["review"], E2E.no_launch_env(dir))

      assert status == 1
      assert out =~ "not a git repository"
    end

    test "review --pr of a URL that is no Pull Request exits 1 and says what to check", %{
      dir: dir,
      repo: repo
    } do
      {out, status} =
        E2E.cli(repo, ["review", "--pr", "https://example.org/a/b"], E2E.no_launch_env(dir))

      assert status == 1
      assert out =~ "isn't a Pull Request on a Forge akshually knows"
    end

    test "review --pr of a Pull Request the Forge can't find exits 1 and says so", %{
      dir: dir,
      repo: repo
    } do
      Fake.reset()
      url = "https://github.com/acme/web/pull/7"

      {out, status} = E2E.cli(repo, ["review", "--pr", url], E2E.no_launch_env(dir))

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

      cli = Task.async(fn -> E2E.cli(repo, ["review", "--pr", url], E2E.no_launch_env(dir)) end)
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

      cli = Task.async(fn -> E2E.cli(repo, ["review", "--pr", url], E2E.no_launch_env(dir)) end)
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
               E2E.no_launch_env(dir)
             ) ==
               {"T1\n", 0}

      assert E2E.cli(
               repo,
               ["draft", "--pr", url, "--lines", "login.rs:2-3", "-"],
               E2E.no_launch_env(dir),
               "Name it.\n\n```suggestion\n    okta();\n}\n```\n"
             ) == {"T2\n", 0}

      assert E2E.cli(repo, ["draft", "--pr", url, "--review", "Small."], E2E.no_launch_env(dir)) ==
               {"T3\n", 0}

      assert {out, 1} =
               E2E.cli(
                 repo,
                 ["draft", "--pr", url, "--lines", "login.rs:9", "Hm."],
                 E2E.no_launch_env(dir)
               )

      assert out =~ "login.rs has no new lines 9-9"

      [session] = Reviewing.list_sessions!()
      [_, second, _] = Reviewing.threads(session)
      assert [%{suggestion: "    okta();\n}\n", author: :agent}] = second.comments
    end

    test "a call fails with a clear error when no app runs and launching is off" do
      lonely = TestRepo.dir!()

      {out, status} = E2E.cli(TestRepo.init!(), ["review"], E2E.no_launch_env(lonely))

      assert status == 1
      assert out =~ "the akshually app isn't running"
    end

    test "a request with another protocol version gets the version error", %{dir: dir} do
      assert %{"err" => %{"code" => "version"}} =
               call(dir, %{v: Akshually.Socket.version() + 1, op: "review", cwd: "/"})
    end
  end
end
