defmodule Akshually.UpdatesTest do
  # The update notice's state: what is on offer, how far it has got, and what is asked of the
  # shell. The shell is this test process, attached as the socket's connection would be.
  use Akshually.DataCase

  import Akshually.UpdatesHelper

  alias Akshually.PubSub
  alias Akshually.Reviewing
  alias Akshually.Shell
  alias Akshually.TestRepo
  alias Akshually.Updates

  setup do
    reset_updates!()
    :ok
  end

  defp attach_shell, do: :ok = Shell.attach(self())

  test "there is no notice until a newer release is found" do
    assert Updates.notice() == nil
  end

  test "a newer release shows a notice offering it" do
    :ok = Updates.available("0.2.0")

    assert %{version: "0.2.0", stage: :available, waiting: []} = Updates.notice()
  end

  test "the pages are told when the notice changes" do
    PubSub.subscribe(Updates.topic())

    :ok = Updates.available("0.2.0")

    assert_receive %Phoenix.Socket.Broadcast{topic: "update"}
  end

  test "Update asks the shell to install, and the notice says it is installing" do
    attach_shell()
    :ok = Updates.available("0.2.0")

    assert :ok = Updates.install()

    assert_receive {:shell_request, %{event: "install"}}
    assert %{stage: :installing} = Updates.notice()
  end

  test "Update without a shell is refused and the notice stays as it was" do
    :ok = Updates.available("0.2.0")

    assert {:error, :no_shell} = Updates.install()

    assert %{stage: :available} = Updates.notice()
  end

  test "once installed, the notice offers Restart, and Restart asks the shell to restart" do
    attach_shell()
    :ok = Updates.available("0.2.0")
    :ok = Updates.install()

    :ok = Updates.installed("0.2.0")

    assert %{version: "0.2.0", stage: :installed} = Updates.notice()
    assert :ok = Updates.restart()
    assert_receive {:shell_request, %{event: "restart"}}
  end

  test "a failed install is shown with its reason, and Update can be tried again" do
    attach_shell()
    :ok = Updates.available("0.2.0")
    :ok = Updates.install()

    :ok = Updates.failed("can't write to /usr/bin/akshually")

    assert %{stage: :failed, error: "can't write to /usr/bin/akshually"} = Updates.notice()
    assert :ok = Updates.install()
    assert %{stage: :installing, error: nil} = Updates.notice()
  end

  test "finding the same release again does not undo an install in progress or done" do
    attach_shell()
    :ok = Updates.available("0.2.0")
    :ok = Updates.install()
    :ok = Updates.available("0.2.0")
    assert %{stage: :installing} = Updates.notice()

    :ok = Updates.installed("0.2.0")
    :ok = Updates.available("0.2.0")

    assert %{stage: :installed} = Updates.notice()
  end

  test "an Update installed by `akshually update` offers Restart, even after a dismissal" do
    :ok = Updates.available("0.2.0")
    :ok = Updates.dismiss()
    assert Updates.notice() == nil

    :ok = Updates.installed("0.3.0")

    assert %{version: "0.3.0", stage: :installed} = Updates.notice()
  end

  test "a dismissed notice stays hidden when the same release is found again" do
    :ok = Updates.available("0.2.0")
    :ok = Updates.dismiss()

    :ok = Updates.available("0.2.0")

    assert Updates.notice() == nil
  end

  test "the notice says whether a shell is there to act on it" do
    :ok = Updates.available("0.2.0")
    assert %{shell?: false} = Updates.notice()

    attach_shell()

    assert %{shell?: true} = Updates.notice()
  end

  test "the notice names the Sessions whose agent is waiting in `review`, which Restart ends" do
    runtime_dir = TestRepo.dir!()
    start_supervised!({Akshually.Socket, runtime_dir: runtime_dir})
    repo = TestRepo.init!()
    :ok = Updates.available("0.2.0")
    review = Akshually.SocketClient.connect(runtime_dir)

    :ok =
      Akshually.SocketClient.send_line(review, %{
        v: Akshually.Socket.version(),
        op: "review",
        cwd: repo
      })

    waiting =
      Akshually.Poll.until("the notice to name the waiting Session", fn ->
        match?([_], Updates.notice().waiting) && Updates.notice().waiting
      end)

    session = List.first(Reviewing.list_sessions!())
    assert waiting == ["#{session.branch} (#{Path.basename(repo)})"]
  end
end
