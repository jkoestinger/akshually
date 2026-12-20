defmodule Akshually.E2E.CliWalkthroughTest do
  # The real `akshually` binary against the backend for standalone Walkthroughs:
  # opening from a JSON file, blocking until Closed, JSON output, and upfront validation.
  use Akshually.DataCase

  alias Akshually.E2E
  alias Akshually.Poll
  alias Akshually.Reviewing
  alias Akshually.TestRepo

  @moduletag :e2e
  @moduletag timeout: 300_000

  setup do
    dir = TestRepo.dir!()
    start_supervised!({Akshually.Socket, runtime_dir: dir})
    repo = TestRepo.init!()
    TestRepo.write!(repo, "lib/auth.ex", "defmodule Auth do\n  def ok, do: :ok\nend\n")
    {:ok, dir: dir, repo: repo}
  end

  defp write_doc(repo, name, doc) do
    path = Path.join(repo, name)
    File.write!(path, Jason.encode!(doc))
    path
  end

  defp sample_doc do
    %{
      "title" => "Auth flow",
      "steps" => [
        %{
          "id" => "entry",
          "title" => "Entry point",
          "body" => "Starts here.",
          "pointers" => [
            %{"kind" => "file", "path" => "lib/auth.ex", "start_line" => 1, "end_line" => 3}
          ]
        }
      ]
    }
  end

  defp await_walkthrough_session do
    Poll.until("a standalone Walkthrough Session", fn ->
      Reviewing.list_sessions!()
      |> Enum.find(&(&1.source == :walkthrough))
    end)
  end

  test "walkthrough blocks until the human closes it, then prints Closed. and exits 0", %{
    dir: dir,
    repo: repo
  } do
    path = write_doc(repo, "wt.json", sample_doc())

    cli = Task.async(fn -> E2E.cli(repo, ["walkthrough", path], E2E.no_launch_env(dir)) end)
    session = await_walkthrough_session()
    assert Task.yield(cli, 200) == nil

    {:ok, _} = Reviewing.abandon(session)

    assert Task.await(cli, 10_000) == {"Closed.\n", 0}
  end

  test "walkthrough --format json prints Closed with the Session ID and exits 0", %{
    dir: dir,
    repo: repo
  } do
    path = write_doc(repo, "wt.json", sample_doc())

    cli =
      Task.async(fn ->
        E2E.cli(repo, ["walkthrough", path, "--format", "json"], E2E.no_launch_env(dir))
      end)

    session = await_walkthrough_session()
    {:ok, _} = Reviewing.abandon(session)

    assert {out, 0} = Task.await(cli, 10_000)
    assert Jason.decode!(out) == %{"outcome" => "closed", "session" => session.id}
  end

  test "walkthrough rejects invalid JSON upfront with exit 2", %{dir: dir, repo: repo} do
    path = write_doc(repo, "bad.json", %{"title" => "", "steps" => []})

    assert {out, 2} = E2E.cli(repo, ["walkthrough", path], E2E.no_launch_env(dir))
    assert out =~ "Walkthrough `title`"
    assert Reviewing.list_sessions!() == []
  end

  test "walkthrough --review attaches W1, updates W1, and hands off cleanly via review", %{
    dir: dir,
    repo: repo
  } do
    TestRepo.commit!(repo, "Initial")
    TestRepo.git!(repo, ["checkout", "-q", "-b", "feature"])
    TestRepo.write!(repo, "lib/auth.ex", "defmodule Auth do\n  def ok, do: :changed\nend\n")

    doc1 = %{
      "title" => "Changeset overview",
      "steps" => [
        %{
          "id" => "s1",
          "title" => "Updated ok/0",
          "body" => "Returns :changed.",
          "pointers" => [
            %{
              "kind" => "diff",
              "path" => "lib/auth.ex",
              "side" => "new",
              "start_line" => 2,
              "end_line" => 2
            }
          ]
        }
      ]
    }

    path1 = write_doc(repo, "wt1.json", doc1)
    assert {"W1\n", 0} = E2E.cli(repo, ["walkthrough", "--review", path1], E2E.no_launch_env(dir))

    [session] = Reviewing.list_sessions!()
    assert session.source == :local
    assert session.agent == nil
    assert session.turn == :agent

    doc2 = Map.put(doc1, "title", "Changeset overview (v2)")
    path2 = write_doc(repo, "wt2.json", doc2)

    assert {"W1\n", 0} =
             E2E.cli(
               repo,
               ["walkthrough", "--review", "--id", "W1", path2],
               E2E.no_launch_env(dir)
             )

    assert [%{title: "Changeset overview (v2)"}] = Reviewing.walkthroughs(session)

    # Subsequent `review` locks :author, flips Turn to :human, and blocks until Approved.
    cli = Task.async(fn -> E2E.cli(repo, ["review"], E2E.no_launch_env(dir)) end)

    reviewed =
      Poll.until("human Turn on local Review Session", fn ->
        s = Reviewing.get_session!(session.id)
        if s.turn == :human and s.agent == :author, do: s
      end)

    {:ok, _} = Reviewing.approve(reviewed)
    assert Task.await(cli, 10_000) == {"Approved.\n", 0}
  end

  test "full interactive Walkthrough Round loop with reply --session, resolve --session, and atomic Step revision",
       %{dir: dir, repo: repo} do
    env = E2E.no_launch_env(dir)
    path_v1 = write_doc(repo, "wt_v1.json", sample_doc())

    round1_cli = Task.async(fn -> E2E.cli(repo, ["walkthrough", path_v1], env) end)
    session = await_walkthrough_session()

    {:ok, _t1} =
      Reviewing.start_thread(session, %{kind: :walkthrough, walkthrough: "W1"}, "Add summary")

    {:ok, _t2} =
      Reviewing.start_thread(
        session,
        %{
          kind: :step_lines,
          walkthrough: "W1",
          step: "entry",
          path: "lib/auth.ex",
          start: 1,
          end: 2
        },
        "Explain Auth"
      )

    {:ok, _round} = Reviewing.hand_over_round(session)

    assert {out, 0} = Task.await(round1_cli, 10_000)
    assert out =~ "# Round 1"
    assert out =~ "Session: #{session.id}"
    assert out =~ "## T1 · Walkthrough W1"
    assert out =~ "## T2 · Walkthrough W1, Step entry, lib/auth.ex lines 1-2"

    assert {"", 0} =
             E2E.cli(repo, ["reply", "--session", session.id, "T1", "Added summary."], env)

    assert {"", 0} = E2E.cli(repo, ["resolve", "--session", session.id, "T2"], env)

    revised = %{
      "title" => "Auth flow v2",
      "steps" => [
        %{
          "id" => "entry",
          "title" => "Entry point (v2)",
          "body" => "Clarified.",
          "pointers" => [
            %{"kind" => "file", "path" => "lib/auth.ex", "start_line" => 1, "end_line" => 3}
          ]
        }
      ]
    }

    path_v2 = write_doc(repo, "wt_v2.json", revised)

    round2_cli =
      Task.async(fn -> E2E.cli(repo, ["walkthrough", "--session", session.id, path_v2], env) end)

    Poll.until("human's Turn after walkthrough revision", fn ->
      Reviewing.turn(Reviewing.get_session!(session.id)) == :human
    end)

    assert Reviewing.walkthrough(Reviewing.get_session!(session.id)).title == "Auth flow v2"
    {:ok, _} = Reviewing.abandon(Reviewing.get_session!(session.id))
    assert Task.await(round2_cli, 10_000) == {"Closed.\n", 0}
  end

  test "Ask for walkthrough flows through review Round, links via --review --thread T1, and handles Review Walkthrough Threads",
       %{dir: dir, repo: repo} do
    env = E2E.no_launch_env(dir)
    TestRepo.commit!(repo, "Initial")
    TestRepo.git!(repo, ["checkout", "-q", "-b", "feature"])
    TestRepo.write!(repo, "lib/auth.ex", "defmodule Auth do\n  def ok, do: :changed\nend\n")

    # Round 1: human asks for a walkthrough on lib/auth.ex and hands over.
    review1 = Task.async(fn -> E2E.cli(repo, ["review"], env) end)

    session =
      Poll.until("human Turn on local Review Session", fn ->
        case Reviewing.list_sessions!() do
          [%{turn: :human} = s] -> s
          _ -> nil
        end
      end)

    {:ok, t1} =
      Reviewing.request_walkthrough(
        session,
        %{kind: :file, path: "lib/auth.ex"},
        "Explain ok/0 change"
      )

    {:ok, _round1} = Reviewing.hand_over_round(session)

    assert {out, 0} = Task.await(review1, 10_000)
    assert out =~ "## T1 · lib/auth.ex, whole file · Walkthrough requested"
    assert out =~ "Explain ok/0 change"

    # Agent attaches a targeted Walkthrough linked to T1 and replies to T1.
    wt_path = write_doc(repo, "targeted.json", sample_doc())

    assert {"W1\n", 0} =
             E2E.cli(repo, ["walkthrough", "--review", "--thread", "T1", wt_path], env)

    assert [%{requested_by_thread_id: thread_id}] = Reviewing.walkthroughs(session)
    assert thread_id == t1.id

    assert {"", 0} = E2E.cli(repo, ["reply", "T1", "Attached W1 for you."], env)
    assert {"", 0} = E2E.cli(repo, ["resolve", "T1"], env)

    # Round 2: agent waits via review --format json, human asks a Walkthrough Thread, agent resolves it.
    review2 = Task.async(fn -> E2E.cli(repo, ["review", "--format", "json"], env) end)

    Poll.until("human Turn for Round 2", fn ->
      Reviewing.turn(Reviewing.get_session!(session.id)) == :human
    end)

    {:ok, _t2} =
      Reviewing.start_thread(
        session,
        %{kind: :step, walkthrough: "W1", step: "entry"},
        "Clarify entry"
      )

    {:ok, _round2} = Reviewing.hand_over_round(session)

    assert {json_out, 0} = Task.await(review2, 10_000)
    decoded = Jason.decode!(json_out)
    assert decoded["outcome"] == "round"
    assert decoded["number"] == 2

    assert [
             %{
               "id" => "T2",
               "anchor" => %{"kind" => "step", "walkthrough" => "W1", "step" => "entry"}
             }
           ] = decoded["threads"]

    assert {"", 0} = E2E.cli(repo, ["resolve", "T2"], env)
  end
end
