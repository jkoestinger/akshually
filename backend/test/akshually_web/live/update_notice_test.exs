defmodule AkshuallyWeb.UpdateNoticeTest do
  # The Window's update notice: Update, then Restart, as the human sees and clicks them. The
  # shell is this test process, attached as the socket's connection would be.
  use AkshuallyWeb.ConnCase

  import Akshually.UpdatesHelper

  alias Akshually.Poll
  alias Akshually.Reviewing
  alias Akshually.Shell
  alias Akshually.TestRepo
  alias Akshually.Updates

  @notice "#update-notice"

  setup do
    reset_updates!()
    :ok
  end

  # The pages hear of a change a moment after it is made.
  defp eventually(view, what, fun), do: Poll.until(what, fn -> fun.(render(view)) end)

  test "no newer release, no notice", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")

    refute has_element?(view, @notice)
  end

  test "a release found while the Window is open appears in it and offers Update", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")

    :ok = Updates.available("0.2.0")

    eventually(view, "the notice", &(&1 =~ "0.2.0"))
    assert has_element?(view, @notice, "0.2.0")
    assert has_element?(view, "#{@notice} button", "Update")
  end

  test "the notice is a status Alert, text left and buttons right", %{conn: conn} do
    :ok = Updates.available("0.2.0")

    {:ok, view, _html} = live(conn, ~p"/")

    assert has_element?(
             view,
             "#{@notice}[role=status].alert.alert-info.justify-between > div.flex-col"
           )

    assert has_element?(
             view,
             "#{@notice} > div.flex.gap-2 > button.btn.btn-primary.btn-sm[phx-click=install_update]",
             "Update"
           )
  end

  test "the notice is on a Session's page too", %{conn: conn} do
    {:ok, session} = Reviewing.request_review(TestRepo.init!())
    :ok = Updates.available("0.2.0")

    {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")

    assert has_element?(view, @notice, "0.2.0")
  end

  test "Update asks the shell to install, then Restart, once installed, asks it to restart", %{
    conn: conn
  } do
    :ok = Shell.attach(self())
    :ok = Updates.available("0.2.0")
    {:ok, view, _html} = live(conn, ~p"/")

    view |> element("#{@notice} button", "Update") |> render_click()
    assert_receive {:shell_request, %{event: "install"}}
    assert has_element?(view, @notice, "Installing")

    :ok = Updates.installed("0.2.0")
    eventually(view, "Restart to be offered", &(&1 =~ "Restart"))
    view |> element("#{@notice} button", "Restart") |> render_click()

    assert_receive {:shell_request, %{event: "restart"}}
  end

  test "a failed install says why and offers Update again", %{conn: conn} do
    :ok = Shell.attach(self())
    :ok = Updates.available("0.2.0")
    :ok = Updates.install()
    {:ok, view, _html} = live(conn, ~p"/")

    :ok = Updates.failed("can't write to /opt/akshually, install it with the install script")

    eventually(view, "the reason", &(&1 =~ "install script"))
    assert has_element?(view, "#{@notice} button", "Update")
  end

  test "Restart names the Sessions whose agent is waiting, which it ends", %{conn: conn} do
    runtime_dir = TestRepo.dir!()
    start_supervised!({Akshually.Socket, runtime_dir: runtime_dir})
    repo = TestRepo.init!()
    review = Akshually.SocketClient.connect(runtime_dir)

    :ok =
      Akshually.SocketClient.send_line(review, %{
        v: Akshually.Socket.version(),
        op: "review",
        cwd: repo
      })

    session = Poll.until("the agent to wait", fn -> List.first(Reviewing.list_sessions!()) end)
    :ok = Shell.attach(self())
    :ok = Updates.installed("0.2.0")

    {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")

    assert has_element?(view, @notice, Path.basename(repo))
  end

  test "without a shell, an installed Update asks to restart akshually instead of offering a button",
       %{conn: conn} do
    :ok = Updates.installed("0.2.0")

    {:ok, view, _html} = live(conn, ~p"/")

    assert has_element?(view, @notice, "restart Akshually")
    refute has_element?(view, "#{@notice} button", "Restart")
  end

  test "an installed Update hints at refreshing the agent skill with akshually agent-help", %{
    conn: conn
  } do
    :ok = Shell.attach(self())
    :ok = Updates.installed("0.2.0")

    {:ok, view, _html} = live(conn, ~p"/")

    assert has_element?(
             view,
             "#{@notice} kbd.kbd.kbd-sm.text-base-content",
             "akshually agent-help"
           )
  end

  test "without a shell, an installed Update still hints at refreshing the agent skill", %{
    conn: conn
  } do
    :ok = Updates.installed("0.2.0")

    {:ok, view, _html} = live(conn, ~p"/")

    assert has_element?(
             view,
             "#{@notice} kbd.kbd.kbd-sm.text-base-content",
             "akshually agent-help"
           )
  end

  test "an available Update notice does not show the agent-help hint", %{conn: conn} do
    :ok = Updates.available("0.2.0")

    {:ok, view, _html} = live(conn, ~p"/")

    refute has_element?(view, @notice, "akshually agent-help")
  end

  test "an installing Update notice does not show the agent-help hint", %{conn: conn} do
    :ok = Shell.attach(self())
    :ok = Updates.available("0.2.0")
    :ok = Updates.install()

    {:ok, view, _html} = live(conn, ~p"/")

    refute has_element?(view, @notice, "akshually agent-help")
  end

  test "a failed Update notice does not show the agent-help hint", %{conn: conn} do
    :ok = Shell.attach(self())
    :ok = Updates.available("0.2.0")
    :ok = Updates.install()
    :ok = Updates.failed("can't write to /opt/akshually")

    {:ok, view, _html} = live(conn, ~p"/")

    refute has_element?(view, @notice, "akshually agent-help")
  end

  test "dismissing hides the notice", %{conn: conn} do
    :ok = Updates.available("0.2.0")
    {:ok, view, _html} = live(conn, ~p"/")

    view |> element("#{@notice} button", "Dismiss") |> render_click()

    refute has_element?(view, @notice)
  end
end
