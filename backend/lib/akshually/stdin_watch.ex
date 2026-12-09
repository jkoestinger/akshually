defmodule Akshually.StdinWatch do
  @moduledoc """
  Stops the backend when its stdin closes.

  The Tauri shell starts the backend with a pipe on its stdin and keeps the write end. The shell
  closing it, because the Window closed or because the shell died by any means, is how the backend
  learns it has no Window left, so none is left behind. A normal `halt` follows, which frees the
  port and the socket.

  Only runs when `AKSHUALLY_EXIT_ON_STDIN_EOF` is set: run by hand or headless, stdin may be a
  terminal, or closed from the start.
  """

  use GenServer

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)

  @doc "Whether the environment asks for it."
  @spec enabled?() :: boolean()
  def enabled?, do: System.get_env("AKSHUALLY_EXIT_ON_STDIN_EOF") not in [nil, "", "0"]

  @impl GenServer
  def init(opts) do
    stop = Keyword.get(opts, :stop, &System.stop/0)
    # File descriptor 0, read only; nothing is written to the pipe.
    port = Port.open({:fd, 0, 1}, [:binary, :eof])
    {:ok, %{port: port, stop: stop}}
  end

  @impl GenServer
  def handle_info({port, :eof}, %{port: port} = state) do
    state.stop.()
    {:noreply, state}
  end

  # What the shell writes to stdin, if anything, means nothing.
  def handle_info({port, {:data, _}}, %{port: port} = state), do: {:noreply, state}
end
