defmodule Akshually.SocketPullRequestTest do
  # `akshually review --pr <url>` over the socket, as the CLI sends it, against a fake Forge.
  use Akshually.DataCase

  import Akshually.SocketClient

  alias Akshually.Forge.Fake
  alias Akshually.Poll
  alias Akshually.Reviewing
  alias Akshually.Socket
  alias Akshually.TestRepo

  @version Akshually.Socket.version()
  @url "https://github.com/acme/web/pull/482"

  setup do
    Fake.reset()
    Fake.put(repo: "acme/web", number: 482, title: "Add retries", head_branch: "retries")
    runtime_dir = TestRepo.dir!()
    start_supervised!({Socket, runtime_dir: runtime_dir})
    {:ok, runtime_dir: runtime_dir}
  end

  defp review_pr(dir, url) do
    sock = connect(dir)
    :ok = send_line(sock, %{v: @version, op: "review", cwd: "/anywhere", pr: url})
    sock
  end

  test "opens a Session on the Pull Request and waits on it until the human closes it", %{
    runtime_dir: dir
  } do
    sock = review_pr(dir, @url)

    session =
      Poll.until("the call to open a Session", fn -> List.first(Reviewing.list_sessions!()) end)

    assert Reviewing.name(session) == "acme/web #482"
    Poll.until("the call to wait", fn -> Registry.count(Socket.waiters()) > 0 end)
    # Nothing of the work is read again for the agent's call: there is no work of the agent's.
    refute Enum.any?(Fake.calls(), &match?({:changeset, _}, &1))

    human = %{v: @version, op: "test.human", cmd: %{abandon: %{session: session.id}}}
    # The test control op is only on for tests that ask.
    Application.put_env(:akshually, :test_control, true)
    on_exit(fn -> Application.delete_env(:akshually, :test_control) end)
    assert %{"ok" => %{}} = call(dir, human)

    assert %{"ok" => %{"outcome" => "abandoned"}} = read(sock)
  end

  test "a Pull Request that can't be read fails the call, saying what to check", %{
    runtime_dir: dir
  } do
    sock = review_pr(dir, "https://github.com/acme/web/pull/999")

    assert %{"err" => %{"code" => "failed", "message" => message}} = read(sock)
    assert message =~ "acme/web#999 doesn't exist, or the token can't see it"
    assert Reviewing.list_sessions!() == []
  end

  @tag :tmp_dir
  test "opens a Session on a GitLab merge request, called a Pull Request", %{
    runtime_dir: dir,
    tmp_dir: tmp
  } do
    config = Path.join(tmp, "config.toml")
    File.write!(config, ~s([[hosts]]\nkind = "gitlab"\nhost = "gitlab.example.com"\n))
    previous = Application.fetch_env!(:akshually, :config_file)
    Application.put_env(:akshually, :config_file, config)
    on_exit(fn -> Application.put_env(:akshually, :config_file, previous) end)
    url = "https://gitlab.example.com/platform/infra/-/merge_requests/97"

    Fake.put(
      host: "gitlab.example.com",
      repo: "platform/infra",
      number: 97,
      title: "Rotate",
      url: url
    )

    review_pr(dir, url)

    session =
      Poll.until("the call to open a Session", fn -> List.first(Reviewing.list_sessions!()) end)

    assert Reviewing.name(session) == "platform/infra !97"

    # A URL on a GitLab that isn't configured says so in the CLI's own words.
    sock = review_pr(dir, "https://gitlab.other.example/a/b/-/merge_requests/1")
    assert %{"err" => %{"message" => message}} = read(sock)
    assert message =~ "isn't a Pull Request on a Forge akshually knows"
    refute message =~ "merge request"
  end

  test "a URL that is no Pull Request fails the call", %{runtime_dir: dir} do
    sock = review_pr(dir, "https://example.org/some/page")

    assert %{"err" => %{"code" => "failed", "message" => message}} = read(sock)
    assert message =~ "isn't a Pull Request on a Forge akshually knows"
  end

  test "a second call on the same Pull Request is told another call is waiting", %{
    runtime_dir: dir
  } do
    _first = review_pr(dir, @url)
    Poll.until("the first call to wait", fn -> Reviewing.list_sessions!() != [] end)
    Poll.until("the first call to be registered", fn -> waiting?() end)

    second = review_pr(dir, @url <> "/files")

    assert %{"err" => %{"code" => "busy"}} = read(second)
  end

  defp waiting?, do: Registry.count(Socket.waiters()) > 0
end
