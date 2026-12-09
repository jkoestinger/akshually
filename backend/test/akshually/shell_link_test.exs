defmodule Akshually.ShellLinkTest do
  # The shell's end of the socket, as the shell speaks it: one long connection the backend
  # asks things of.
  use Akshually.DataCase

  import Akshually.SocketClient
  import Akshually.UpdatesHelper

  alias Akshually.Poll
  alias Akshually.Shell
  alias Akshually.TestRepo

  @version Akshually.Socket.version()
  # Short, for a line that must not come.
  @silence 200

  setup do
    runtime_dir = TestRepo.dir!()
    start_supervised!({Akshually.Socket, runtime_dir: runtime_dir})
    {:ok, runtime_dir: runtime_dir}
  end

  defp attach(dir, extra \\ %{}) do
    sock = connect(dir)
    :ok = send_line(sock, Map.merge(%{v: @version, op: "shell"}, extra))
    sock
  end

  test "the shell attaches and is then asked things as lines on its connection", %{
    runtime_dir: dir
  } do
    sock = attach(dir)
    assert %{"v" => @version, "ok" => %{}} = read(sock)

    :ok = Shell.request(%{event: "notify", title: "Your Turn to review", body: "repo (main)"})

    assert %{
             "v" => @version,
             "event" => "notify",
             "title" => "Your Turn to review",
             "body" => "repo (main)"
           } =
             read(sock)
  end

  test "show asks the attached shell to raise its Window, with the launch's activation token", %{
    runtime_dir: dir
  } do
    sock = attach(dir)
    assert %{"ok" => %{}} = read(sock)

    assert %{"ok" => %{}} = call(dir, %{v: @version, op: "show", activation_token: "token-1"})

    assert %{"v" => @version, "event" => "show", "activation_token" => "token-1"} = read(sock)
  end

  test "show without an activation token still asks the shell", %{runtime_dir: dir} do
    sock = attach(dir)
    assert %{"ok" => %{}} = read(sock)

    assert %{"ok" => %{}} = call(dir, %{v: @version, op: "show"})

    assert %{"event" => "show", "activation_token" => nil} = read(sock)
  end

  test "a request with no shell attached is refused" do
    assert {:error, :no_shell} = Shell.request(%{event: "restart"})
  end

  test "a second shell is refused while one is attached", %{runtime_dir: dir} do
    first = attach(dir)
    assert %{"ok" => %{}} = read(first)

    second = attach(dir)

    assert %{"err" => %{"code" => "busy"}} = read(second)
  end

  test "a shell that went away no longer receives requests, and another may attach", %{
    runtime_dir: dir
  } do
    first = attach(dir)
    assert %{"ok" => %{}} = read(first)
    :gen_tcp.close(first)
    Poll.until("the shell to be detached", fn -> not Shell.attached?() end)

    assert {:error, :no_shell} = Shell.request(%{event: "restart"})
    second = attach(dir)
    assert %{"ok" => %{}} = read(second)
  end

  test "with a launch token, a shell that doesn't present it is refused", %{runtime_dir: dir} do
    System.put_env("AKSHUALLY_TOKEN", "secret")
    on_exit(fn -> System.delete_env("AKSHUALLY_TOKEN") end)

    refused = attach(dir, %{token: "guess"})
    assert %{"err" => %{"code" => "forbidden"}} = read(refused)

    accepted = attach(dir, %{token: "secret"})
    assert %{"ok" => %{}} = read(accepted)
  end

  describe "what the shell and `akshually update` report" do
    setup do
      reset_updates!()
    end

    test "update_available puts the Release in the notice", %{runtime_dir: dir} do
      assert %{"ok" => %{}} = call(dir, %{v: @version, op: "update_available", version: "0.2.0"})

      assert %{version: "0.2.0", stage: :available} = Akshually.Updates.notice()
    end

    test "update_failed puts the reason in the notice", %{runtime_dir: dir} do
      call(dir, %{v: @version, op: "update_available", version: "0.2.0"})

      assert %{"ok" => %{}} =
               call(dir, %{v: @version, op: "update_failed", message: "no write access"})

      assert %{stage: :failed, error: "no write access"} = Akshually.Updates.notice()
    end

    test "update_installed, as the old CLI sends it, makes the notice offer Restart", %{
      runtime_dir: dir
    } do
      assert %{"ok" => %{}} = call(dir, %{v: @version, op: "update_installed", version: "0.2.0"})

      assert %{version: "0.2.0", stage: :installed} = Akshually.Updates.notice()
    end

    test "a report without its version is a bad request", %{runtime_dir: dir} do
      assert %{"err" => %{"code" => "bad_request"}} =
               call(dir, %{v: @version, op: "update_available"})
    end
  end

  test "an attached shell is not sent what was requested before it attached", %{runtime_dir: dir} do
    {:error, :no_shell} = Shell.request(%{event: "restart"})
    sock = attach(dir)
    assert %{"ok" => %{}} = read(sock)

    assert {:error, :timeout} = :gen_tcp.recv(sock, 0, @silence)
  end
end
