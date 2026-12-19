defmodule Akshually.Updates do
  @moduledoc """
  The update notice (ADR 0003): a newer Release on offer, how far installing it has got, and
  what the human may do next.

  The shell looks for a Release at launch and daily and reports what it found
  (`available/1`); the Window's notice asks it to install (`install/0`) and to restart
  (`restart/0`) through `Akshually.Shell`; the shell reports how the install went
  (`installed/1`, `failed/1`). `akshually update` reports `installed/1` too, from a terminal.

  The state lives in memory: a dismissal lasts until the next launch, which checks again. The
  Window hears changes on `topic/0`.
  """

  use GenServer

  use Boundary,
    top_level?: true,
    deps: [
      Akshually.PubSub,
      Akshually.Reviewing,
      Akshually.Shell
    ],
    exports: []

  alias Akshually.PubSub
  alias Akshually.Reviewing
  alias Akshually.Shell

  @topic "update"

  @typedoc "What the Window's notice shows."
  @type notice :: %{
          version: String.t(),
          stage: :available | :installing | :installed | :failed,
          error: String.t() | nil,
          waiting: [String.t()],
          shell?: boolean()
        }

  @doc "The topic a page subscribes to for changes to the notice."
  @spec topic() :: String.t()
  def topic, do: @topic

  @doc false
  @spec start_link(term()) :: GenServer.on_start()
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "The notice to show, or `nil` when there is no newer Release or the human dismissed it."
  @spec notice() :: notice() | nil
  def notice, do: GenServer.call(__MODULE__, :notice)

  @doc """
  The shell found the Release `version` newer than this install. An Update installing or
  installed, the same Release already on offer (even failed or dismissed) stays as it is.
  """
  @spec available(String.t()) :: :ok
  def available(version), do: GenServer.call(__MODULE__, {:available, version})

  @doc "Human: asks the shell to install the Release on offer."
  @spec install() :: :ok | {:error, :no_shell | :nothing_to_install}
  def install, do: GenServer.call(__MODULE__, :install)

  @doc """
  `version` is installed over this app's install, by the shell or by `akshually update`: the
  notice offers Restart, even if the human dismissed it before.
  """
  @spec installed(String.t()) :: :ok
  def installed(version), do: GenServer.call(__MODULE__, {:installed, version})

  @doc "Installing failed, for this reason: the notice says so and offers Update again."
  @spec failed(String.t()) :: :ok
  def failed(message), do: GenServer.call(__MODULE__, {:failed, message})

  @doc """
  Human: asks the shell to restart the app into the installed Update. Agents' waiting `review`
  calls end (the notice names them first); Sessions come back from disk.
  """
  @spec restart() :: :ok | {:error, :no_shell}
  def restart, do: Shell.request(%{event: "restart"})

  @doc "Human: hides the notice until the next launch."
  @spec dismiss() :: :ok
  def dismiss, do: GenServer.call(__MODULE__, :dismiss)

  @impl true
  def init(opts), do: {:ok, %{offer: nil, dismissed: false, waiters: Keyword.get(opts, :waiters)}}

  @impl true
  def handle_call(:notice, _from, %{offer: nil} = state), do: {:reply, nil, state}
  def handle_call(:notice, _from, %{dismissed: true} = state), do: {:reply, nil, state}
  def handle_call(:notice, _from, state), do: {:reply, to_notice(state), state}

  def handle_call({:available, version}, _from, state) do
    case state.offer do
      %{version: ^version} -> {:reply, :ok, state}
      %{stage: stage} when stage in [:installing, :installed] -> {:reply, :ok, state}
      _other -> {:reply, :ok, change(%{state | offer: offer(version, :available)})}
    end
  end

  def handle_call(:install, _from, %{offer: %{stage: stage} = offer} = state)
      when stage in [:available, :failed] do
    case Shell.request(%{event: "install"}) do
      :ok -> {:reply, :ok, change(%{state | offer: %{offer | stage: :installing, error: nil}})}
      {:error, :no_shell} = error -> {:reply, error, state}
    end
  end

  def handle_call(:install, _from, state), do: {:reply, {:error, :nothing_to_install}, state}

  def handle_call({:installed, version}, _from, state),
    do: {:reply, :ok, change(%{state | offer: offer(version, :installed), dismissed: false})}

  def handle_call({:failed, message}, _from, %{offer: offer} = state) when offer != nil,
    do: {:reply, :ok, change(%{state | offer: %{offer | stage: :failed, error: message}})}

  def handle_call({:failed, _message}, _from, state), do: {:reply, :ok, state}

  def handle_call(:dismiss, _from, state), do: {:reply, :ok, change(%{state | dismissed: true})}

  defp offer(version, stage), do: %{version: version, stage: stage, error: nil}

  defp change(state) do
    PubSub.broadcast(@topic, "changed", %{})
    state
  end

  defp to_notice(%{offer: offer, waiters: waiters}) do
    Map.merge(offer, %{waiting: waiting(waiters), shell?: Shell.attached?()})
  end

  # The Sessions whose agent has a `review` call open, which a restart ends.
  defp waiting(nil), do: []

  defp waiting(registry) do
    if Process.whereis(registry) do
      registry
      |> Registry.select([{{:"$1", :_, :_}, [], [:"$1"]}])
      |> Enum.flat_map(&title/1)
      |> Enum.sort()
    else
      []
    end
  end

  defp title(session_id) do
    case Reviewing.get_session(session_id) do
      {:ok, session} -> ["#{session.branch} (#{Path.basename(session.repo)})"]
      {:error, _gone} -> []
    end
  end
end
