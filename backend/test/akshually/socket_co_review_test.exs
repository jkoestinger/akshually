defmodule Akshually.SocketCoReviewTest do
  # `akshually draft --pr`, `review --pr`, `reply --pr` and `resolve --pr` over the socket, as
  # the CLI sends them, against a fake Forge.
  use Akshually.DataCase

  import Akshually.SocketClient

  alias Akshually.Changeset
  alias Akshually.Changeset.FileDiff
  alias Akshually.Forge.Fake
  alias Akshually.Poll
  alias Akshually.Reviewing
  alias Akshually.TestRepo

  @version 3
  @url "https://github.com/acme/web/pull/7"

  setup do
    Fake.reset()
    Fake.login_as("lee")

    Fake.put(
      repo: "acme/web",
      number: 7,
      title: "Add SSO login",
      author: "maria",
      head_branch: "sso",
      changeset: %Changeset{
        files: [%FileDiff{path: "login.rs", status: :modified}],
        read: fn _side, _path -> "fn login() {\n    sso();\n}\n" end
      }
    )

    runtime_dir = TestRepo.dir!()
    start_supervised!({Akshually.Socket, runtime_dir: runtime_dir})
    {:ok, dir: runtime_dir}
  end

  defp draft(dir, anchor, body, extra \\ %{}) do
    request = %{v: @version, op: "draft", cwd: "/anywhere", pr: @url, anchor: anchor, body: body}
    call(dir, Map.merge(request, extra))
  end

  defp lines(first, last),
    do: %{kind: "lines", path: "login.rs", side: "new", start: first, end: last}

  test "draft adds a Draft to the Pull Request's Session and answers its Thread ID", %{dir: dir} do
    assert %{"ok" => %{"thread" => "T1"}} = draft(dir, lines(2, 2), "Which provider?")

    assert %{"ok" => %{"thread" => "T2"}} =
             draft(dir, lines(2, 2), "Name it.", %{suggestion: "    okta();\n"})

    assert %{"ok" => %{"thread" => "T3"}} = draft(dir, %{kind: "file", path: "login.rs"}, "Hm.")
    assert %{"ok" => %{"thread" => "T4"}} = draft(dir, %{kind: "review"}, "Small.")

    assert [session] = Reviewing.list_sessions!()
    assert session.agent == :co_reviewer
    assert length(Reviewing.threads(session)) == 4
  end

  test "draft with an Anchor that isn't in the Changeset fails and says why", %{dir: dir} do
    assert %{"err" => %{"code" => "failed", "message" => message}} =
             draft(dir, lines(9, 9), "Hm.")

    assert message =~ "login.rs has no new lines 9-9"

    assert %{"err" => %{"code" => "failed", "message" => message}} =
             draft(dir, %{kind: "file", path: "nope.rs"}, "Hm.")

    assert message =~ "nope.rs isn't changed"
    assert Reviewing.threads(List.first(Reviewing.list_sessions!())) == []
  end

  test "draft with an Anchor it can't read is a bad request", %{dir: dir} do
    assert %{"err" => %{"code" => "bad_request"}} = draft(dir, %{kind: "lines"}, "Hm.")
    assert %{"err" => %{"code" => "bad_request"}} = draft(dir, %{kind: "blob"}, "Hm.")
    assert %{"err" => %{"code" => "bad_request"}} = draft(dir, lines(2, 2), 7)
  end

  test "draft of local work isn't available yet", %{dir: dir} do
    request = %{v: @version, op: "draft", cwd: "/anywhere", anchor: %{kind: "review"}, body: "x"}

    assert %{"err" => %{"code" => "failed", "message" => message}} = call(dir, request)
    assert message =~ "isn't available yet"
  end

  test "review --pr hands the Drafts to the human; a question comes back as a Round, answered by reply --pr",
       %{dir: dir} do
    Application.put_env(:akshually, :test_control, true)
    on_exit(fn -> Application.delete_env(:akshually, :test_control) end)
    draft(dir, lines(2, 2), "Validate the state.")
    draft(dir, %{kind: "review"}, "Small and clear.")

    sock = connect(dir)
    :ok = send_line(sock, %{v: @version, op: "review", cwd: "/anywhere", pr: @url})
    session = Poll.until("the Session", fn -> List.first(Reviewing.list_sessions!()) end)
    Poll.until("the human's Turn", fn -> Reviewing.get_session!(session.id).turn == :human end)

    [questioned | _] = Reviewing.threads(session)
    {:ok, _} = Reviewing.reply_in_thread(questioned, "Which state?")
    {:ok, _} = Reviewing.hand_over_round(session)

    assert %{"ok" => %{"outcome" => "round", "number" => 1, "threads" => [thread]}} = read(sock)
    assert thread["id"] == "T1"
    assert [%{"author" => "human", "body" => "Which state?"}] = thread["comments"]
    :ok = send_line(sock, %{v: @version, op: "ack"})
    assert %{"ok" => %{}} = read(sock)

    assert %{"ok" => %{}} =
             call(dir, %{
               v: @version,
               op: "reply",
               cwd: "/x",
               pr: @url,
               thread: "T1",
               body: "OAuth."
             })

    assert %{"err" => %{"code" => "failed", "message" => message}} =
             call(dir, %{v: @version, op: "reply", cwd: "/x", pr: @url, thread: "T2", body: "?"})

    assert message =~ "no Thread T2"

    assert %{"ok" => %{}} =
             call(dir, %{v: @version, op: "resolve", cwd: "/x", pr: @url, thread: "T1"})

    assert Reviewing.get_thread!(questioned.id).resolved_by == :agent

    # Its next review call is the human's Turn, and returns what the human Published.
    sock = connect(dir)
    :ok = send_line(sock, %{v: @version, op: "review", cwd: "/anywhere", pr: @url})
    Poll.until("the human's Turn", fn -> Reviewing.get_session!(session.id).turn == :human end)
    {:ok, thread_comment} = Reviewing.threads(session) |> hd() |> then(&{:ok, hd(&1.comments)})
    {:ok, _} = Reviewing.keep_draft(thread_comment)
    {:ok, _} = Reviewing.publish(session, :request_changes, "")

    assert %{"ok" => %{"outcome" => "published", "verdict" => "request_changes", "url" => url}} =
             read(sock)

    assert url =~ "pullrequestreview"
  end

  test "reply --pr with no Session says so and opens none", %{dir: dir} do
    request = %{v: @version, op: "reply", cwd: "/x", pr: @url, thread: "T1", body: "Hi."}

    assert %{"err" => %{"code" => "no_session"}} = call(dir, request)
    assert Reviewing.list_sessions!() == []
  end
end
