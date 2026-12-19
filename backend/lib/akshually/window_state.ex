defmodule Akshually.WindowState do
  @moduledoc """
  What the Window remembers between one page and the next, which a LiveView can't: which Sessions
  need the human's attention, and whether the sidebar is collapsed.

  A Session needs attention when its Turn becomes the human's while the Window shows another
  Session (or none); opening it clears that. It follows Sessions through the `"session:changed"`
  topic, so a change is seen whether or not a page is open, and tells the pages with an
  `"attention"` broadcast. State lives in memory: a restart forgets it, as it forgets what the
  Window shows.
  """

  use GenServer

  use Boundary,
    top_level?: true,
    deps: [
      Akshually.PubSub,
      Akshually.Reviewing
    ],
    exports: []

  alias Akshually.PubSub
  alias Akshually.Reviewing

  @topic "attention"

  @doc "The topic a page subscribes to for changes to the attention marks and the sidebar."
  @spec topic() :: String.t()
  def topic, do: @topic

  @doc false
  @spec start_link(term()) :: GenServer.on_start()
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "The ids of the Sessions that need the human's attention."
  @spec marked() :: MapSet.t(String.t())
  def marked, do: GenServer.call(__MODULE__, :marked)

  @doc "Whether the sidebar is collapsed."
  @spec collapsed?() :: boolean()
  def collapsed?, do: GenServer.call(__MODULE__, :collapsed?)

  @doc "Collapses the sidebar, or expands it."
  @spec toggle_sidebar() :: :ok
  def toggle_sidebar, do: GenServer.call(__MODULE__, :toggle_sidebar)

  @doc """
  The page `pid` shows the Session `id` until it exits: that Session no longer needs attention,
  and doesn't get it while it is shown.
  """
  @spec display(pid(), String.t()) :: :ok
  def display(pid, id), do: GenServer.call(__MODULE__, {:display, pid, id})

  @impl true
  def init(_opts) do
    PubSub.subscribe("session:changed")

    {:ok, %{turns: %{}, marked: MapSet.new(), displayed: %{}, collapsed: false},
     {:continue, :load}}
  end

  @impl true
  def handle_continue(:load, state),
    do: {:noreply, %{state | turns: Reviewing.turns_snapshot(Reviewing.list_sessions!())}}

  @impl true
  def handle_call(:marked, _from, state), do: {:reply, state.marked, state}
  def handle_call(:collapsed?, _from, state), do: {:reply, state.collapsed, state}

  def handle_call(:toggle_sidebar, _from, state) do
    announce()
    {:reply, :ok, %{state | collapsed: not state.collapsed}}
  end

  def handle_call({:display, pid, id}, _from, state) do
    Process.monitor(pid)
    state = %{state | displayed: Map.put(state.displayed, pid, id)}

    if id in state.marked, do: announce()
    {:reply, :ok, %{state | marked: MapSet.delete(state.marked, id)}}
  end

  @impl true
  def handle_info(%Phoenix.Socket.Broadcast{topic: "session:changed"}, state) do
    sessions = Reviewing.list_sessions!()
    shown = state.displayed |> Map.values() |> MapSet.new()
    open = Enum.filter(sessions, &(Reviewing.outcome(&1) == nil))
    flipped = sessions |> Reviewing.flipped_to_human(state.turns) |> MapSet.new(& &1.id)

    # Only a Session that is open and waits on the human can need attention; one that just
    # started waiting needs it unless it is shown.
    marked =
      for session <- open,
          session.turn == :human,
          session.id not in shown,
          session.id in flipped or session.id in state.marked,
          into: MapSet.new(),
          do: session.id

    if marked != state.marked, do: announce()
    {:noreply, %{state | turns: Reviewing.turns_snapshot(sessions), marked: marked}}
  end

  def handle_info({:DOWN, _ref, :process, pid, _reason}, state),
    do: {:noreply, %{state | displayed: Map.delete(state.displayed, pid)}}

  defp announce, do: PubSub.broadcast(@topic, "changed", %{})
end
