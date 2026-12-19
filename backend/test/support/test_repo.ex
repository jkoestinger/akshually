defmodule Akshually.TestRepo do
  @moduledoc """
  Throwaway git repositories for tests: real `git` in a temp directory, never the user's
  own repositories or configuration.
  """

  use Boundary, top_level?: true, check: [in: false, out: false]

  # Unix socket paths are limited to about 104 bytes on macOS, so a test that serves a
  # socket must not build it under a long path such as `@tag :tmp_dir`'s.
  @doc "A fresh, empty directory with a short path, removed when the test ends."
  @spec dir!() :: Path.t()
  def dir! do
    dir = Path.join(System.tmp_dir!(), "ak-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    ExUnit.Callbacks.on_exit(fn -> File.rm_rf!(dir) end)
    dir
  end

  @doc """
  A repository on `main` with one commit, a `README.md` that says `hello`.
  Returns its path as `git rev-parse --show-toplevel` prints it (symlinks resolved).
  """
  @spec init!() :: Path.t()
  def init! do
    dir = dir!()
    git!(dir, ["init", "-q", "-b", "main"])
    git!(dir, ["config", "user.email", "test@example.com"])
    git!(dir, ["config", "user.name", "Test"])
    write!(dir, "README.md", "hello\n")
    commit!(dir, "first")
    dir |> git!(["rev-parse", "--show-toplevel"]) |> String.trim()
  end

  @doc "Writes `content` to `path` inside `repo`, creating directories."
  @spec write!(Path.t(), Path.t(), String.t()) :: :ok
  def write!(repo, path, content) do
    full = Path.join(repo, path)
    File.mkdir_p!(Path.dirname(full))
    File.write!(full, content)
  end

  @doc "Stages everything and commits it."
  @spec commit!(Path.t(), String.t()) :: :ok
  def commit!(repo, message) do
    git!(repo, ["add", "--all"])
    git!(repo, ["commit", "-q", "-m", message])
    :ok
  end

  @doc "Runs `git args` in `repo` and returns its output; fails the test when git does."
  @spec git!(Path.t(), [String.t()]) :: String.t()
  def git!(repo, args) do
    {out, 0} = System.cmd("git", args, cd: repo, stderr_to_stdout: true)
    out
  end
end
