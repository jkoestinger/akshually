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
end
