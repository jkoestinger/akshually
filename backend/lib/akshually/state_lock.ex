defmodule Akshually.StateLock do
  @moduledoc """
  One backend per state directory. The CLI's socket tells whether another backend serves a
  runtime directory, but two backends given different runtime directories would still share
  `akshually.db`, so the state directory itself is locked, before storage migrates anything.

  The lock is a file holding the OS pid of the backend that took it. It is stale, and taken
  over, when that process is gone. (The old app's `app.lock` is not used: it belongs to the
  old app's files, which the backend never touches.)
  """

  use Boundary, top_level?: true, deps: [], exports: []

  @lock_file "akshually.lock"

  @doc """
  Takes the lock on `state_dir`, or `{:error, {:already_running, state_dir}}` when a backend
  that is alive holds it. Never blocks.
  """
  @spec acquire(Path.t()) :: :ok | {:error, {:already_running, Path.t()} | File.posix()}
  def acquire(state_dir), do: acquire(state_dir, _retries = 1)

  defp acquire(state_dir, retries) do
    path = lock_path(state_dir)

    case File.open(path, [:write, :exclusive]) do
      {:ok, file} ->
        IO.write(file, "#{System.pid()}\n")
        File.close(file)

      {:error, :eexist} ->
        if alive?(path) or retries == 0 do
          {:error, {:already_running, state_dir}}
        else
          File.rm(path)
          acquire(state_dir, retries - 1)
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc "Gives the lock on `state_dir` back, if this backend holds it."
  @spec release(Path.t()) :: :ok
  def release(state_dir) do
    path = lock_path(state_dir)
    if holder(path) == System.pid(), do: File.rm(path)
    :ok
  end

  defp lock_path(state_dir), do: Path.join(state_dir, @lock_file)

  defp holder(path) do
    case File.read(path) do
      {:ok, content} -> String.trim(content)
      {:error, _gone} -> nil
    end
  end

  # A pid that can't be read counts as a holder that is gone: nothing is held by it.
  defp alive?(path) do
    case holder(path) do
      pid when is_binary(pid) and pid != "" ->
        match?({_output, 0}, System.cmd("kill", ["-0", pid], stderr_to_stdout: true))

      _unreadable ->
        false
    end
  end
end
