defmodule AkshuallyWeb.SessionLive.Show do
  @moduledoc """
  The Window's page for one Session: its Changeset as a coloured diff, and Approve.

  It follows the Session without a reload: every change to it is broadcast, and the page
  reads the Session again. The Changeset is computed from git off the LiveView's process,
  since `git` can be slow.

  A file is rendered only once it is near the viewport: until then it is a placeholder
  as tall as the file will be, and the browser tells the page when it comes near. The file is
  then coloured off the LiveView's process, from the whole text of each of its sides.
  """

  use AkshuallyWeb, :live_view

  alias Akshually.Changeset
  alias Akshually.Reviewing

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Reviewing.get_session(id) do
      {:ok, session} ->
        if connected?(socket), do: AkshuallyWeb.Endpoint.subscribe("session:" <> session.id)

        {:ok,
         socket
         |> assign(:session, session)
         |> assign(:requested, MapSet.new())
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

  # The browser says a file is near the viewport. Only a file of the Changeset is coloured,
  # and only once.
  def handle_event("near", %{"path" => path}, socket) do
    %{changeset: changeset, requested: requested} = socket.assigns

    if changeset.ok? and listed?(changeset.result, path) and not MapSet.member?(requested, path) do
      changeset = changeset.result

      {:noreply,
       socket
       |> assign(:requested, MapSet.put(requested, path))
       |> start_async({:colour, path}, fn -> Changeset.colour(changeset, path) end)}
    else
      {:noreply, socket}
    end
  end

  defp listed?(changeset, path), do: Enum.any?(changeset.files, &(&1.path == path))

  @impl true
  def handle_async({:colour, path}, {:ok, {:ok, file}}, socket) do
    send_update(AkshuallyWeb.SessionLive.FileDiff, id: "file-" <> path, coloured: file)
    {:noreply, socket}
  end

  def handle_async({:colour, path}, _failed, socket) do
    {:noreply,
     socket
     |> assign(:requested, MapSet.delete(socket.assigns.requested, path))
     |> put_flash(:error, "can't colour #{path}")}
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
        <.live_component
          :for={file <- changeset.files}
          module={AkshuallyWeb.SessionLive.FileDiff}
          id={"file-" <> file.path}
          file={file}
        />
      </.async_result>

      <script :type={Phoenix.LiveView.ColocatedHook} name=".NearViewport">
        export default {
          mounted() {
            this.observer = new IntersectionObserver((entries) => {
              if (entries.some((entry) => entry.isIntersecting)) {
                this.observer.disconnect()
                this.pushEvent("near", {path: this.el.dataset.path})
              }
            }, {rootMargin: "1500px 0px"})
            this.observer.observe(this.el)
          },
          destroyed() {
            this.observer.disconnect()
          }
        }
      </script>
    </Layouts.app>
    """
  end
end
