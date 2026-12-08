defmodule Akshually.StateDir do
  @moduledoc """
  Where Akshually keeps its files on disk.

  The rule is the one the Rust app follows: `AKSHUALLY_STATE_DIR` if set, else the
  platform's state directory plus `akshually`. The old app's files live in the same
  directory (`sessions/`, `session-bases.json`, `inbox.json`, `diff-layout.json`,
  `app.lock`, `app.log`). The backend never reads or changes them; it only adds its own
  (`akshually.db` and `install-secret`).
  """

  @env_var "AKSHUALLY_STATE_DIR"

  @doc """
  The state directory for this run.

  The `:state_dir` application setting wins over everything, so that dev and test runs
  never reach for the user's real directory. Releases never set it.
  """
  @spec path() :: Path.t()
  def path do
    Application.get_env(:akshually, :state_dir) || resolve(System.get_env(), :os.type())
  end

  @doc """
  Resolves the state directory from an environment map and an `:os.type/0` value.

  An empty variable counts as unset, as it does for the Rust app.
  """
  @spec resolve(%{optional(String.t()) => String.t()}, {atom(), atom()}) :: Path.t()
  def resolve(env, os) do
    case present(env, @env_var) do
      nil -> platform_dir(env, os)
      dir -> dir
    end
  end

  @doc """
  Creates `dir` and its parents when missing and returns it.

  A directory this call creates is private to the user, since it will hold the Reviews'
  database and the install secret. One that already exists keeps its permissions.
  """
  @spec ensure!(Path.t()) :: Path.t()
  def ensure!(dir) do
    unless File.dir?(dir) do
      File.mkdir_p!(dir)
      File.chmod!(dir, 0o700)
    end

    dir
  end

  defp platform_dir(env, {_, :darwin}) do
    Path.join([home(env), "Library", "Application Support", "akshually"])
  end

  defp platform_dir(env, _linux) do
    base = absolute(env, "XDG_STATE_HOME") || Path.join([home(env), ".local", "state"])
    Path.join(base, "akshually")
  end

  defp home(env) do
    present(env, "HOME") ||
      raise "can't find the state directory: set AKSHUALLY_STATE_DIR or HOME"
  end

  # The XDG spec says a relative path is invalid and must be ignored, as the Rust app does.
  defp absolute(env, key) do
    value = present(env, key)
    if value && Path.type(value) == :absolute, do: value
  end

  defp present(env, key) do
    case Map.get(env, key) do
      nil -> nil
      "" -> nil
      value -> value
    end
  end
end
