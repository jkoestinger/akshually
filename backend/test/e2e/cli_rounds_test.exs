defmodule Akshually.E2E.CliRoundsTest do
  # Handed over Rounds, `reply`, and `resolve` through the real `akshually` binary against the
  # backend served in this VM.
  use Akshually.DataCase

  import Akshually.SocketClient

  alias Akshually.E2E
  alias Akshually.Poll
  alias Akshually.Reviewing
  alias Akshually.TestRepo

  @moduletag :e2e
  @moduletag timeout: 300_000

  describe "Rounds, reply, and resolve against the backend served in this VM" do
    setup do
      dir = TestRepo.dir!()
      start_supervised!({Akshually.Socket, runtime_dir: dir})
      {:ok, dir: dir, repo: TestRepo.init!()}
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
      cli = Task.async(fn -> E2E.cli(repo, ["review"], E2E.no_launch_env(dir)) end)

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
      cli = Task.async(fn -> E2E.cli(repo, ["review"], E2E.no_launch_env(dir)) end)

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

      cli =
        Task.async(fn ->
          E2E.cli(repo, ["review", "--format", "json"], E2E.no_launch_env(dir))
        end)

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

      {out, 0} = E2E.cli(repo, ["review"], E2E.no_launch_env(dir))

      assert out =~ "# Round 1\n"
      assert out =~ "## T1 · whole Review\n\nAdd a changelog entry.\n"
    end

    test "reply and resolve answer at once and change the Thread", %{dir: dir, repo: repo} do
      repo_with_work(repo)
      handed_over_thread(dir, repo)
      session = await_session()

      assert E2E.cli(repo, ["reply", "T1", "Done."], E2E.no_launch_env(dir)) == {"", 0}

      assert E2E.cli(
               repo,
               ["reply", "T1", "-"],
               E2E.no_launch_env(dir),
               "Second line\nwith `code`\n"
             ) ==
               {"", 0}

      assert E2E.cli(repo, ["resolve", "T1"], E2E.no_launch_env(dir)) == {"", 0}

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

      {out, 0} = E2E.cli(repo, ["review"], E2E.no_launch_env(dir))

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
        assert {out, 1} = E2E.cli(repo, args, E2E.no_launch_env(dir))
        assert out =~ "no Thread T9"
        assert out =~ "run `akshually review`"
      end
    end

    test "reply or resolve with no Session exits 1 and says what to run", %{dir: dir} do
      other = TestRepo.init!()

      for args <- [["reply", "T1", "Hi"], ["resolve", "T1"]] do
        assert {out, 1} = E2E.cli(other, args, E2E.no_launch_env(dir))
        assert out =~ "no Session for"
        assert out =~ "run `akshually review` first"
      end
    end
  end
end
