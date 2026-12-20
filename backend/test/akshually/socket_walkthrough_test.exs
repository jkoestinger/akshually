defmodule Akshually.SocketWalkthroughTest do
  use Akshually.DataCase

  import Akshually.SocketClient

  alias Akshually.Forge.Fake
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

  describe "attaching Walkthroughs to Review Sessions (non-blocking --review)" do
    test "creates W1, W2, and updates W1 non-blockingly on a local branch without locking agent role",
         %{runtime_dir: dir, repo: repo} do
      sock = connect(dir)

      :ok =
        send_line(sock, %{
          v: @version,
          op: "walkthrough",
          review: true,
          cwd: repo,
          walkthrough: sample_doc()
        })

      assert %{"v" => @version, "ok" => %{"walkthrough" => "W1"}} = read(sock)
      :gen_tcp.close(sock)

      [session] = Reviewing.list_sessions!()
      assert session.source == :local
      assert session.agent == nil
      assert session.turn == :agent

      # Second Walkthrough gets W2.
      sock2 = connect(dir)

      :ok =
        send_line(sock2, %{
          v: @version,
          op: "walkthrough",
          review: true,
          cwd: repo,
          walkthrough: Map.put(sample_doc(), "title", "Deep dive")
        })

      assert %{"ok" => %{"walkthrough" => "W2"}} = read(sock2)
      :gen_tcp.close(sock2)

      # Updating W1 by ID keeps W1 and updates its title.
      sock3 = connect(dir)

      :ok =
        send_line(sock3, %{
          v: @version,
          op: "walkthrough",
          review: true,
          cwd: repo,
          id: "W1",
          walkthrough: Map.put(sample_doc(), "title", "Auth flow (v2)")
        })

      assert %{"ok" => %{"walkthrough" => "W1"}} = read(sock3)
      :gen_tcp.close(sock3)

      [w1, w2] = Reviewing.walkthroughs(session)
      assert w1.title == "Auth flow (v2)"
      assert w2.title == "Deep dive"
    end

    test "attaches a Walkthrough non-blockingly to a Pull Request Review Session", %{
      runtime_dir: dir,
      repo: repo
    } do
      Fake.reset()

      Fake.put(
        repo: "acme/web",
        number: 19,
        title: "Add feature",
        author: "maria",
        head_branch: "feat",
        changeset: Fake.lib_changeset()
      )

      pr_url = "https://github.com/acme/web/pull/19"
      sock = connect(dir)

      :ok =
        send_line(sock, %{
          v: @version,
          op: "walkthrough",
          review: true,
          cwd: repo,
          pr: pr_url,
          walkthrough: %{
            "title" => "PR tour",
            "steps" => [
              %{
                "title" => "Diff step",
                "body" => "Explains lib.rs.",
                "pointers" => [
                  %{
                    "kind" => "diff",
                    "path" => "lib.rs",
                    "side" => "new",
                    "start_line" => 2,
                    "end_line" => 3
                  }
                ]
              }
            ]
          }
        })

      assert %{"ok" => %{"walkthrough" => "W1"}} = read(sock)
      :gen_tcp.close(sock)

      [session] = Reviewing.list_sessions!()
      assert session.source == :pull_request
      assert session.agent == :co_reviewer
      assert [%{title: "PR tour"}] = Reviewing.walkthroughs(session)
    end

    test "returns ended error code when the local Review Session has already ended", %{
      runtime_dir: dir,
      repo: repo
    } do
      {:ok, session} = Reviewing.request_review(repo)
      {:ok, _} = Reviewing.approve(session)

      sock = connect(dir)

      :ok =
        send_line(sock, %{
          v: @version,
          op: "walkthrough",
          review: true,
          cwd: repo,
          walkthrough: sample_doc()
        })

      assert %{"err" => %{"code" => "ended"}} = read(sock)
      :gen_tcp.close(sock)
    end
  end

  test "delivers Round with session ID and Walkthrough/Step Anchors, supports reply/resolve by session, and revises Steps on reconnect",
       %{runtime_dir: dir, repo: repo} do
    sock = open_walkthrough(dir, repo)
    session = await_walkthrough_session()
    session_id = session.id

    {:ok, _wt_thread} =
      Reviewing.start_thread(session, %{kind: :walkthrough, walkthrough: "W1"}, "General note")

    {:ok, _step_thread} =
      Reviewing.start_thread(
        session,
        %{kind: :step, walkthrough: "W1", step: "intro"},
        "Step question"
      )

    {:ok, _round} = Reviewing.hand_over_round(session)

    assert %{
             "v" => @version,
             "ok" => %{
               "outcome" => "round",
               "number" => 1,
               "session" => ^session_id,
               "threads" => [
                 %{"id" => "T1", "anchor" => %{"kind" => "walkthrough", "walkthrough" => "W1"}},
                 %{
                   "id" => "T2",
                   "anchor" => %{"kind" => "step", "walkthrough" => "W1", "step" => "intro"}
                 }
               ]
             }
           } = read(sock)

    :ok = send_line(sock, %{v: @version, op: "ack"})
    assert %{"ok" => %{}} = read(sock)
    :gen_tcp.close(sock)

    # Agent replies to T1 and resolves T2 using session ID
    reply_sock = connect(dir)

    :ok =
      send_line(reply_sock, %{
        v: @version,
        op: "reply",
        session: session_id,
        thread: "T1",
        body: "Good point!"
      })

    assert %{"ok" => %{}} = read(reply_sock)

    resolve_sock = connect(dir)

    :ok =
      send_line(resolve_sock, %{
        v: @version,
        op: "resolve",
        session: session_id,
        thread: "T2"
      })

    assert %{"ok" => %{}} = read(resolve_sock)

    # Reconnect with revised Steps: passes Turn back to human and blocks for Closed
    revised = %{
      "title" => "Auth flow v2",
      "steps" => [
        %{
          "id" => "intro",
          "title" => "Entry point (updated)",
          "body" => "Clarified prose.",
          "pointers" => [
            %{"kind" => "file", "path" => "lib/auth.ex", "start_line" => 1, "end_line" => 3}
          ]
        }
      ]
    }

    reconnect = connect(dir)

    :ok =
      send_line(reconnect, %{
        v: @version,
        op: "walkthrough",
        cwd: repo,
        session: session_id,
        walkthrough: revised
      })

    Poll.until("human's Turn after walkthrough reconnect", fn ->
      Reviewing.turn(Reviewing.get_session!(session_id)) == :human
    end)

    assert Reviewing.walkthrough(Reviewing.get_session!(session_id)).title == "Auth flow v2"
    assert {:error, :timeout} = :gen_tcp.recv(reconnect, 0, @silence)

    {:ok, _} = Reviewing.abandon(Reviewing.get_session!(session_id))
    assert %{"ok" => %{"outcome" => "closed", "session" => ^session_id}} = read(reconnect)
  end

  test "reply and resolve by unknown session return no_session", %{runtime_dir: dir} do
    sock = connect(dir)

    :ok =
      send_line(sock, %{
        v: @version,
        op: "reply",
        session: "00000000-0000-0000-0000-000000000000",
        thread: "T1",
        body: "hi"
      })

    assert %{"err" => %{"code" => "no_session"}} = read(sock)
  end

  test "walkthrough --review with thread links requested_by_thread_id and rejects unknown threads",
       %{runtime_dir: dir, repo: repo} do
    TestRepo.commit!(repo, "Initial")
    TestRepo.git!(repo, ["checkout", "-q", "-b", "feature"])
    TestRepo.write!(repo, "lib/auth.ex", "defmodule Auth do\n  def ok, do: :changed\nend\n")

    {:ok, session} = Reviewing.request_review(repo)
    :ok = Reviewing.agent_asks_for_review(session)

    {:ok, t1} =
      Reviewing.request_walkthrough(
        session,
        %{kind: :file, path: "lib/auth.ex"},
        "Walk me through Auth"
      )

    # Start waiting on `review` and hand over the Round; verify walkthrough_requested arrives on wire.
    review_sock = connect(dir)
    :ok = send_line(review_sock, %{v: @version, op: "review", cwd: repo})

    {:ok, _round} = Reviewing.hand_over_round(session)

    assert %{
             "ok" => %{
               "outcome" => "round",
               "number" => 1,
               "threads" => [
                 %{
                   "id" => "T1",
                   "walkthrough_requested" => true,
                   "comments" => [%{"body" => "Walk me through Auth"}]
                 }
               ]
             }
           } = read(review_sock)

    :ok = send_line(review_sock, %{v: @version, op: "ack"})
    assert %{"ok" => %{}} = read(review_sock)
    :gen_tcp.close(review_sock)

    # Attach a Walkthrough linked to T1 via socket.
    sock = connect(dir)

    :ok =
      send_line(sock, %{
        v: @version,
        op: "walkthrough",
        cwd: repo,
        review: true,
        thread: "T1",
        walkthrough: sample_doc()
      })

    assert %{"ok" => %{"walkthrough" => "W1"}} = read(sock)
    assert [%{requested_by_thread_id: thread_id}] = Reviewing.walkthroughs(session)
    assert thread_id == t1.id

    # Unknown thread returns an error.
    bad_sock = connect(dir)

    :ok =
      send_line(bad_sock, %{
        v: @version,
        op: "walkthrough",
        cwd: repo,
        review: true,
        thread: "T99",
        walkthrough: sample_doc()
      })

    assert %{"err" => %{"code" => "failed", "message" => msg}} = read(bad_sock)
    assert msg =~ "no Thread T99"
  end

  test "Pull Request Review delivers Walkthrough Threads and walkthrough_requested via socket",
       %{runtime_dir: dir, repo: repo} do
    Fake.put(
      repo: "acme/web",
      number: 99,
      title: "PR with walkthrough",
      author: "maria",
      head_branch: "wt-pr",
      head_sha: "sha-99",
      base_sha: "base-0",
      changeset: Fake.lib_changeset()
    )

    pr_url = "https://github.com/acme/web/pull/99"
    {:ok, session} = Reviewing.open_co_review(pr_url)
    :ok = Reviewing.agent_asks_for_review(session)

    {:ok, t1} =
      Reviewing.request_walkthrough(session, %{kind: :review}, "Explain overall structure")

    review_sock = connect(dir)
    :ok = send_line(review_sock, %{v: @version, op: "review", pr: pr_url})
    {:ok, _round} = Reviewing.hand_over_round(session)

    assert %{
             "ok" => %{
               "outcome" => "round",
               "threads" => [%{"id" => "T1", "walkthrough_requested" => true}]
             }
           } = read(review_sock)

    :ok = send_line(review_sock, %{v: @version, op: "ack"})
    assert %{"ok" => %{}} = read(review_sock)
    :gen_tcp.close(review_sock)

    attach_sock = connect(dir)

    :ok =
      send_line(attach_sock, %{
        v: @version,
        op: "walkthrough",
        cwd: repo,
        review: true,
        pr: pr_url,
        thread: "T1",
        walkthrough: %{
          "title" => "PR tour",
          "steps" => [%{"id" => "s1", "title" => "Intro", "body" => "Hi"}]
        }
      })

    assert %{"ok" => %{"walkthrough" => "W1"}} = read(attach_sock)
    assert [%{requested_by_thread_id: thread_id}] = Reviewing.walkthroughs(session)
    assert thread_id == t1.id
  end

  test "reconnecting to an already-acknowledged closed Walkthrough returns ended", %{
    runtime_dir: dir,
    repo: repo
  } do
    sock = open_walkthrough(dir, repo)
    session = await_walkthrough_session()

    {:ok, _closed} = Reviewing.abandon(session)
    assert %{"ok" => %{"outcome" => "closed"}} = read(sock)
    :ok = send_line(sock, %{v: @version, op: "ack"})
    assert %{"ok" => %{}} = read(sock)
    :gen_tcp.close(sock)

    sock2 = connect(dir)
    :ok = send_line(sock2, %{v: @version, op: "walkthrough", session: session.id})
    assert %{"err" => %{"code" => "ended", "message" => "this Session has ended"}} = read(sock2)
    :gen_tcp.close(sock2)
  end

  test "reply --session with a missing Session ID returns a clear no_session message", %{
    runtime_dir: dir
  } do
    sock = connect(dir)

    :ok =
      send_line(sock, %{
        v: @version,
        op: "reply",
        session: "missing-session-id",
        thread: "T1",
        body: "Hello"
      })

    assert %{"err" => %{"code" => "no_session", "message" => "no Session missing-session-id"}} =
             read(sock)

    :gen_tcp.close(sock)
  end
end
