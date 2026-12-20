defmodule AkshuallyWeb.SessionLive.Sidebar do
  @moduledoc """
  The sidebar of the Window: one row per Session the agent hasn't been told the end of, with what
  it reviews, whose Turn it is and whether it needs the human's attention.

  It is an `on_mount` hook of the Window's pages, so it follows Sessions opening and ending
  without a reload, moves the Window to another Session when the one it shows is gone, and to a
  Session when the Window shows none and one opens. The marks and the collapsed state live in
  `Akshually.WindowState`, because choosing a row loads a new page.
  """

  use AkshuallyWeb, :html

  import Phoenix.LiveView

  alias Akshually.PubSub
  alias Akshually.Reviewing
  alias Akshually.WindowState
  alias AkshuallyWeb.SessionLive.Ending
  alias Phoenix.LiveView.Socket

  @doc "Mounts the sidebar's state and hooks on a page of the Window."
  @spec on_mount(:default, map(), map(), Socket.t()) :: {:cont | :halt, Socket.t()}
  def on_mount(:default, params, _session, socket) do
    shown = params["id"]

    if connected?(socket) do
      PubSub.subscribe("session:changed")
      PubSub.subscribe(WindowState.topic())
      if shown, do: WindowState.display(self(), shown)
    end

    socket =
      socket
      |> assign(:shown_session, shown)
      |> refresh()
      |> attach_hook(:sidebar_info, :handle_info, &info/2)
      |> attach_hook(:sidebar_event, :handle_event, &event/3)

    case {shown, Enum.filter(socket.assigns.sidebar_sessions, &ready?/1)} do
      {nil, [_ | _] = rows} -> {:halt, push_navigate(socket, to: path(first(rows)))}
      _ -> {:cont, socket}
    end
  end

  defp info(%Phoenix.Socket.Broadcast{topic: topic}, socket)
       when topic in ["session:changed", "attention"] do
    socket = refresh(socket)
    {:halt, move_on(socket, socket.assigns.sidebar_sessions)}
  end

  defp info(_message, socket), do: {:cont, socket}

  defp event("toggle_sidebar", _params, socket) do
    WindowState.toggle_sidebar()
    {:halt, socket}
  end

  defp event(_event, _params, socket), do: {:cont, socket}

  # With nothing shown, a Session that opens is shown. A Session shown that is gone gives way to
  # another, or to nothing.
  # A Session that is still the agent's Turn (a co-Reviewer's Drafts, before its `review` call) is
  # out of the human's way: the Window is never moved to it.
  defp move_on(%{assigns: %{shown_session: nil}} = socket, rows) do
    case Enum.filter(rows, &ready?/1) do
      [] -> socket
      ready -> push_navigate(socket, to: path(first(ready)))
    end
  end

  defp move_on(%{assigns: %{shown_session: id}} = socket, rows) when is_binary(id) do
    if Enum.any?(rows, &(&1.session.id == id)) do
      socket
    else
      case Enum.filter(rows, &ready?/1) do
        [] -> push_navigate(socket, to: "/")
        ready -> push_navigate(socket, to: path(first(ready)))
      end
    end
  end

  defp move_on(socket, _rows), do: socket

  # Whether the Window may be moved to the Session: it waits on the human or has ended. A
  # Session the agent is still drafting in is listed, but not shown until its `review` call.
  defp ready?(%{session: session}),
    do: Reviewing.outcome(session) != nil or session.turn == :human

  defp path(row), do: "/sessions/#{row.session.id}"

  # The top Session marked as needing the human, else the top (newest) one.
  defp first(rows), do: Enum.find(rows, & &1.attention) || hd(rows)

  defp refresh(socket) do
    marked = WindowState.marked()

    rows =
      for session <- Reviewing.list_sessions!() do
        %{session: session, attention: session.id in marked}
      end

    socket
    |> assign(:sidebar_sessions, rows)
    |> assign(:sidebar_collapsed, WindowState.collapsed?())
  end

  attr :sessions, :list, required: true
  attr :collapsed, :boolean, required: true
  attr :shown, :string, default: nil
  slot :inner_block, required: true

  @doc "The Sidebar: one row per Session, and the button that collapses it, beside the page."
  @spec sidebar(map()) :: Phoenix.LiveView.Rendered.t()
  def sidebar(assigns) do
    ~H"""
    <div class={["drawer", !@collapsed && "drawer-open"]}>
      <input id="sidebar-toggle" type="checkbox" class="drawer-toggle" />
      <div class="drawer-content">
        <button
          id="sidebar-collapse"
          class="btn btn-ghost btn-sm m-2"
          phx-click="toggle_sidebar"
          aria-label={if @collapsed, do: "Show the sidebar", else: "Collapse the sidebar"}
          aria-expanded={to_string(!@collapsed)}
        >
          <.icon name="hero-bars-3" class="size-4" />
        </button>
        {render_slot(@inner_block)}
      </div>
      <div :if={!@collapsed} class="drawer-side">
        <aside id="sidebar" class="bg-base-200 min-h-full w-72" aria-label="Sessions">
          <ul class="menu w-full">
            <li class="menu-title">Sessions</li>
            <.sidebar_row
              :for={row <- @sessions}
              session={row.session}
              attention={row.attention}
              shown={@shown}
            />
          </ul>
        </aside>
      </div>
    </div>
    """
  end

  attr :session, Akshually.Reviewing.Session, required: true

  attr :attention, :boolean,
    required: true,
    doc: "the Session needs the human, who has not opened it since"

  attr :shown, :string, default: nil

  defp sidebar_row(assigns) do
    ~H"""
    <li>
      <.link
        navigate={~p"/sessions/#{@session.id}"}
        data-session={@session.id}
        data-attention={to_string(@attention)}
        class={@session.id == @shown && "menu-active"}
      >
        <span class="flex min-w-0 flex-col">
          <span class="truncate font-medium">{Reviewing.name(@session)}</span>
          <%!-- The muted colour does not read on the shown row's neutral fill: dim its own text. --%>
          <span class={[
            "truncate text-xs",
            if(@session.id == @shown, do: "opacity-70", else: "text-base-content/70")
          ]}>
            {if @session.source == :pull_request,
              do: @session.title,
              else: @session.repo}
          </span>
        </span>
        <span :if={@attention} class="badge badge-primary badge-sm">Needs you</span>
        <span class="badge badge-outline badge-sm">{label(@session)}</span>
      </.link>
    </li>
    """
  end

  defp label(session) do
    case {Reviewing.outcome(session), session.turn} do
      {nil, :human} -> "Your Turn"
      {nil, :agent} -> "Agent's Turn"
      {outcome, _turn} -> Ending.label(outcome)
    end
  end
end
