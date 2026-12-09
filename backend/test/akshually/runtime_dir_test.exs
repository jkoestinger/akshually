defmodule Akshually.RuntimeDirTest do
  use ExUnit.Case, async: true

  alias Akshually.RuntimeDir

  @linux {:unix, :linux}
  @macos {:unix, :darwin}

  test "AKSHUALLY_RUNTIME_DIR wins" do
    env = %{
      "AKSHUALLY_RUNTIME_DIR" => "/run/mine",
      "AKSHUALLY_STATE_DIR" => "/state",
      "XDG_RUNTIME_DIR" => "/run/user/1"
    }

    assert RuntimeDir.resolve(env, @linux, "/state") == "/run/mine"
  end

  test "overriding only the state directory puts the socket there too" do
    env = %{"AKSHUALLY_STATE_DIR" => "/state", "XDG_RUNTIME_DIR" => "/run/user/1"}

    assert RuntimeDir.resolve(env, @linux, "/state") == "/state"
  end

  test "on Linux it is akshually under XDG_RUNTIME_DIR" do
    assert RuntimeDir.resolve(
             %{"XDG_RUNTIME_DIR" => "/run/user/1"},
             @linux,
             "/home/u/.local/state/akshually"
           ) ==
             "/run/user/1/akshually"
  end

  test "a relative XDG_RUNTIME_DIR is ignored" do
    assert RuntimeDir.resolve(%{"XDG_RUNTIME_DIR" => "run"}, @linux, "/state") == "/state"
  end

  test "macOS has no runtime directory, so the socket is in the state directory" do
    assert RuntimeDir.resolve(%{"XDG_RUNTIME_DIR" => "/run/user/1"}, @macos, "/state") == "/state"
  end

  test "a run with its own state directory (dev, test) keeps its socket there, not in the user's runtime directory" do
    assert RuntimeDir.path() == Akshually.StateDir.path()
  end

  test "the socket is akshually.sock inside it" do
    assert RuntimeDir.socket_path("/run/mine") == "/run/mine/akshually.sock"
  end
end
