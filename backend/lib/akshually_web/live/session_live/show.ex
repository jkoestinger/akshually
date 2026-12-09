defmodule AkshuallyWeb.SessionLive.Show do
  @moduledoc """
  The Window's page for one Session: its Changeset as a plain diff, and Approve.

  It follows the Session without a reload: every change to it is broadcast, and the page
  reads the Session again. The Changeset is computed from git off the LiveView's process,
  since `git` can be slow.
  """

  use AkshuallyWeb, :live_view

  alias Akshually.Reviewing

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Reviewing.get_session(id) do
      {:ok, session} ->
        if connected?(socket), do: AkshuallyWeb.Endpoint.subscribe("session:" <> session.id)

        {:ok,
         socket
         |> assign(:session, session)
         |> assign_async(:changeset, fn -> load_changeset(session) end)}

      {:error, _not_found} ->
        {:ok, socket |> put_flash(:error, "there is no such Session") |> push_navigate(to: ~p"/")}
    end
  end

  defp load_changeset(session) do
    case Reviewing.changeset(session) do
      {:ok, changeset} -> {:ok, %{changeset: changeset}}
      {:error, message} -> {:error, message}
    end
  end

  @impl true
  def handle_event("approve", _params, socket) do
    case Reviewing.approve(socket.assigns.session) do
      {:ok, session} ->
        {:noreply, assign(socket, :session, session)}

      {:error, _error} ->
        {:noreply, put_flash(socket, :error, "can't approve: this Session has ended")}
    end
  end

  # Closing a Session whose agent is its Author abandons it; the agent is told to stop.
  def handle_event("close", _params, socket) do
    case Reviewing.abandon(socket.assigns.session) do
      {:ok, session} ->
        {:noreply, assign(socket, :session, session)}

      {:error, _error} ->
        {:noreply, put_flash(socket, :error, "can't close: this Session has ended")}
    end
  end

  @impl true
  def handle_info(%Phoenix.Socket.Broadcast{}, socket) do
    {:noreply, assign(socket, :session, Reviewing.get_session!(socket.assigns.session.id))}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} wide>
      <div class="flex items-center justify-between gap-4">
        <div>
          <.link navigate={~p"/"} class="link text-sm">All Sessions</.link>
          <h1 class="truncate text-xl font-semibold">{@session.branch}</h1>
          <p class="truncate text-sm opacity-70">{@session.repo}</p>
        </div>
        <div :if={Reviewing.outcome(@session) == nil} class="flex gap-2">
          <button class="btn" phx-click="close">Close</button>
          <button class="btn btn-primary" phx-click="approve">Approve</button>
        </div>
        <span :if={Reviewing.outcome(@session) == :approved} class="badge badge-success badge-lg">
          Approved
        </span>
        <span :if={Reviewing.outcome(@session) == :abandoned} class="badge badge-warning badge-lg">
          Abandoned
        </span>
      </div>

      <.async_result :let={changeset} assign={@changeset}>
        <:loading><span class="loading loading-spinner"></span> Reading the changes</:loading>
        <:failed :let={{:error, message}}>
          <div role="alert" class="alert alert-error">{message}</div>
        </:failed>
        <p :if={changeset.files == []} class="opacity-70">There are no changes to review.</p>
        <section :for={file <- changeset.files} class="rounded-box border border-base-300">
          <h2 class="border-b border-base-300 bg-base-200 px-3 py-2 font-mono text-sm">
            {file.path}
            <span :if={file.status != :modified} class="badge badge-sm ml-2">{file.status}</span>
          </h2>
          <p :if={file.binary?} class="px-3 py-2 text-sm opacity-70">Binary file</p>
          <pre :if={not file.binary?} class="overflow-x-auto text-sm"><code><span :for={line <- file.lines} data-kind={line.kind} class={line_class(line.kind)}>{prefix(line.kind)}{line.text}
    </span></code></pre>
        </section>
      </.async_result>
    </Layouts.app>
    """
  end

  defp line_class(:added), do: "block bg-success/15 px-3"
  defp line_class(:removed), do: "block bg-error/15 px-3"
  defp line_class(:hunk), do: "block bg-info/10 px-3 opacity-70"
  defp line_class(_), do: "block px-3"

  defp prefix(:added), do: "+"
  defp prefix(:removed), do: "-"
  defp prefix(:context), do: " "
  defp prefix(_), do: ""
end
