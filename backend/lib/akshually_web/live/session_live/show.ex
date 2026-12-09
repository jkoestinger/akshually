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
         |> assign(:shown, %{})
         |> assign(:loading, MapSet.new())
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

  # The browser says a file is near the viewport. Only a file of the Changeset is coloured,
  # and only once.
  def handle_event("near", %{"path" => path}, socket) do
    %{changeset: changeset, shown: shown, loading: loading} = socket.assigns

    if changeset.ok? and listed?(changeset.result, path) and not Map.has_key?(shown, path) and
         not MapSet.member?(loading, path) do
      changeset = changeset.result

      {:noreply,
       socket
       |> assign(:loading, MapSet.put(loading, path))
       |> start_async({:colour, path}, fn -> Changeset.colour(changeset, path) end)}
    else
      {:noreply, socket}
    end
  end

  defp listed?(changeset, path), do: Enum.any?(changeset.files, &(&1.path == path))

  @impl true
  def handle_async({:colour, path}, {:ok, {:ok, file}}, socket) do
    {:noreply,
     socket
     |> assign(:shown, Map.put(socket.assigns.shown, path, file))
     |> assign(:loading, MapSet.delete(socket.assigns.loading, path))}
  end

  def handle_async({:colour, path}, _failed, socket) do
    {:noreply,
     socket
     |> assign(:loading, MapSet.delete(socket.assigns.loading, path))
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
        <div :if={Reviewing.outcome(@session) == nil}>
          <button class="btn btn-primary" phx-click="approve">Approve</button>
        </div>
        <span :if={Reviewing.outcome(@session) == :approved} class="badge badge-success badge-lg">
          Approved
        </span>
      </div>

      <.async_result :let={changeset} assign={@changeset}>
        <:loading><span class="loading loading-spinner"></span> Reading the changes</:loading>
        <:failed :let={{:error, message}}>
          <div role="alert" class="alert alert-error">{message}</div>
        </:failed>
        <p :if={changeset.files == []} class="opacity-70">There are no changes to review.</p>
        <section
          :for={file <- changeset.files}
          data-file={file.path}
          data-state={state(file, @shown)}
          class="rounded-box border border-base-300"
        >
          <h2 class="border-b border-base-300 bg-base-200 px-3 py-2 font-mono text-sm">
            {file.path}
            <span :if={file.status != :modified} class="badge badge-sm ml-2">{file.status}</span>
          </h2>
          <p :if={file.binary?} class="px-3 py-2 text-sm opacity-70">Binary file</p>
          <div
            :if={state(file, @shown) == "waiting"}
            id={"waiting-" <> file.path}
            phx-hook=".NearViewport"
            data-path={file.path}
            style={"min-height: #{length(file.lines) * 1.25}rem"}
          >
          </div>
          <pre :if={state(file, @shown) == "shown"} class="viewer overflow-x-auto text-sm"><code><.diff_line :for={line <- Map.fetch!(@shown, file.path).lines} line={line} /></code></pre>
        </section>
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

  defp state(%{binary?: true}, _shown), do: "binary"

  defp state(%{path: path}, shown),
    do: if(Map.has_key?(shown, path), do: "shown", else: "waiting")

  # The line numbers and the +/- are drawn from `data-gutter` by CSS, so they are not text
  # and are not copied with it.
  attr :line, :map, required: true

  defp diff_line(assigns) do
    ~H"""
    <span data-kind={@line.kind} data-gutter={gutter(@line)} class="viewer-line">{[
      Phoenix.HTML.raw(@line.html),
      "\n"
    ]}</span>
    """
  end

  defp gutter(%{kind: kind, old: old, new: new}) when kind in [:added, :removed, :context] do
    marker = %{added: "+", removed: "-", context: " "}[kind]
    "#{pad(old)} #{pad(new)} #{marker}"
  end

  defp gutter(_line), do: ""

  defp pad(nil), do: "    "
  defp pad(number), do: number |> Integer.to_string() |> String.pad_leading(4)
end
