defmodule Akshually.SocketTest do
  # Serves a real unix socket on a temp path and talks to it as the CLI does.
  use Akshually.DataCase

  import Akshually.SocketClient

  alias Akshually.Poll
  alias Akshually.Reviewing
  alias Akshually.Socket
  alias Akshually.TestRepo

  @version 3
  # Short, for a reply that must not come.
  @silence 200

  setup do
    runtime_dir = TestRepo.dir!()
    start_supervised!({Socket, runtime_dir: runtime_dir})
    {:ok, repo: TestRepo.init!(), runtime_dir: runtime_dir}
  end

  defp review(runtime_dir, repo) do
    sock = connect(runtime_dir)
    :ok = send_line(sock, %{v: @version, op: "review", cwd: repo})
    sock
  end

  defp wait_for_session(repo) do
    session =
      Poll.until("the review call to open a Session", fn ->
        List.first(Reviewing.list_sessions!())
      end)

    assert session.repo == repo
    session
  end

  test "a request with another protocol version gets the version error", %{runtime_dir: dir} do
    reply = call(dir, %{v: 2, op: "show"})

    assert %{"v" => @version, "err" => %{"code" => "version"}} = reply
  end

  test "a line that isn't JSON gets a bad_request error", %{runtime_dir: dir} do
    sock = connect(dir)
    :ok = :gen_tcp.send(sock, "not json\n")

    assert %{"err" => %{"code" => "bad_request"}} = read(sock)
  end

  test "show is answered at once", %{runtime_dir: dir} do
    assert %{"v" => @version, "ok" => %{}} = call(dir, %{v: @version, op: "show"})
  end

  test "a review call blocks until the human approves, and is answered with the outcome", %{
    runtime_dir: dir,
    repo: repo
  } do
    sock = review(dir, repo)
    session = wait_for_session(repo)
    assert {:error, :timeout} = :gen_tcp.recv(sock, 0, @silence)

    {:ok, _} = Reviewing.approve(session)

    assert %{"v" => @version, "ok" => %{"outcome" => "approved"}} = read(sock)
  end

  test "acknowledging the outcome lets the next review open a new Session", %{
    runtime_dir: dir,
    repo: repo
  } do
    sock = review(dir, repo)
    session = wait_for_session(repo)
    {:ok, _} = Reviewing.approve(session)
    read(sock)

    :ok = send_line(sock, %{v: @version, op: "ack"})

    assert %{"ok" => %{}} = read(sock)
    {:ok, next} = Reviewing.request_review(repo)
    assert next.id != session.id
  end

  test "an outcome the CLI never acknowledged is given to the next review call", %{
    runtime_dir: dir,
    repo: repo
  } do
    sock = review(dir, repo)
    session = wait_for_session(repo)
    {:ok, _} = Reviewing.approve(session)
    read(sock)
    :gen_tcp.close(sock)

    again = review(dir, repo)

    assert %{"ok" => %{"outcome" => "approved"}} = read(again)
  end

  test "a second review call on a Session already waited on is refused as busy", %{
    runtime_dir: dir,
    repo: repo
  } do
    _first = review(dir, repo)
    wait_for_session(repo)

    second = review(dir, repo)

    assert %{"err" => %{"code" => "busy"}} = read(second)
  end

  test "a refused review call leaves the options of the waiting one alone", %{
    runtime_dir: dir,
    repo: repo
  } do
    TestRepo.write!(repo, "untracked.txt", "u\n")
    _first = review(dir, repo)
    session = wait_for_session(repo)

    refused = call(dir, %{v: @version, op: "review", cwd: repo, untracked: false})

    assert %{"err" => %{"code" => "busy"}} = refused
    {:ok, changeset} = Akshually.Reviewing.changeset(session)
    assert Enum.map(changeset.files, & &1.path) == ["untracked.txt"]
  end

  test "a review call that goes away stops waiting, so the next one is not busy", %{
    runtime_dir: dir,
    repo: repo
  } do
    first = review(dir, repo)
    session = wait_for_session(repo)
    :gen_tcp.close(first)

    # The disconnect is noticed asynchronously: ask until a call is no longer refused.
    reply =
      Enum.find_value(1..100, fn _ ->
        sock = review(dir, repo)

        case :gen_tcp.recv(sock, 0, 100) do
          {:ok, line} ->
            Process.sleep(10)

            if match?(%{"err" => %{"code" => "busy"}}, Jason.decode!(line)),
              do: nil,
              else: :answered

          {:error, :timeout} ->
            {:waiting, sock}
        end
      end)

    assert {:waiting, sock} = reply
    {:ok, _} = Reviewing.approve(session)
    assert %{"ok" => %{"outcome" => "approved"}} = read(sock)
  end

  describe "a Round" do
    setup %{repo: repo} do
      TestRepo.write!(repo, "lib.rs", "fn a() {}\nfn b() {}\n")
      :ok
    end

    defp draft_on_review(session, body),
      do: {:ok, _} = Reviewing.start_thread(session, %{kind: :review}, body)

    test "handed over while the review call waits is its answer, and makes it the agent's Turn",
         %{runtime_dir: dir, repo: repo} do
      sock = review(dir, repo)
      session = wait_for_session(repo)
      draft_on_review(session, "Add a changelog entry.")

      {:ok, _round} = Reviewing.hand_over_round(session)

      assert %{"ok" => %{"outcome" => "round", "number" => 1, "threads" => [thread]}} = read(sock)
      assert %{"id" => "T1", "anchor" => %{"kind" => "review"}, "excerpt" => ""} = thread

      assert [%{"author" => "human", "body" => "Add a changelog entry.", "round" => 1}] =
               thread["comments"]

      assert Reviewing.turn(Reviewing.get_session!(session.id)) == :agent
    end

    test "never acknowledged is given to the next review call, which then hands the Turn back",
         %{runtime_dir: dir, repo: repo} do
      first = review(dir, repo)
      session = wait_for_session(repo)
      draft_on_review(session, "One.")
      {:ok, _} = Reviewing.hand_over_round(session)
      assert %{"ok" => %{"outcome" => "round"}} = read(first)
      :gen_tcp.close(first)

      again = review(dir, repo)

      assert %{"ok" => %{"outcome" => "round", "number" => 1}} = read(again)
      assert Reviewing.turn(Reviewing.get_session!(session.id)) == :agent

      :ok = send_line(again, %{v: @version, op: "ack"})
      assert %{"ok" => %{}} = read(again)
      assert Reviewing.pending_round(session) == nil

      # With nothing left to give, the next call waits, and it is the human's Turn again.
      next = review(dir, repo)

      Poll.until("the Turn to come back to the human", fn ->
        Reviewing.turn(Reviewing.get_session!(session.id)) == :human
      end)

      assert {:error, :timeout} = :gen_tcp.recv(next, 0, @silence)
    end

    test "a busy review call doesn't change the Turn", %{runtime_dir: dir, repo: repo} do
      first = review(dir, repo)
      session = wait_for_session(repo)
      draft_on_review(session, "One.")
      {:ok, _} = Reviewing.hand_over_round(session)
      read(first)
      second = review(dir, repo)

      assert %{"err" => %{"code" => "busy"}} = read(second)
      assert Reviewing.turn(Reviewing.get_session!(session.id)) == :agent
    end
  end

  test "outside a repository a review call fails and says why", %{runtime_dir: dir} do
    outside = TestRepo.dir!()

    reply = call(dir, %{v: @version, op: "review", cwd: outside})

    assert %{"err" => %{"code" => "failed", "message" => message}} = reply
    assert message =~ "not a git repository"
  end

  test "test control is refused unless the app was started for tests", %{runtime_dir: dir} do
    assert %{"err" => %{"code" => "forbidden"}} = call(dir, %{v: @version, op: "test.state"})
  end

  describe "with test control" do
    setup do
      Application.put_env(:akshually, :test_control, true)
      on_exit(fn -> Application.delete_env(:akshually, :test_control) end)
    end

    test "the human can approve a Session over the socket", %{runtime_dir: dir, repo: repo} do
      sock = review(dir, repo)
      session = wait_for_session(repo)

      assert %{"ok" => %{"pid" => _, "sessions" => [%{"id" => id}]}} =
               call(dir, %{v: @version, op: "test.state"})

      assert id == session.id

      human = %{v: @version, op: "test.human", cmd: %{approve: %{session: session.id}}}
      assert %{"ok" => %{}} = call(dir, human)
      assert %{"ok" => %{"outcome" => "approved"}} = read(sock)
    end

    test "the human can close a Session, and the waiting review is told it is Abandoned", %{
      runtime_dir: dir,
      repo: repo
    } do
      sock = review(dir, repo)
      session = wait_for_session(repo)

      human = %{v: @version, op: "test.human", cmd: %{abandon: %{session: session.id}}}
      assert %{"ok" => %{}} = call(dir, human)

      assert %{"ok" => %{"outcome" => "abandoned"}} = read(sock)
    end
  end

  describe "reply and resolve" do
    setup %{repo: repo} do
      TestRepo.write!(repo, "lib.rs", "fn a() {}\n")
      {:ok, session} = Reviewing.request_review(repo)
      {:ok, _} = Reviewing.start_thread(session, %{kind: :review}, "Why?")
      {:ok, _round} = Reviewing.hand_over_round(session)
      {:ok, session: session}
    end

    defp reply_to(dir, repo, thread, body),
      do: call(dir, %{v: @version, op: "reply", cwd: repo, thread: thread, body: body})

    defp resolve_op(dir, repo, thread),
      do: call(dir, %{v: @version, op: "resolve", cwd: repo, thread: thread})

    test "a reply is answered at once and is the agent's Comment in the Thread", %{
      runtime_dir: dir,
      repo: repo,
      session: session
    } do
      assert %{"ok" => %{}} = reply_to(dir, repo, "T1", "Done.")

      assert [thread] = Reviewing.threads(session)
      assert Enum.map(thread.comments, &{&1.author, &1.body}) == [human: "Why?", agent: "Done."]
    end

    test "a resolve is answered at once and marks the Thread Resolved", %{
      runtime_dir: dir,
      repo: repo,
      session: session
    } do
      assert %{"ok" => %{}} = resolve_op(dir, repo, "T1")

      assert [%{resolved_by: :agent}] = Reviewing.threads(session)
    end

    test "tells the Window at once", %{runtime_dir: dir, repo: repo, session: session} do
      AkshuallyWeb.Endpoint.subscribe("session:" <> session.id)

      assert %{"ok" => %{}} = reply_to(dir, repo, "T1", "Done.")

      assert_receive %Phoenix.Socket.Broadcast{event: "changed"}
    end

    test "an unknown Thread fails and says what to run", %{runtime_dir: dir, repo: repo} do
      for reply <- [reply_to(dir, repo, "T9", "Hi"), resolve_op(dir, repo, "T9")] do
        assert %{"err" => %{"code" => "failed", "message" => message}} = reply
        assert message =~ "no Thread T9"
        assert message =~ "akshually review"
      end
    end

    test "with no Session for the branch, the error is no_session", %{runtime_dir: dir} do
      other = TestRepo.init!()

      for reply <- [reply_to(dir, other, "T1", "Hi"), resolve_op(dir, other, "T1")] do
        assert %{"err" => %{"code" => "no_session", "message" => message}} = reply
        assert message =~ "no Session"
      end
    end

    test "an ended Session's error is ended", %{runtime_dir: dir, repo: repo, session: session} do
      {:ok, _} = Reviewing.approve(session)

      for reply <- [reply_to(dir, repo, "T1", "Hi"), resolve_op(dir, repo, "T1")] do
        assert %{"err" => %{"code" => "ended"}} = reply
      end
    end

    test "an empty reply fails", %{runtime_dir: dir, repo: repo} do
      assert %{"err" => %{"code" => "failed"}} = reply_to(dir, repo, "T1", "  ")
    end

    test "a request with no cwd, thread or body is a bad request", %{runtime_dir: dir} do
      assert %{"err" => %{"code" => "bad_request"}} = call(dir, %{v: @version, op: "reply"})

      assert %{"err" => %{"code" => "bad_request"}} =
               call(dir, %{v: @version, op: "resolve", cwd: "/"})
    end
  end

  test "start records the Session base and answers at once", %{runtime_dir: dir, repo: repo} do
    assert %{"ok" => %{}} = call(dir, %{v: @version, op: "start", cwd: repo})
  end

  test "start outside a repository fails and says why", %{runtime_dir: dir} do
    reply = call(dir, %{v: @version, op: "start", cwd: TestRepo.dir!()})

    assert %{"err" => %{"code" => "failed", "message" => message}} = reply
    assert message =~ "not a git repository"
  end

  test "review options that can't be used fail the call", %{runtime_dir: dir, repo: repo} do
    for options <- [%{base: "no-such-ref"}, %{base: "main", range: "HEAD~1..HEAD"}] do
      request = Map.merge(%{v: @version, op: "review", cwd: repo}, options)

      assert %{"err" => %{"code" => "failed"}} = call(dir, request)
    end

    assert Akshually.Reviewing.list_sessions!() == []
  end

  test "a second listener on a socket that answers refuses to start", %{runtime_dir: dir} do
    # Not under the supervisor: the restart would hide the error.
    Process.flag(:trap_exit, true)

    assert {:error, {:already_running, _path}} =
             Socket.Listener.start_link(runtime_dir: dir, name: :second_listener)
  end

  test "a socket file left by a crash is replaced", %{runtime_dir: _dir} do
    stale_dir = TestRepo.dir!()
    File.write!(Path.join(stale_dir, "akshually.sock"), "")
    name = :stale_listener

    {:ok, pid} =
      Socket.Listener.start_link(runtime_dir: stale_dir, connections: nil, name: name)

    assert Process.alive?(pid)
    GenServer.stop(pid)
  end
end
