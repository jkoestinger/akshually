defmodule TauriPhoenix.LiveValue do
  @moduledoc """
  The value the page shows live (akshually#120).

  Running the app's executable with `--update <value>` sets it: the Tauri shell
  forwards the value as an `"update"` native event, and this process broadcasts
  the change to every open page.
  """
  use GenServer

  @topic "live_value"

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "The current value, or `nil` before the first update."
  def get, do: GenServer.call(__MODULE__, :get)

  @doc "Sets the value and tells subscribers."
  def put(value), do: GenServer.call(__MODULE__, {:put, value})

  @doc "Subscribes the caller to `{:live_value, value}` messages."
  def subscribe, do: Phoenix.PubSub.subscribe(TauriPhoenix.PubSub, @topic)

  @impl true
  def init(_opts) do
    # `{:error, :not_running}` without the Tauri shell's channel (tests): nothing to listen to.
    _ = ExTauri.Desktop.subscribe()
    {:ok, nil}
  end

  @impl true
  def handle_call(:get, _from, value), do: {:reply, value, value}
  def handle_call({:put, value}, _from, _old), do: {:reply, :ok, broadcast(value)}

  @impl true
  def handle_info({:ex_tauri_event, "update", %{"value" => value}}, _old) do
    {:noreply, broadcast(value)}
  end

  def handle_info(_other, value), do: {:noreply, value}

  defp broadcast(value) do
    Phoenix.PubSub.broadcast(TauriPhoenix.PubSub, @topic, {:live_value, value})
    value
  end
end
