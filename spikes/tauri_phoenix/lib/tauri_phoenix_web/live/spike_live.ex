defmodule TauriPhoenixWeb.SpikeLive do
  @moduledoc """
  The one page of the spike (akshually#120): proves that LiveView events, server
  pushes and a native notification all work inside the Tauri window.
  """
  use TauriPhoenixWeb, :live_view

  @tick_ms 1000

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      :timer.send_interval(@tick_ms, :tick)
      TauriPhoenix.LiveValue.subscribe()
    end

    {:ok,
     assign(socket,
       count: 0,
       live_value: TauriPhoenix.LiveValue.get(),
       now: now(),
       notification: nil,
       otp: System.otp_release(),
       elixir: System.version(),
       os_pid: System.pid(),
       port: TauriPhoenixWeb.Endpoint.config(:http)[:port],
       mode: if(Code.ensure_loaded?(Mix), do: "mix phx.server", else: "packaged release")
     )}
  end

  @impl true
  def handle_info(:tick, socket), do: {:noreply, assign(socket, now: now())}
  def handle_info({:live_value, value}, socket), do: {:noreply, assign(socket, live_value: value)}

  @impl true
  def handle_event("add", %{"by" => by}, socket) do
    {:noreply, update(socket, :count, &(&1 + String.to_integer(by)))}
  end

  def handle_event("notify", _params, socket) do
    body = "The counter is at #{socket.assigns.count}."
    {:noreply, ExTauri.Notification.send(socket, "Hello from the BEAM", body: body)}
  end

  def handle_event("tauri_response", %{"command" => "notification"} = params, socket) do
    {:noreply, assign(socket, notification: params["status"] || "sent")}
  end

  def handle_event("tauri_response", _params, socket), do: {:noreply, socket}

  defp now, do: Calendar.strftime(DateTime.utc_now(), "%H:%M:%S UTC")

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <div class="mx-auto max-w-xl space-y-8">
        <header class="space-y-1">
          <h1 class="text-2xl font-semibold">Phoenix LiveView in a Tauri window</h1>
          <p class="text-sm opacity-70">
            Spike for akshually#120. Everything below is rendered by the BEAM running as Tauri's sidecar.
          </p>
        </header>

        <section class="space-y-3">
          <h2 class="text-sm font-medium uppercase tracking-wide opacity-60">Live value</h2>
          <p id="live-value" class="font-mono text-4xl font-semibold break-all">
            {@live_value || "not set"}
          </p>
          <p class="text-sm opacity-70">
            Set it from a terminal while this window is open:
            <code class="font-mono">tauri_phoenix --update &lt;new value&gt;</code>
          </p>
        </section>

        <section class="space-y-3">
          <h2 class="text-sm font-medium uppercase tracking-wide opacity-60">LiveView event</h2>
          <div class="flex items-center gap-4">
            <button id="decrement" class="btn" phx-click="add" phx-value-by="-1">-</button>
            <span id="count" class="w-16 text-center text-4xl font-semibold tabular-nums">
              {@count}
            </span>
            <button id="increment" class="btn btn-primary" phx-click="add" phx-value-by="1">
              +
            </button>
          </div>
        </section>

        <section class="space-y-3">
          <h2 class="text-sm font-medium uppercase tracking-wide opacity-60">Server push</h2>
          <p id="clock" class="font-mono text-lg tabular-nums">{@now}</p>
        </section>

        <section class="space-y-3">
          <h2 class="text-sm font-medium uppercase tracking-wide opacity-60">Native API</h2>
          <div class="flex items-center gap-4">
            <button id="notify" class="btn" phx-click="notify">Send a desktop notification</button>
            <span :if={@notification} id="notification-status" class="text-sm opacity-70">
              {@notification}
            </span>
          </div>
        </section>

        <section class="space-y-3">
          <h2 class="text-sm font-medium uppercase tracking-wide opacity-60">Backend</h2>
          <dl id="backend" class="grid grid-cols-[auto_1fr] gap-x-6 gap-y-1 font-mono text-sm">
            <dt class="opacity-60">Erlang/OTP</dt>
            <dd>{@otp}</dd>
            <dt class="opacity-60">Elixir</dt>
            <dd>{@elixir}</dd>
            <dt class="opacity-60">OS pid</dt>
            <dd>{@os_pid}</dd>
            <dt class="opacity-60">Port</dt>
            <dd>{@port}</dd>
            <dt class="opacity-60">Running as</dt>
            <dd>{@mode}</dd>
          </dl>
        </section>
      </div>
    </Layouts.app>
    """
  end
end
