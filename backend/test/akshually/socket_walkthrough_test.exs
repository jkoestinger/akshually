defmodule Akshually.SocketWalkthroughTest do
  use Akshually.DataCase

  import Akshually.SocketClient

  alias Akshually.Poll
  alias Akshually.Reviewing
  alias Akshually.Socket
  alias Akshually.TestRepo

  @version Akshually.Socket.version()
  @silence 200

  setup do
    runtime_dir = TestRepo.dir!()
    start_supervised!({Socket, runtime_dir: runtime_dir})
    repo = TestRepo.init!()
    TestRepo.write!(repo, "lib/auth.ex", "defmodule Auth do\n  def ok, do: :ok\nend\n")
    {:ok, repo: repo, runtime_dir: runtime_dir}
  end

  defp sample_doc do
    %{
      "title" => "Auth flow",
      "steps" => [
        %{
          "id" => "intro",
          "title" => "Entry point",
          "body" => "Starts here.",
          "pointers" => [
            %{"kind" => "file", "path" => "lib/auth.ex", "start_line" => 1, "end_line" => 3}
          ]
        }
      ]
    }
  end

  defp open_walkthrough(dir, repo, doc \\ sample_doc()) do
    sock = connect(dir)
    :ok = send_line(sock, %{v: @version, op: "walkthrough", cwd: repo, walkthrough: doc})
    sock
  end

  defp await_walkthrough_session do
    Poll.until("a standalone Walkthrough Session", fn ->
      Reviewing.list_sessions!()
      |> Enum.find(&(&1.source == :walkthrough))
    end)
  end

  test "opens a standalone Walkthrough Session, blocks until Closed, and acknowledges", %{
    runtime_dir: dir,
    repo: repo
  } do
    sock = open_walkthrough(dir, repo)
    session = await_walkthrough_session()
    assert {:error, :timeout} = :gen_tcp.recv(sock, 0, @silence)

    {:ok, _closed} = Reviewing.abandon(session)

    session_id = session.id

    assert %{"v" => @version, "ok" => %{"outcome" => "closed", "session" => ^session_id}} =
             read(sock)

    :ok = send_line(sock, %{v: @version, op: "ack"})
    assert %{"ok" => %{}} = read(sock)
    assert Reviewing.list_sessions!() == []
  end

  test "rejects a second concurrent waiter on the same standalone Walkthrough Session as busy", %{
    runtime_dir: dir,
    repo: repo
  } do
    _first = open_walkthrough(dir, repo)
    session = await_walkthrough_session()

    second = connect(dir)
    :ok = send_line(second, %{v: @version, op: "walkthrough", cwd: repo, session: session.id})

    assert %{"err" => %{"code" => "busy"}} = read(second)
  end

  test "returns an error when the Walkthrough document is invalid", %{
    runtime_dir: dir,
    repo: repo
  } do
    sock = open_walkthrough(dir, repo, %{"title" => "", "steps" => []})

    assert %{"err" => %{"code" => "failed"}} = read(sock)
    assert Reviewing.list_sessions!() == []
  end

  test "reconnecting to an unacknowledged closed Walkthrough delivers Closed", %{
    runtime_dir: dir,
    repo: repo
  } do
    sock = open_walkthrough(dir, repo)
    session = await_walkthrough_session()
    {:ok, _} = Reviewing.abandon(session)
    assert %{"ok" => %{"outcome" => "closed"}} = read(sock)
    :gen_tcp.close(sock)

    again = connect(dir)
    :ok = send_line(again, %{v: @version, op: "walkthrough", cwd: repo, session: session.id})

    session_id = session.id
    assert %{"ok" => %{"outcome" => "closed", "session" => ^session_id}} = read(again)
  end
end
