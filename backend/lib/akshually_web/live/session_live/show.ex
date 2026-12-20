defmodule AkshuallyWeb.SessionLive.Show do
  @moduledoc """
  The Window's page for one Session: its Changeset as a coloured diff with the Threads at
  their Anchors, General Threads above it, Hand over, Close and Approve.

  It follows the Session without a reload: every change to it is broadcast, and the page
  reads the Session and its Threads again. The Changeset is computed from git off the
  LiveView's process, since `git` can be slow.

  A file is rendered only once it is near the viewport: until then it is a placeholder
  as tall as the file will be, and the browser tells the page when it comes near. The file is
  then coloured off the LiveView's process, from the whole text of each of its sides.
  """

  use AkshuallyWeb, :live_view

  alias Akshually.Preferences
  alias Akshually.PubSub
  alias Akshually.Reviewing
  alias AkshuallyWeb.SessionLive.Confirming
  alias AkshuallyWeb.SessionLive.Conversing
  alias AkshuallyWeb.SessionLive.Drafting
  alias AkshuallyWeb.SessionLive.FileViewer
  alias AkshuallyWeb.SessionLive.Messages
  alias AkshuallyWeb.SessionLive.PublishDialog
  alias AkshuallyWeb.SessionLive.ReadingAids
  alias AkshuallyWeb.SessionLive.Reloading
  alias AkshuallyWeb.SessionLive.ReviewWalkthroughs
  alias AkshuallyWeb.SessionLive.SearchBar
  alias AkshuallyWeb.SessionLive.Searching
  alias AkshuallyWeb.SessionLive.Sections
  alias AkshuallyWeb.SessionLive.Threads
  alias AkshuallyWeb.SessionLive.WalkthroughThreads
  alias AkshuallyWeb.SessionLive.WalkthroughView
  alias Phoenix.LiveView.AsyncResult

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Reviewing.get_session(id) do
      {:ok, session} ->
        if connected?(socket) do
          PubSub.subscribe("session:" <> session.id)
          PubSub.subscribe("preferences")
        end

        socket =
          socket
          |> assign(:diff_layout, Preferences.diff_layout())
          |> assign(:search, nil)
          |> assign(:visiting, nil)
          |> assign(
            composer: nil,
            editing: nil,
            replying: nil,
            publishing: false,
            confirming: nil
          )
          |> FileViewer.init()
          |> Reloading.init()
          |> Threads.load(session)
          |> mount_source(session)

        {:ok, socket}

      {:error, _not_found} ->
        {:ok, socket |> put_flash(:error, "there is no such Session") |> push_navigate(to: ~p"/")}
    end
  end

  defp mount_source(socket, %{source: :walkthrough} = session) do
    socket
    |> assign(:remote_threads, AsyncResult.ok([]))
    |> WalkthroughView.init(session)
  end

  defp mount_source(socket, session) do
    socket
    |> Reloading.start_view()
    |> Reloading.load_changeset()
    |> ReviewWalkthroughs.init(session)
    |> assign_async(:remote_threads, fn -> Threads.load_remote(session) end)
  end

  @impl true
  # Approving throws away what was not handed over, and closing can't be undone: both ask
  # first (an Approve with nothing to lose does not).
  def handle_event("ask_approve", _params, socket), do: {:noreply, Confirming.ask_approve(socket)}
  def handle_event("ask_close", _params, socket), do: {:noreply, Confirming.ask_close(socket)}
  def handle_event("cancel_confirm", _params, socket), do: {:noreply, Confirming.cancel(socket)}
  def handle_event("approve", _params, socket), do: {:noreply, Confirming.approve(socket)}
  def handle_event("close", _params, socket), do: {:noreply, Confirming.close(socket)}

  def handle_event("select_line", params, socket),
    do: {:noreply, Drafting.select_line(socket, params)}

  def handle_event("comment_on_review", _params, socket),
    do: {:noreply, Drafting.comment_on(socket, %{kind: :review})}

  def handle_event("comment_on_file", %{"path" => path}, socket),
    do: {:noreply, Drafting.comment_on(socket, %{kind: :file, path: path})}

  def handle_event("comment_on_walkthrough", _params, socket) do
    case socket.assigns[:walkthrough] do
      nil ->
        {:noreply, socket}

      wt ->
        {:noreply,
         Drafting.comment_on(socket, %{
           kind: :walkthrough,
           walkthrough: Reviewing.walkthrough_id(wt)
         })}
    end
  end

  def handle_event("comment_on_step", %{"step" => step_id}, socket) do
    case socket.assigns[:walkthrough] do
      nil ->
        {:noreply, socket}

      wt ->
        {:noreply,
         Drafting.comment_on(socket, %{
           kind: :step,
           walkthrough: Reviewing.walkthrough_id(wt),
           step: step_id
         })}
    end
  end

  def handle_event("select_step_line", params, socket),
    do: {:noreply, Drafting.select_step_line(socket, params)}

  def handle_event("cancel_composer", _params, socket),
    do: {:noreply, Drafting.cancel_composer(socket)}

  def handle_event("start_thread", %{"body" => body}, socket),
    do: {:noreply, Drafting.start_thread(socket, body)}

  def handle_event("edit_comment", %{"id" => id}, socket),
    do: {:noreply, Drafting.edit(socket, id)}

  def handle_event("cancel_edit", _params, socket), do: {:noreply, Drafting.cancel_edit(socket)}

  def handle_event("save_comment", %{"_id" => id, "body" => body}, socket),
    do: {:noreply, Drafting.save(socket, id, body)}

  def handle_event("keep_comment", %{"id" => id}, socket),
    do: {:noreply, Drafting.keep(socket, id)}

  def handle_event("discard_comment", %{"id" => id}, socket),
    do: {:noreply, Drafting.discard(socket, id)}

  def handle_event("reply_in_forge", %{"id" => id}, socket),
    do: {:noreply, Drafting.reply_in_forge(socket, id)}

  def handle_event("cancel_reply", _params, socket),
    do: {:noreply, Drafting.cancel_reply(socket)}

  def handle_event("save_reply", %{"_id" => id, "body" => body}, socket),
    do: {:noreply, Drafting.save_reply(socket, id, body)}

  def handle_event("ask_resolution", %{"id" => id, "resolved" => resolved}, socket),
    do: {:noreply, Drafting.ask_resolution(socket, id, resolved == "true")}

  def handle_event("open_publish", _params, socket),
    do: {:noreply, assign(socket, :publishing, true)}

  def handle_event("reply", %{"thread" => id, "body" => body}, socket),
    do: {:noreply, Conversing.reply(socket, id, body)}

  def handle_event("resolve", %{"id" => id}, socket),
    do: {:noreply, Conversing.resolve(socket, id)}

  def handle_event("reopen", %{"id" => id}, socket),
    do: {:noreply, Conversing.reopen(socket, id)}

  def handle_event("take_turn_back", _params, socket),
    do: {:noreply, Conversing.take_turn_back(socket)}

  def handle_event("hand_over_round", _params, socket) do
    case Reviewing.hand_over_round(socket.assigns.session, Reloading.shown_tree(socket)) do
      {:ok, _round} ->
        {:noreply, socket |> assign(composer: nil, editing: nil) |> Reloading.handed_over()}

      {:error, error} ->
        {:noreply, put_flash(socket, :error, Messages.error(error))}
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
  def handle_event("near", %{"path" => path}, socket),
    do: {:noreply, FileViewer.colour(socket, path)}

  def handle_event("reload", _params, socket), do: {:noreply, Reloading.reload(socket)}

  def handle_event("visit_thread", %{"direction" => direction} = params, socket) do
    direction = if direction == "previous", do: :previous, else: :next
    {:noreply, Threads.visit(socket, direction, params["from"])}
  end

  def handle_event("toggle_viewed", %{"path" => path}, socket),
    do: {:noreply, FileViewer.toggle_viewed(socket, path)}

  def handle_event("show_changes", %{"view" => view}, socket),
    do: {:noreply, Reloading.show(socket, view)}

  def handle_event("search_open", _params, socket), do: {:noreply, Searching.open(socket)}
  def handle_event("search_close", _params, socket), do: {:noreply, Searching.close(socket)}

  def handle_event("search", %{"query" => query}, socket) do
    {:noreply, socket |> Searching.query(query) |> FileViewer.reveal_match()}
  end

  def handle_event("search_step", params, socket) do
    direction = if params["direction"] == "previous", do: :previous, else: :next
    {:noreply, socket |> Searching.step(direction) |> FileViewer.reveal_match()}
  end

  # The Rendered view of a markdown file of the Changeset, or back to its diff.
  def handle_event("toggle_rendered", %{"path" => path}, socket),
    do: {:noreply, FileViewer.toggle_rendered(socket, path)}

  def handle_event("select_step", %{"step" => step_id}, socket) do
    {:noreply, socket |> WalkthroughView.select_step(step_id) |> ReviewWalkthroughs.sync_active()}
  end

  def handle_event("step_nav", %{"direction" => direction}, socket) do
    dir = if direction == "previous", do: :previous, else: :next
    {:noreply, socket |> WalkthroughView.step_nav(dir) |> ReviewWalkthroughs.sync_active()}
  end

  def handle_event("select_review_view", %{"view" => view}, socket),
    do: {:noreply, ReviewWalkthroughs.select_view(socket, view)}

  def handle_event("jump_to_diff", %{"path" => path, "side" => side, "line" => line}, socket),
    do: {:noreply, ReviewWalkthroughs.jump_to_diff(socket, path, side, line)}

  def handle_event("expand_pointer", %{"index" => index, "direction" => direction}, socket) do
    dir = if direction == "above", do: :above, else: :below

    case Integer.parse(index) do
      {idx, ""} when idx >= 0 -> {:noreply, WalkthroughView.expand_pointer(socket, idx, dir)}
      _invalid -> {:noreply, socket}
    end
  end

  @impl true
  # A colour or a Rendered view carries the generation of the Changeset it was made from. One
  # that finishes after the Changeset was replaced is of the old one, and is dropped.
  def handle_async(:changeset, result, socket) do
    {:noreply,
     socket |> Reloading.changeset_loaded(result) |> ReviewWalkthroughs.changeset_updated()}
  end

  def handle_async({:colour, path}, result, socket),
    do: {:noreply, FileViewer.coloured(socket, path, result)}

  def handle_async({:render, path}, result, socket),
    do: {:noreply, FileViewer.rendered(socket, path, result)}

  def handle_async(:check_disk, result, socket), do: {:noreply, Reloading.checked(socket, result)}
  def handle_async(:reload, result, socket), do: {:noreply, Reloading.reloaded(socket, result)}

  def handle_async(:check_forge, result, socket),
    do: {:noreply, Reloading.forge_checked(socket, result)}

  @impl true
  def handle_info(%Phoenix.Socket.Broadcast{topic: "preferences"}, socket) do
    {:noreply, assign(socket, :diff_layout, Preferences.diff_layout())}
  end

  def handle_info(%Phoenix.Socket.Broadcast{event: "changeset", payload: %{by: by}}, socket),
    do:
      {:noreply,
       socket
       |> Threads.load(Reviewing.get_session!(socket.assigns.session.id))
       |> Reloading.changed(by)
       |> Threads.reload_remote()}

  def handle_info(%Phoenix.Socket.Broadcast{event: "pull_request", payload: status}, socket),
    do: {:noreply, Reloading.forge_watched(socket, status)}

  def handle_info({PublishDialog, :closed}, socket),
    do: {:noreply, assign(socket, :publishing, false)}

  def handle_info(:tick_disk, socket), do: {:noreply, Reloading.tick(socket)}
  def handle_info(:check_disk, socket), do: {:noreply, Reloading.check(socket)}
  def handle_info(:check_forge, socket), do: {:noreply, Reloading.check_forge(socket)}

  def handle_info(%Phoenix.Socket.Broadcast{}, socket) do
    session = Reviewing.get_session!(socket.assigns.session.id)
    socket = Threads.load(socket, session)

    socket =
      if session.source == :walkthrough,
        do: WalkthroughView.reload(socket, session),
        else: ReviewWalkthroughs.reload(socket, session)

    {:noreply, socket}
  end

  @impl true
  def render(%{session: %{source: :walkthrough}} = assigns) do
    assigns =
      assign(
        assigns,
        :wt_threads,
        WalkthroughThreads.partition(assigns.threads, assigns.walkthrough)
      )

    ~H"""
    <Layouts.app flash={@flash} wide>
      <Sections.session_header session={@session} threads={@threads} />

      <Confirming.confirm
        :if={@confirming && Reviewing.outcome(@session) == nil}
        what={@confirming}
        session={@session}
        drafts={Reviewing.to_hand_over(@threads)}
      />

      <Sections.waiting_for_the_agent session={@session} />

      <Sections.outdated
        threads={@wt_threads.outdated}
        editing={@editing}
        session={@session}
      />

      <WalkthroughThreads.walkthrough_threads
        threads={@wt_threads.walkthrough}
        walkthrough={@walkthrough}
        composer={@composer}
        editing={@editing}
        session={@session}
      />

      <WalkthroughView.stepper
        walkthrough={@walkthrough}
        active_step_id={@active_step_id}
        resolved_pointers={@resolved_pointers}
        session={@session}
        partitioned={@wt_threads}
        composer={@composer}
        editing={@editing}
      />
    </Layouts.app>
    """
  end

  def render(assigns) do
    assigns =
      assigns
      |> assign(
        :projected,
        Threads.project(%{
          threads: assigns.threads,
          remote_threads: assigns.remote_threads,
          replies: assigns.replies,
          replying: assigns.replying,
          session: assigns.session,
          view: assigns.view
        })
      )
      |> assign(
        :wt_threads,
        WalkthroughThreads.partition(assigns.threads, assigns.walkthrough)
      )

    ~H"""
    <Layouts.app flash={@flash} wide>
      <Sections.session_header session={@session} threads={@threads} />

      <Confirming.confirm
        :if={@confirming && Reviewing.outcome(@session) == nil}
        what={@confirming}
        session={@session}
        drafts={Reviewing.to_hand_over(@threads)}
      />
      <ReadingAids.reading_aids changeset={@changeset} />
      <.live_component
        :if={@publishing and Reviewing.outcome(@session) == nil}
        module={PublishDialog}
        id="publish"
        session={@session}
      />

      <Reloading.reload_bar
        offered={@offered}
        view={@view}
        since_available={@since_available}
        base_available={@base_available}
        source={@session.source}
        pull_request_state={@pull_request_state}
      />
      <Sections.waiting_for_the_agent session={@session} />

      <ReviewWalkthroughs.mode_switcher
        :if={@walkthroughs != []}
        walkthroughs={@walkthroughs}
        review_mode={@review_mode}
      />

      <div :if={ReviewWalkthroughs.active?(@review_mode)} class="space-y-4">
        <WalkthroughThreads.walkthrough_threads
          threads={@wt_threads.walkthrough}
          walkthrough={@walkthrough}
          composer={@composer}
          editing={@editing}
          session={@session}
        />

        <WalkthroughView.stepper
          walkthrough={@walkthrough}
          active_step_id={@active_step_id}
          resolved_pointers={@resolved_pointers}
          session={@session}
          partitioned={@wt_threads}
          composer={@composer}
          editing={@editing}
        />
      </div>

      <div :if={not ReviewWalkthroughs.active?(@review_mode)} class="contents">
        <SearchBar.search_bar search={@search} />

        <Sections.general
          threads={@projected.general}
          remote_threads={@remote_threads}
          editing={@editing}
          composer={@composer}
          changeset={@changeset}
          session={@session}
        />

        <Sections.outdated
          threads={@projected.outdated}
          editing={@editing}
          session={@session}
        />

        <div id="diffs" phx-hook=".KeepPlace" class="space-y-4">
          <Sections.diff_layout_choice diff_layout={@diff_layout} />
          <Sections.changeset
            changeset={@changeset}
            threads_by_file={@projected.by_file}
            diff_layout={@diff_layout}
            generation={@generation}
            view={@view}
            composer={@composer}
            editing={@editing}
            session={@session}
            viewed={@viewed}
          />
        </div>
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
            const bar = document.getElementById("search-bar")
            const searchTop = bar ? bar.getBoundingClientRect().height : 0
            let low = 0, high = lines.length
            while (low < high) {
              const middle = (low + high) >> 1
              if (lines[middle].getBoundingClientRect().bottom > searchTop) high = middle
              else low = middle + 1
            }
            while (low < lines.length) {
              const section = lines[low].closest("[data-file]")
              const header = section && section.querySelector("[data-file-header]")
              const headerHeight = header ? header.getBoundingClientRect().height : 0
              if (lines[low].getBoundingClientRect().bottom > searchTop + headerHeight) break
              low += 1
            }
            let element = lines[low]
            if (!element) return null
            // A context line is in both cells of a side-by-side row: it is found by its new
            // number, the one it has in the stacked layout too.
            if (element.dataset.kind === "context" && element.dataset.side === "old") {
              const row = element.closest("[data-row]")
              const right = row && row.querySelector('[data-side="new"][data-line]')
              if (right) element = right
            }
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
        // A file is rendered once it is this near the viewport, so it is drawn before it is scrolled to.
        const NEAR_MARGIN = "1500px 0px"

        export default {
          mounted() {
            this.observer = new IntersectionObserver((entries) => {
              if (entries.some((entry) => entry.isIntersecting)) {
                this.observer.disconnect()
                this.pushEvent("near", {path: this.el.dataset.path})
              }
            }, {rootMargin: NEAR_MARGIN})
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
