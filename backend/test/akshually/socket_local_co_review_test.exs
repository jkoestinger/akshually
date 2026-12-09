defmodule Akshually.SocketLocalCoReviewTest do
  # `akshually draft` and `review` of local work, with no Pull Request and no Forge, over the
  # socket as the CLI sends them.
  use Akshually.DataCase

  import Akshually.SocketClient

  alias Akshually.Poll
  alias Akshually.Reviewing
  alias Akshually.TestRepo

  @version Akshually.Socket.version()

  setup do
    runtime_dir = TestRepo.dir!()
    start_supervised!({Akshually.Socket, runtime_dir: runtime_dir})
    repo = TestRepo.init!()
    TestRepo.write!(repo, "lib.rs", "fn a() {}\nfn b() {}\n")
    Application.put_env(:akshually, :test_control, true)
    on_exit(fn -> Application.delete_env(:akshually, :test_control) end)
    {:ok, dir: runtime_dir, repo: repo}
  end

  defp draft(dir, repo, anchor, body, extra \\ %{}) do
    call(
      dir,
      Map.merge(%{v: @version, op: "draft", cwd: repo, anchor: anchor, body: body}, extra)
    )
  end

  defp lines(first, last),
    do: %{kind: "lines", path: "lib.rs", side: "new", start: first, end: last}

  defp only_session, do: List.first(Reviewing.list_sessions!())

  defp close_from_window(dir, session),
    do: call(dir, %{v: @version, op: "test.human", cmd: %{abandon: %{session: session.id}}})

  test "draft adds a Draft on this branch's local work, with every kind of Anchor", %{
    dir: dir,
    repo: repo
  } do
    assert %{"ok" => %{"thread" => "T1"}} = draft(dir, repo, lines(2, 2), "Name it.")

    assert %{"ok" => %{"thread" => "T2"}} =
             draft(dir, repo, lines(2, 2), "Rename.", %{suggestion: "fn c() {}\n"})

    assert %{"ok" => %{"thread" => "T3"}} =
             draft(dir, repo, %{kind: "file", path: "lib.rs"}, "Hm.")

    assert %{"ok" => %{"thread" => "T4"}} = draft(dir, repo, %{kind: "review"}, "Small.")

    session = only_session()
    assert session.source == :local
    assert session.agent == :co_reviewer
    assert length(Reviewing.threads(session)) == 4
  end

  test "a Draft on local work opens its Session in the agent's Turn", %{dir: dir, repo: repo} do
    draft(dir, repo, %{kind: "review"}, "Small.")

    assert only_session().turn == :agent
  end

  test "draft with an Anchor that isn't in the Changeset fails and says why", %{
    dir: dir,
    repo: repo
  } do
    assert %{"err" => %{"code" => "failed", "message" => message}} =
             draft(dir, repo, lines(9, 9), "Hm.")

    assert message =~ "lib.rs has no new lines 9-9"
  end

  test "draft outside a git repository fails", %{dir: dir} do
    assert %{"err" => %{"code" => "failed"}} = draft(dir, TestRepo.dir!(), %{kind: "review"}, "x")
  end

  test "review after draft hands the Drafts to the human; questions come back as a Round", %{
    dir: dir,
    repo: repo
  } do
    draft(dir, repo, lines(2, 2), "Name it.")
    session = only_session()

    sock = connect(dir)
    :ok = send_line(sock, %{v: @version, op: "review", cwd: repo})
    Poll.until("the human's Turn", fn -> Reviewing.get_session!(session.id).turn == :human end)

    assert Reviewing.get_session!(session.id).agent == :co_reviewer
    [thread] = Reviewing.threads(session)
    {:ok, _} = Reviewing.reply_in_thread(thread, "Name it what?")
    {:ok, _} = Reviewing.hand_over_round(session)

    assert %{"ok" => %{"outcome" => "round", "threads" => [%{"id" => "T1"} = wire]}} = read(sock)
    assert [%{"author" => "human", "body" => "Name it what?"}] = wire["comments"]
  end

  test "closing the co-review ends it as Closed, which is not Abandoned", %{dir: dir, repo: repo} do
    draft(dir, repo, %{kind: "review"}, "Small.")
    session = only_session()
    sock = connect(dir)
    :ok = send_line(sock, %{v: @version, op: "review", cwd: repo})
    Poll.until("the human's Turn", fn -> Reviewing.get_session!(session.id).turn == :human end)

    assert %{"ok" => %{}} = close_from_window(dir, session)

    assert %{"ok" => %{"outcome" => "closed"}} = read(sock)
  end

  test "an Author's Session still ends as Abandoned", %{dir: dir, repo: repo} do
    sock = connect(dir)
    :ok = send_line(sock, %{v: @version, op: "review", cwd: repo})
    session = Poll.until("the Session", &only_session/0)
    assert Reviewing.get_session!(session.id).agent == :author

    close_from_window(dir, session)

    assert %{"ok" => %{"outcome" => "abandoned"}} = read(sock)
  end

  test "a Session never has more than one agent in more than one role", %{dir: dir, repo: repo} do
    sock = connect(dir)
    :ok = send_line(sock, %{v: @version, op: "review", cwd: repo})
    Poll.until("the Session", &only_session/0)

    assert %{"err" => %{"code" => "failed", "message" => message}} =
             draft(dir, repo, %{kind: "review"}, "Small.")

    assert message =~ "another agent"
    :gen_tcp.close(sock)
  end
end
