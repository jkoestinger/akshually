defmodule Akshually.StateDirTest do
  use ExUnit.Case, async: true

  alias Akshually.StateDir

  test "AKSHUALLY_STATE_DIR wins over the platform's directory" do
    env = %{"AKSHUALLY_STATE_DIR" => "/somewhere/else", "HOME" => "/home/ann"}

    assert StateDir.resolve(env, {:unix, :linux}) == "/somewhere/else"
  end

  test "Linux keeps state under XDG_STATE_HOME" do
    env = %{"XDG_STATE_HOME" => "/xdg/state", "HOME" => "/home/ann"}

    assert StateDir.resolve(env, {:unix, :linux}) == "/xdg/state/akshually"
  end

  test "Linux falls back to ~/.local/state without XDG_STATE_HOME" do
    assert StateDir.resolve(%{"HOME" => "/home/ann"}, {:unix, :linux}) ==
             "/home/ann/.local/state/akshually"
  end

  test "an empty XDG_STATE_HOME counts as unset" do
    env = %{"XDG_STATE_HOME" => "", "HOME" => "/home/ann"}

    assert StateDir.resolve(env, {:unix, :linux}) == "/home/ann/.local/state/akshually"
  end

  test "a relative XDG_STATE_HOME is ignored" do
    env = %{"XDG_STATE_HOME" => "state", "HOME" => "/home/ann"}

    assert StateDir.resolve(env, {:unix, :linux}) == "/home/ann/.local/state/akshually"
  end

  test "without HOME the state directory is under the temp directory, as in the Rust app" do
    assert StateDir.resolve(%{}, {:unix, :linux}) == "/tmp/akshually"
    assert StateDir.resolve(%{"TMPDIR" => "/var/tmp"}, {:unix, :darwin}) == "/var/tmp/akshually"
  end

  test "macOS keeps state under Application Support" do
    env = %{"XDG_STATE_HOME" => "/ignored", "HOME" => "/Users/ann"}

    assert StateDir.resolve(env, {:unix, :darwin}) ==
             "/Users/ann/Library/Application Support/akshually"
  end

  @tag :tmp_dir
  test "ensure! creates a missing directory, nested, and leaves it private", %{tmp_dir: tmp} do
    dir = Path.join([tmp, "a", "b"])

    assert StateDir.ensure!(dir) == dir
    assert File.dir?(dir)
    assert Bitwise.band(File.stat!(dir).mode, 0o077) == 0
  end
end
