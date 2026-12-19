defmodule Akshually.RuntimeDir do
  @moduledoc """
  Where the CLI's socket lives, by the rule the CLI (`Paths::from_env` in the Rust client)
  follows, since the two must agree on it: `AKSHUALLY_RUNTIME_DIR` if set; else the state
  directory when only `AKSHUALLY_STATE_DIR` is set; else `akshually` under
  `XDG_RUNTIME_DIR` on Linux; else the state directory (macOS has no runtime directory).
  """

  use Boundary, top_level?: true, deps: [Akshually.StateDir], exports: []

  alias Akshually.StateDir

  @socket_file "akshually.sock"

  @doc """
  The runtime directory for this run. The `:runtime_dir` application setting wins, then the
  `:state_dir` one (as a state override moves the socket too), so that dev and test runs
  never listen where the user's installed app does.
  """
  @spec path() :: Path.t()
  def path do
    Application.get_env(:akshually, :runtime_dir) || Application.get_env(:akshually, :state_dir) ||
      resolve(System.get_env(), :os.type(), StateDir.path())
  end

  @doc "The socket the CLI connects to."
  @spec socket_path() :: Path.t()
  def socket_path, do: socket_path(path())

  @doc "The socket inside `runtime_dir`."
  @spec socket_path(Path.t()) :: Path.t()
  def socket_path(runtime_dir), do: Path.join(runtime_dir, @socket_file)

  @doc """
  Resolves the runtime directory from an environment map, an `:os.type/0` value and the
  state directory. An empty variable counts as unset.
  """
  @spec resolve(%{optional(String.t()) => String.t()}, {atom(), atom()}, Path.t()) :: Path.t()
  def resolve(env, os, state_dir) do
    cond do
      dir = present(env, "AKSHUALLY_RUNTIME_DIR") -> dir
      present(env, "AKSHUALLY_STATE_DIR") -> state_dir
      dir = linux_runtime_dir(env, os) -> Path.join(dir, "akshually")
      true -> state_dir
    end
  end

  # The XDG spec says a relative path is invalid and must be ignored.
  defp linux_runtime_dir(_env, {_, :darwin}), do: nil
  defp linux_runtime_dir(env, _linux), do: absolute(present(env, "XDG_RUNTIME_DIR"))

  defp absolute(nil), do: nil
  defp absolute(path), do: if(Path.type(path) == :absolute, do: path)

  defp present(env, key) do
    case Map.get(env, key) do
      "" -> nil
      value -> value
    end
  end
end
