defmodule AkshuallyWeb.SessionLive.Index do
  @moduledoc """
  The Window with no Session open: the Sessions waiting to be looked at, or how to start a
  Review when there are none. It follows Sessions opening and ending without a reload.
  """

  use AkshuallyWeb, :live_view

  alias Akshually.Reviewing

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: AkshuallyWeb.Endpoint.subscribe("session:changed")
    {:ok, assign(socket, :sessions, Reviewing.list_sessions!())}
  end

  @impl true
  def handle_info(%Phoenix.Socket.Broadcast{}, socket) do
    {:noreply, assign(socket, :sessions, Reviewing.list_sessions!())}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <h1 class="text-2xl font-semibold">Akshually</h1>
      <p :if={@sessions == []}>
        There is nothing to review. An agent starts a Review with <code>akshually review</code>.
      </p>
      <ul :if={@sessions != []} class="menu rounded-box bg-base-200">
        <li :for={session <- @sessions}>
          <.link navigate={~p"/sessions/#{session.id}"}>
            <span class="font-medium">{Reviewing.name(session)}</span>
            <span class="text-sm opacity-70">
              {if session.source == :pull_request, do: session.title, else: session.repo}
            </span>
            <span :if={Reviewing.outcome(session) == :approved} class="badge badge-success">
              Approved
            </span>
            <span :if={Reviewing.outcome(session) == :abandoned} class="badge badge-warning">
              Abandoned
            </span>
          </.link>
        </li>
      </ul>
    </Layouts.app>
    """
  end
end
