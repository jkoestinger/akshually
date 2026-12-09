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
  alias Akshually.Preferences
  alias Akshually.Reviewing
  alias AkshuallyWeb.SessionLive.FileDiff
  alias AkshuallyWeb.SessionLive.SearchBar
  alias AkshuallyWeb.SessionLive.Searching

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Reviewing.get_session(id) do
      {:ok, session} ->
        if connected?(socket) do
          AkshuallyWeb.Endpoint.subscribe("session:" <> session.id)
          AkshuallyWeb.Endpoint.subscribe("preferences")
        end

        {:ok,
         socket
         |> assign(:session, session)
         |> assign(:diff_layout, Preferences.diff_layout())
         |> assign(:requested, MapSet.new())
         |> assign(:search, nil)
         |> assign(:rendered, %{})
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

  # The human chose a Diff layout: it is kept for the whole Window and every page follows it.
  def handle_event("layout", %{"layout" => layout}, socket)
      when layout in ~w(stacked side_by_side) do
    case Preferences.set_diff_layout(String.to_existing_atom(layout)) do
      {:ok, layout} -> {:noreply, assign(socket, :diff_layout, layout)}
      {:error, _error} -> {:noreply, put_flash(socket, :error, "can't keep the Diff layout")}
    end
  end

  # The browser says a file is near the viewport. Only a file of the Changeset is coloured,
  # and only once.
  def handle_event("near", %{"path" => path}, socket), do: {:noreply, colour_file(socket, path)}

  def handle_event("search_open", _params, socket), do: {:noreply, Searching.open(socket)}
  def handle_event("search_close", _params, socket), do: {:noreply, Searching.close(socket)}

  def handle_event("search", %{"query" => query}, socket) do
    {:noreply, socket |> Searching.query(query) |> reveal_match()}
  end

  def handle_event("search_step", params, socket) do
    direction = if params["direction"] == "previous", do: :previous, else: :next
    {:noreply, socket |> Searching.step(direction) |> reveal_match()}
  end

  # The Rendered view of a markdown file of the Changeset, or back to its diff.
  def handle_event("toggle_rendered", %{"path" => path}, socket) do
    %{changeset: changeset, rendered: rendered} = socket.assigns

    cond do
      Map.has_key?(rendered, path) ->
        send_update(FileDiff, id: "file-" <> path, rendered: nil)
        {:noreply, socket |> assign(:rendered, Map.delete(rendered, path)) |> Searching.refresh()}

      changeset.ok? and listed?(changeset.result, path) ->
        changeset = changeset.result

        {:noreply,
         start_async(socket, {:render, path}, fn -> Changeset.rendered(changeset, path) end)}

      true ->
        {:noreply, socket}
    end
  end

  # Colours the file of `path` if it is in the Changeset and was not asked for yet.
  defp colour_file(socket, path) do
    %{changeset: changeset, requested: requested} = socket.assigns

    if changeset.ok? and listed?(changeset.result, path) and not MapSet.member?(requested, path) do
      changeset = changeset.result

      socket
      |> assign(:requested, MapSet.put(requested, path))
      |> start_async({:colour, path}, fn -> Changeset.colour(changeset, path) end)
    else
      socket
    end
  end

  # The human moved to a match: a file not rendered yet is rendered now, not when it is near.
  # (A folded file would be unfolded here too; there is no folding yet.)
  defp reveal_match(socket) do
    case Searching.current_path(socket) do
      nil -> socket
      path -> if socket.assigns.rendered[path], do: socket, else: colour_file(socket, path)
    end
  end

  defp listed?(changeset, path), do: Enum.any?(changeset.files, &(&1.path == path))

  @impl true
  def handle_async({:colour, path}, {:ok, {:ok, file}}, socket) do
    send_update(FileDiff, id: "file-" <> path, coloured: file)
    {:noreply, socket}
  end

  def handle_async({:render, path}, {:ok, {:ok, rendered}}, socket) do
    send_update(FileDiff, id: "file-" <> path, rendered: rendered)

    {:noreply,
     socket
     |> assign(:rendered, Map.put(socket.assigns.rendered, path, rendered))
     |> Searching.refresh()}
  end

  def handle_async({:render, path}, _failed, socket) do
    {:noreply, put_flash(socket, :error, "can't render #{path}")}
  end

  def handle_async({:colour, path}, _failed, socket) do
    {:noreply,
     socket
     |> assign(:requested, MapSet.delete(socket.assigns.requested, path))
     |> put_flash(:error, "can't colour #{path}")}
  end

  @impl true
  def handle_info(%Phoenix.Socket.Broadcast{topic: "preferences"}, socket) do
    {:noreply, assign(socket, :diff_layout, Preferences.diff_layout())}
  end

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

      <SearchBar.bar search={@search} />

      <div id="diffs" phx-hook=".KeepPlace" class="space-y-4">
        <div class="join" role="group" aria-label="Diff layout">
          <button
            :for={{layout, label} <- [stacked: "Stacked", side_by_side: "Side by side"]}
            class={["btn btn-sm join-item", @diff_layout == layout && "btn-active"]}
            aria-pressed={to_string(@diff_layout == layout)}
            data-layout-choice={layout}
            phx-click="layout"
            phx-value-layout={layout}
          >
            {label}
          </button>
        </div>
        <.async_result :let={changeset} assign={@changeset}>
          <:loading><span class="loading loading-spinner"></span> Reading the changes</:loading>
          <:failed :let={{:error, message}}>
            <div role="alert" class="alert alert-error">{message}</div>
          </:failed>
          <p :if={changeset.files == []} class="opacity-70">There are no changes to review.</p>
          <.live_component
            :for={file <- changeset.files}
            module={FileDiff}
            id={"file-" <> file.path}
            file={file}
            layout={@diff_layout}
          />
        </.async_result>
      </div>

      <script :type={Phoenix.LiveView.ColocatedHook} name=".KeepPlace">
        // Switching the Diff layout changes every row's height, so the line at the top of the
        // screen is found before the switch and put back at the same height after it. The
        // lines are in page order, so a binary search finds it. A press on one side of the
        // side-by-side layout also selects only that side, so a copy has one side's lines.
        export default {
          mounted() {
            this.place = null
            this.el.addEventListener("click", (event) => {
              if (event.target.closest("[data-layout-choice]")) this.place = this.topLine()
            })
            this.el.addEventListener("mousedown", (event) => {
              const cell = event.target.closest("[data-side]")
              this.el.dataset.selecting = cell ? cell.dataset.side : ""
            })
          },
          updated() {
            if (!this.place) return
            const {path, side, line, top} = this.place
            this.place = null
            const section = [...this.el.querySelectorAll("[data-file]")].find((s) => s.dataset.file === path)
            const target = section && section.querySelector(`[data-side="${side}"][data-line="${line}"]`)
            if (target) window.scrollBy(0, target.getBoundingClientRect().top - top)
          },
          topLine() {
            const lines = this.el.querySelectorAll("[data-side][data-line]")
            let low = 0, high = lines.length
            while (low < high) {
              const middle = (low + high) >> 1
              if (lines[middle].getBoundingClientRect().bottom > 0) high = middle
              else low = middle + 1
            }
            const element = lines[low]
            if (!element) return null
            return {
              path: element.closest("[data-file]").dataset.file,
              side: element.dataset.side,
              line: element.dataset.line,
              top: element.getBoundingClientRect().top,
            }
          },
        }
      </script>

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
