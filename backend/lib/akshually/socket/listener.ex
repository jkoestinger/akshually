defmodule Akshually.Socket.Listener do
  @moduledoc """
  Binds the CLI's socket and hands each connection to a process of its own.

  The socket is the one place that tells whether another backend serves this state: a
  socket file that answers means one does, and this one refuses to start. A file nobody
  answers on is left over from a crash, and is replaced. (The old app's `app.lock` is not
  used: it belongs to the old app's files, which the backend never touches.)

  Options: `:runtime_dir` (required), `:name` (the process's name, for tests that start
  two), `:connections` (the `Task.Supervisor` serving connections).
  """

  use GenServer

  require Logger

  alias Akshually.Socket.Connection

  # `accept` fails with `emfile` when the process is out of file descriptors, which clears
  # once other connections close. A pause keeps the loop from spinning meanwhile.
  @accept_retry_delay 100
  # Pending connections the kernel queues while the acceptor is busy.
  @backlog 128

  @doc "Starts the listener, or fails with `{:already_running, path}`."
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts),
    do: GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))

  @impl GenServer
  def init(opts) do
    # Cleans up the socket file when stopped.
    Process.flag(:trap_exit, true)
    runtime_dir = Akshually.StateDir.ensure!(Keyword.fetch!(opts, :runtime_dir))
    path = Akshually.RuntimeDir.socket_path(runtime_dir)
    connections = Keyword.get(opts, :connections, Akshually.Socket.Connections)

    with :ok <- claim(path), {:ok, listen} <- listen(path) do
      {:ok, _acceptor} = Task.start_link(fn -> accept_loop(listen, connections) end)
      {:ok, %{listen: listen, path: path}}
    else
      {:error, reason} -> {:stop, reason}
    end
  end

  @impl GenServer
  def handle_info({:EXIT, _pid, reason}, state), do: {:stop, reason, state}

  @impl GenServer
  def terminate(_reason, %{listen: listen, path: path}) do
    :gen_tcp.close(listen)
    File.rm(path)
  end

  # A file that answers is another backend; one that doesn't is stale.
  defp claim(path) do
    case File.exists?(path) do
      false ->
        :ok

      true ->
        case :gen_tcp.connect(
               {:local, String.to_charlist(path)},
               0,
               [:binary, active: false],
               1_000
             ) do
          {:ok, other} ->
            :gen_tcp.close(other)
            {:error, {:already_running, path}}

          {:error, _refused} ->
            File.rm(path)
        end
    end
  end

  defp listen(path) do
    options = [
      :binary,
      packet: :raw,
      active: false,
      backlog: @backlog,
      ifaddr: {:local, String.to_charlist(path)}
    ]

    case :gen_tcp.listen(0, options) do
      {:ok, listen} -> {:ok, listen}
      {:error, reason} -> {:error, {:cannot_listen, path, :file.format_error(reason)}}
    end
  end

  defp accept_loop(listen, connections) do
    case :gen_tcp.accept(listen) do
      {:ok, socket} ->
        hand_over(socket, connections)
        accept_loop(listen, connections)

      {:error, :closed} ->
        :ok

      {:error, reason} ->
        # Best-effort: stopping here would cut every agent off until the app restarts.
        Logger.warning("can't accept a CLI connection, trying again: #{inspect(reason)}")
        Process.sleep(@accept_retry_delay)
        accept_loop(listen, connections)
    end
  end

  # The accepted socket belongs to this process until the one that serves it takes it over.
  defp hand_over(socket, connections) do
    {:ok, pid} =
      Task.Supervisor.start_child(connections, fn ->
        receive do
          {:serve, ^socket} -> Connection.serve(socket)
        end
      end)

    :ok = :gen_tcp.controlling_process(socket, pid)
    send(pid, {:serve, socket})
  end
end
