defmodule Akshually.E2E do
  @moduledoc """
  What the end-to-end tests need: the real `akshually` binary, built by cargo, and for the
  launched app the backend's release, built by `mix release`.

  `AKSHUALLY_BIN` and `AKSHUALLY_RELEASE` name ones that are built already (CI builds them
  once); without them the helpers build them, which takes a while the first time.
  """

  use Boundary, top_level?: true, check: [in: false, out: false]

  @doc "The `akshually` binary: `AKSHUALLY_BIN`, else a debug build of this checkout's."
  @spec binary!() :: Path.t()
  def binary! do
    once(:binary, fn ->
      case System.get_env("AKSHUALLY_BIN") do
        nil -> build_binary!()
        path -> (File.regular?(path) && path) || raise "AKSHUALLY_BIN=#{path} is not a file"
      end
    end)
  end

  # Resolved once per run: every `cli/3` call asks for the binary, and a build each time waits
  # on cargo's lock. The first caller builds and tests running in parallel wait for it.
  defp once(key, resolve) do
    key = {__MODULE__, key}

    :global.trans({key, self()}, fn ->
      case :persistent_term.get(key, nil) do
        nil -> tap(resolve.(), &:persistent_term.put(key, &1))
        resolved -> resolved
      end
    end)
  end

  defp build_binary! do
    root = Path.expand("..", File.cwd!())

    {out, status} =
      System.cmd("cargo", ["build", "--quiet", "-p", "akshually"],
        cd: root,
        stderr_to_stdout: true
      )

    if status != 0, do: raise("can't build the akshually binary:\n#{out}")

    Path.join([
      System.get_env("CARGO_TARGET_DIR") || Path.join(root, "target"),
      "debug",
      "akshually"
    ])
  end

  @doc "The backend's release directory: `AKSHUALLY_RELEASE`, else a `mix release` of this checkout's."
  @spec release!() :: Path.t()
  def release! do
    once(:release, fn ->
      case System.get_env("AKSHUALLY_RELEASE") do
        nil ->
          build_release!()

        dir ->
          (File.regular?(Path.join(dir, "bin/akshually")) && dir) ||
            raise "AKSHUALLY_RELEASE=#{dir} has no bin/akshually"
      end
    end)
  end

  defp build_release! do
    dir = Path.join(File.cwd!(), "_build/e2e_release")

    {out, status} =
      System.cmd("mix", ["release", "--overwrite", "--path", dir],
        env: [{"MIX_ENV", "prod"}],
        stderr_to_stdout: true
      )

    if status != 0, do: raise("can't build the backend's release:\n#{out}")
    dir
  end

  @doc "Environment pointing the CLI at `dir` without launching a separate app process."
  @spec no_launch_env(Path.t()) :: [{String.t(), String.t()}]
  def no_launch_env(dir) do
    [
      {"AKSHUALLY_STATE_DIR", dir},
      {"AKSHUALLY_RUNTIME_DIR", dir},
      {"AKSHUALLY_NO_LAUNCH", "1"}
    ]
  end

  @doc """
  Runs `akshually args` in `cwd`, as an agent would, and returns `{stdout_and_stderr, exit_status}`.

  `env` is added to the environment: tests name their own state and runtime directories, so
  the user's are never touched.
  """
  @spec cli(Path.t(), [String.t()], [{String.t(), String.t()}]) :: {String.t(), non_neg_integer()}
  def cli(cwd, args, env) do
    System.cmd(binary!(), args, cd: cwd, env: env, stderr_to_stdout: true)
  end

  @doc "Like `cli/3`, with `input` on the command's standard input."
  @spec cli(Path.t(), [String.t()], [{String.t(), String.t()}], String.t()) ::
          {String.t(), non_neg_integer()}
  def cli(cwd, args, env, input) do
    System.cmd(
      "sh",
      ["-c", ~s(printf '%s' "$AKSHUALLY_TEST_INPUT" | exec "$0" "$@"), binary!() | args],
      cd: cwd,
      env: [{"AKSHUALLY_TEST_INPUT", input} | env],
      stderr_to_stdout: true
    )
  end
end
