defmodule Akshually.SocketGitLabCoReviewTest do
  # `akshually draft --pr`, `review --pr`, `reply --pr` and `resolve --pr` on a GitLab merge
  # request over the socket, as the CLI sends them, against a fake Forge: they work as on GitHub.
  use Akshually.DataCase

  import Akshually.SocketClient

  alias Akshually.Changeset
  alias Akshually.Changeset.FileDiff
  alias Akshually.Forge.Fake
  alias Akshually.Poll
  alias Akshually.Reviewing
  alias Akshually.TestRepo

  @moduletag :tmp_dir

  @version Akshually.Socket.version()
  @url "https://gitlab.example.com/platform/infra/-/merge_requests/97"

  setup %{tmp_dir: tmp} do
    config = Path.join(tmp, "config.toml")
    File.write!(config, ~s([[hosts]]\nkind = "gitlab"\nhost = "gitlab.example.com"\n))
    previous = Application.fetch_env!(:akshually, :config_file)
    Application.put_env(:akshually, :config_file, config)
    on_exit(fn -> Application.put_env(:akshually, :config_file, previous) end)
    Application.put_env(:akshually, :test_control, true)
    on_exit(fn -> Application.delete_env(:akshually, :test_control) end)

    Fake.reset()

    Fake.put(
      host: "gitlab.example.com",
      repo: "platform/infra",
      number: 97,
      title: "Rotate credentials",
      url: @url,
      author: "tom",
      changeset: %Changeset{
        files: [%FileDiff{path: "login.rs", status: :modified}],
        read: fn _side, _path -> "fn login() {\n    sso();\n}\n" end
      }
    )

    runtime_dir = TestRepo.dir!()
    start_supervised!({Akshually.Socket, runtime_dir: runtime_dir})
    {:ok, dir: runtime_dir}
  end

  test "draft, reply and resolve work with a merge request's URL, and name a Pull Request", %{
    dir: dir
  } do
    anchor = %{kind: "lines", path: "login.rs", side: "new", start: 2, end: 2}
    request = %{v: @version, op: "draft", cwd: "/anywhere", pr: @url, anchor: anchor}

    assert %{"ok" => %{"thread" => "T1"}} = call(dir, Map.put(request, :body, "Which state?"))

    assert [session] = Reviewing.list_sessions!()
    assert Reviewing.name(session) == "platform/infra !97"
    assert session.agent == :co_reviewer

    sock = connect(dir)
    :ok = send_line(sock, %{v: @version, op: "review", cwd: "/anywhere", pr: @url})
    Poll.until("the human's Turn", fn -> Reviewing.get_session!(session.id).turn == :human end)

    [thread] = Reviewing.threads(session)
    {:ok, _} = Reviewing.reply_in_thread(thread, "Which one?")
    {:ok, _} = Reviewing.hand_over_round(session)

    assert %{"ok" => %{"outcome" => "round", "threads" => [%{"id" => "T1"}]}} = read(sock)
    :ok = send_line(sock, %{v: @version, op: "ack"})
    assert %{"ok" => %{}} = read(sock)

    reply = %{v: @version, op: "reply", cwd: "/x", pr: @url, thread: "T1", body: "OAuth."}
    assert %{"ok" => %{}} = call(dir, reply)

    resolve = %{v: @version, op: "resolve", cwd: "/x", pr: @url, thread: "T1"}
    assert %{"ok" => %{}} = call(dir, resolve)
    assert Reviewing.get_thread!(thread.id).resolved_by == :agent
  end
end
