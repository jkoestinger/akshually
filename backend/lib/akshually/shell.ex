defmodule Akshually.Shell do
  @moduledoc """
  The backend's hold on the Tauri shell, which does what only the desktop can: show a desktop
  notification, install an Update, restart the app. The shell attaches over the socket (see
  `Akshually.Socket.ShellLink`), and what the backend asks of it goes down that connection.

  At most one shell is attached. A backend started headless has none, so asking fails with
  `{:error, :no_shell}` and the caller says so; nothing is kept for a shell that attaches later.
  """

  use GenServer

  use Boundary, top_level?: true, deps: [], exports: []

  @doc false
  @spec start_link(term()) :: GenServer.on_start()
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc """
  Attaches the shell served by `pid`, which gets `{:shell_request, map}` for each request until
  it exits. Refused with `{:error, :busy}` while another shell is attached.
  """
  @spec attach(pid()) :: :ok | {:error, :busy}
  def attach(pid), do: GenServer.call(__MODULE__, {:attach, pid})

  @doc "Whether a shell is attached."
  @spec attached?() :: boolean()
  def attached?, do: GenServer.call(__MODULE__, :attached?)

  @doc """
  Asks the attached shell for something: a map with an `:event` (`"notify"`, `"install"`, `"show"` or
  `"restart"`) and its fields.
  """
  @spec request(map()) :: :ok | {:error, :no_shell}
  def request(request), do: GenServer.call(__MODULE__, {:request, request})

  @impl true
  def init(_opts), do: {:ok, nil}

  @impl true
  def handle_call({:attach, pid}, _from, nil) do
    {:reply, :ok, {pid, Process.monitor(pid)}}
  end

  def handle_call({:attach, _pid}, _from, shell), do: {:reply, {:error, :busy}, shell}
  def handle_call(:attached?, _from, shell), do: {:reply, shell != nil, shell}
  def handle_call({:request, _request}, _from, nil), do: {:reply, {:error, :no_shell}, nil}

  def handle_call({:request, request}, _from, {pid, _ref} = shell) do
    send(pid, {:shell_request, request})
    {:reply, :ok, shell}
  end

  @impl true
  def handle_info({:DOWN, ref, :process, _pid, _reason}, {_pid2, ref}), do: {:noreply, nil}
  def handle_info(_message, shell), do: {:noreply, shell}
end
