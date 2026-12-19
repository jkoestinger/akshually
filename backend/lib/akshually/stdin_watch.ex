defmodule Akshually.StdinWatch do
  @moduledoc """
  Stops the backend when its stdin closes.

  The Tauri shell starts the backend with a pipe on its stdin and keeps the write end. The shell
  closing it, because the Window closed or because the shell died by any means, is how the backend
  learns it has no Window left, so none is left behind. A normal `halt` follows, which frees the
  port and the socket.

  The stop waits for the VM to finish booting. The shell may close the pipe the moment the port
  answers, while the boot is not over; `System.stop/0` then takes the VM down without stopping
  the application, so the socket file is left behind. The VM boots in `{:starting, :started}`,
  and only the orderly stop of `{:started, :started}` runs the Listener's cleanup.

  Only runs when `AKSHUALLY_EXIT_ON_STDIN_EOF` is set: run by hand or headless, stdin may be a
  terminal, or closed from the start.
  """

  use GenServer

  use Boundary, top_level?: true, deps: [], exports: []

  # How often to ask again whether the VM has finished booting.
  @boot_poll 10

  @doc """
  Starts the watcher. Options (for tests): `:stop`, what to call when stdin closes, and
  `:booted?`, whether the VM has finished booting.
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)

  @doc "Whether the environment asks for it."
  @spec enabled?() :: boolean()
  def enabled?, do: System.get_env("AKSHUALLY_EXIT_ON_STDIN_EOF") not in [nil, "", "0"]

  @impl GenServer
  def init(opts) do
    # File descriptor 0, read only; nothing is written to the pipe.
    port = Port.open({:fd, 0, 1}, [:binary, :eof])

    {:ok,
     %{
       port: port,
       stop: Keyword.get(opts, :stop, &System.stop/0),
       booted?: Keyword.get(opts, :booted?, &booted?/0)
     }}
  end

  @impl GenServer
  def handle_info({port, :eof}, %{port: port} = state), do: {:noreply, stop_when_booted(state)}
  def handle_info(:stop_when_booted, state), do: {:noreply, stop_when_booted(state)}

  # What the shell writes to stdin, if anything, means nothing.
  def handle_info({port, {:data, _}}, %{port: port} = state), do: {:noreply, state}

  defp stop_when_booted(state) do
    if state.booted?.(),
      do: state.stop.(),
      else: Process.send_after(self(), :stop_when_booted, @boot_poll)

    state
  end

  defp booted?, do: :init.get_status() == {:started, :started}
end
