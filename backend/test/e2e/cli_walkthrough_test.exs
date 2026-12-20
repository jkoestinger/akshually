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
end
