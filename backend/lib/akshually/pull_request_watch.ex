defmodule Akshually.PullRequestWatch do
  @moduledoc """
  Looks at every open Pull Request Session on its Forge, from the backend: a Session needs
  no Window open on it to know that its Pull Request received a push, or was merged or closed.

  A Session is checked at once when it is first seen, and then every `:poll_ms` (60 seconds).
  Each check is conditional, so one that finds nothing new costs the Forge no rate limit. What
  it finds is said to the Window on the Session's topic (`"session:<id>"`, event
  `"pull_request"`, with `pushed?` and `state`), and kept for a Window that opens later
  (`status/2`). Nothing is replaced under the human: the Window offers a reload.

  A reload of the Pull Request (the Session's `"changeset"` event) withdraws the offer at once
  and asks again, since the Session is pinned to the new head.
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
  alias Akshually.Reviewing.Session

  @default_poll_ms 60_000

  @typedoc "What the Forge last said of a Pull Request, as far as the Window needs it."
  @type status :: %{pushed?: boolean(), state: :open | :merged | :closed}

  @doc """
  Starts the watch. Options: `:name` (the process's name, for tests that start their own) and
  `:poll_ms` (how often every open Pull Request is checked).
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts),
    do: GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))

  @doc """
  What the Forge last said of the Pull Request of the Session `id`: an offer to reload when it
  was pushed to, and whether it is open. Nothing is on offer for a Session not watched (or
  before its first check).
  """
  @spec status(String.t(), GenServer.name()) :: status()
  def status(id, watch \\ __MODULE__) do
    if GenServer.whereis(watch),
      do: GenServer.call(watch, {:status, id}),
      else: unknown()
  end

  @doc "Asks the Forge about the Pull Request of the Session `id` now, without waiting for its answer."
  @spec check(String.t(), GenServer.name()) :: :ok
  def check(id, watch \\ __MODULE__), do: GenServer.cast(watch, {:check, id})

  @impl GenServer
  def init(opts) do
    PubSub.subscribe("session:changed")
    poll_ms = Keyword.get(opts, :poll_ms, @default_poll_ms)
    {:ok, tasks} = Task.Supervisor.start_link()
    state = %{poll_ms: poll_ms, tasks: tasks, known: %{}, checking: %{}}
    {:ok, state, {:continue, :discover}}
  end

  @impl GenServer
  def handle_continue(:discover, state), do: {:noreply, state |> discover() |> schedule()}

  @impl GenServer
  def handle_call({:status, id}, _from, state) do
    {:reply, state.known |> Map.get(id, %{}) |> Map.get(:status, unknown()), state}
  end

  @impl GenServer
  def handle_cast({:check, id}, state), do: {:noreply, check_now(state, id)}

  @impl GenServer
  def handle_info(:poll, state) do
    state = discover(state)
    state = Enum.reduce(Map.keys(state.known), state, &check_now(&2, &1))
    {:noreply, schedule(state)}
  end

  def handle_info(%Phoenix.Socket.Broadcast{topic: "session:changed"}, state),
    do: {:noreply, discover(state)}

  # The Pull Request was reloaded: it is pinned to the head the Forge has now.
  def handle_info(%Phoenix.Socket.Broadcast{event: "changeset", topic: "session:" <> id}, state) do
    state =
      update_known(state, id, fn known ->
        %{known | status: %{known.status | pushed?: false}, etag: nil}
      end)

    {:noreply, check_now(state, id)}
  end

  def handle_info(%Phoenix.Socket.Broadcast{}, state), do: {:noreply, state}

  def handle_info({ref, {id, result}}, %{checking: checking} = state) when is_reference(ref) do
    Process.demonitor(ref, [:flush])
    state = %{state | checking: Map.delete(checking, id)}
    {:noreply, checked(state, id, result)}
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, state) do
    # A check that crashed is the next poll's retry.
    {:noreply, %{state | checking: Map.reject(state.checking, fn {_id, task} -> task == ref end)}}
  end

  # The open Pull Request Sessions are the ones watched: new ones are looked at at once, and
  # ones that ended or went are let go.
  defp discover(state) do
    open =
      for %Session{source: :pull_request, ending: nil} = session <- Reviewing.list_sessions!(),
          do: session.id

    state = Enum.reduce(open, state, &watch(&2, &1))

    state.known
    |> Map.keys()
    |> Enum.reject(&(&1 in open))
    |> Enum.reduce(state, &unwatch(&2, &1))
  end

  defp watch(state, id) do
    if Map.has_key?(state.known, id) do
      state
    else
      PubSub.subscribe("session:" <> id)
      state = put_in(state.known[id], %{status: unknown(), etag: nil})
      check_now(state, id)
    end
  end

  defp unwatch(state, id) do
    PubSub.unsubscribe("session:" <> id)
    %{state | known: Map.delete(state.known, id)}
  end

  defp check_now(state, id) do
    if Map.has_key?(state.known, id) and not Map.has_key?(state.checking, id) do
      etag = state.known[id].etag

      task =
        Task.Supervisor.async_nolink(state.tasks, fn ->
          {id, ask(id, etag)}
        end)

      put_in(state.checking[id], task.ref)
    else
      state
    end
  end

  # Blocks on the network, so it runs in a task of its own.
  defp ask(id, etag) do
    case Reviewing.get_session(id) do
      {:ok, %Session{source: :pull_request, ending: nil} = session} ->
        Reviewing.check_pull_request(session, etag)

      _gone_or_ended ->
        :gone
    end
  end

  defp checked(state, id, {:ok, %{pushed?: pushed?, state: pull_request_state}, etag}) do
    new = %{pushed?: pushed?, state: pull_request_state}
    old = get_in(state.known, [id, :status])

    state = update_known(state, id, &%{&1 | status: new, etag: etag})
    if old != new, do: announce(id, new)
    state
  end

  # Nothing new, a failure (offline, rate limited) or a Session that is gone: the next poll
  # is the retry.
  defp checked(state, _id, _unchanged_or_failed), do: state

  defp update_known(state, id, fun) do
    if Map.has_key?(state.known, id),
      do: %{state | known: Map.update!(state.known, id, fun)},
      else: state
  end

  defp announce(id, status),
    do: PubSub.broadcast("session:" <> id, "pull_request", status)

  defp schedule(%{poll_ms: poll_ms} = state) do
    Process.send_after(self(), :poll, poll_ms)
    state
  end

  defp unknown, do: %{pushed?: false, state: :open}
end
