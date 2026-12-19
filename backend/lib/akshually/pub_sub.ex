defmodule Akshually.PubSub do
  @moduledoc """
  PubSub interface for the backend, backed by `Phoenix.PubSub` under the application's PubSub
  server name (`Akshually.PubSub`).

  Broadcasts dispatch `%Phoenix.Socket.Broadcast{}` structs so Ash's `Ash.Notifier.PubSub`
  resources and LiveView or GenServer subscribers receive identical message shapes without
  coupling the core application to `AkshuallyWeb.Endpoint`.
  """

  use Boundary, top_level?: true, deps: [], exports: []

  alias Phoenix.Socket.Broadcast

  @doc "Subscribes the calling process to `topic`."
  @spec subscribe(String.t()) :: :ok | {:error, term()}
  def subscribe(topic) when is_binary(topic) do
    Phoenix.PubSub.subscribe(__MODULE__, topic)
  end

  @doc "Unsubscribes the calling process from `topic`."
  @spec unsubscribe(String.t()) :: :ok
  def unsubscribe(topic) when is_binary(topic) do
    Phoenix.PubSub.unsubscribe(__MODULE__, topic)
  end

  @doc "Broadcasts `event` and `payload` on `topic` as a `%Phoenix.Socket.Broadcast{}` struct."
  @spec broadcast(String.t(), String.t(), term()) :: :ok | {:error, term()}
  def broadcast(topic, event, payload) when is_binary(topic) and is_binary(event) do
    Phoenix.PubSub.broadcast(__MODULE__, topic, %Broadcast{
      topic: topic,
      event: event,
      payload: payload
    })
  end
end
