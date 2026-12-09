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

  import AkshuallyWeb.ThreadComponents

  alias Akshually.Changeset
  alias Akshually.Preferences
  alias Akshually.Reviewing
  alias Akshually.Reviewing.SuggestionMarkdown
  alias AkshuallyWeb.SessionLive.Conversing
  alias AkshuallyWeb.SessionLive.FileDiff
  alias AkshuallyWeb.SessionLive.PublishDialog
  alias AkshuallyWeb.SessionLive.ReadingAids
  alias AkshuallyWeb.SessionLive.Reloading
  alias AkshuallyWeb.SessionLive.SearchBar
  alias AkshuallyWeb.SessionLive.Searching
  alias AkshuallyWeb.SessionLive.Viewing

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
         |> assign(:diff_layout, Preferences.diff_layout())
         |> assign(:requested, MapSet.new())
         |> assign(:search, nil)
         |> assign(:visiting, nil)
         |> assign(:rendered, %{})
         |> assign(composer: nil, editing: nil, replying: nil, publishing: false, confirming: nil)
         |> Reloading.init()
         |> load(session)
         |> Reloading.start_view()
         |> Reloading.load_changeset()
         |> assign_async(:remote_threads, fn -> load_remote_threads(session) end)}

      {:error, _not_found} ->
        {:ok, socket |> put_flash(:error, "there is no such Session") |> push_navigate(to: ~p"/")}
    end
  end

  # The replies in Threads already on the Forge are shown inside those, not as Threads.
  defp load(socket, session) do
    {replies, threads} = Enum.split_with(Reviewing.threads(session), & &1.forge_id)

    socket
    |> assign(session: session, threads: threads, replies: replies)
    |> Reloading.settle()
  end

  # The Threads already on a Pull Request, from its Forge: the network, so off the process.
  defp load_remote_threads(session) do
    case Reviewing.remote_threads(session) do
      {:ok, threads} -> {:ok, %{remote_threads: threads}}
      {:error, message} -> {:error, message}
    end
  end

  # A reload takes the Threads the Forge has at the new head.
  defp reload_remote_threads(%{assigns: %{session: %{source: :pull_request} = session}} = socket),
    do: assign_async(socket, :remote_threads, fn -> load_remote_threads(session) end)

  defp reload_remote_threads(socket), do: socket

  @impl true
  # Approving throws away what was not handed over, and closing can't be undone: both ask
  # first (an Approve with nothing to lose does not).
  def handle_event("ask_approve", _params, socket) do
    if Reviewing.to_hand_over(socket.assigns.threads) > 0,
      do: {:noreply, assign(socket, :confirming, :approve)},
      else: handle_event("approve", %{}, socket)
  end

  def handle_event("ask_close", _params, socket),
    do: {:noreply, assign(socket, :confirming, :close)}

  def handle_event("cancel_confirm", _params, socket),
    do: {:noreply, assign(socket, :confirming, nil)}

  def handle_event("approve", _params, socket) do
    socket = assign(socket, :confirming, nil)

    case Reviewing.approve(socket.assigns.session) do
      {:ok, session} ->
        {:noreply, assign(socket, :session, session)}

      {:error, _error} ->
        {:noreply, put_flash(socket, :error, "can't approve: this Session has ended")}
    end
  end

  # Closing a Session whose agent is its Author abandons it; the agent is told to stop.
  def handle_event("close", _params, socket) do
    socket = assign(socket, :confirming, nil)

    case Reviewing.abandon(socket.assigns.session) do
      {:ok, session} ->
        {:noreply, assign(socket, :session, session)}

      {:error, _error} ->
        {:noreply, put_flash(socket, :error, "can't close: this Session has ended")}
    end
  end

  # In the changes since the last Round an old line is the Round's code, which a Thread can't
  # be anchored on: Threads are anchored in the full Changeset.
  def handle_event(
        "select_line",
        %{"side" => "old"},
        %{assigns: %{view: :since_last_round}} = socket
      ),
      do: {:noreply, socket}

  def handle_event("select_line", params, socket) do
    %{"path" => path, "side" => side, "line" => line} = params
    side = String.to_existing_atom(side)
    line = String.to_integer(line)
    shift? = params["shiftKey"] == true

    pivot =
      case socket.assigns.composer do
        %{anchor: %{kind: :lines, path: ^path, side: ^side}, pivot: pivot} when shift? -> pivot
        _other -> line
      end

    anchor = %{
      kind: :lines,
      path: path,
      side: side,
      start: min(pivot, line),
      end: max(pivot, line)
    }

    {:noreply, assign(socket, composer: %{anchor: anchor, pivot: pivot}, editing: nil)}
  end

  def handle_event("comment_on_review", _params, socket),
    do: {:noreply, assign(socket, composer: %{anchor: %{kind: :review}, pivot: nil})}

  def handle_event("comment_on_file", %{"path" => path}, socket),
    do: {:noreply, assign(socket, composer: %{anchor: %{kind: :file, path: path}, pivot: nil})}

  def handle_event("cancel_composer", _params, socket),
    do: {:noreply, assign(socket, :composer, nil)}

  def handle_event("start_thread", _params, %{assigns: %{composer: nil}} = socket),
    do: {:noreply, put_flash(socket, :error, "no Comment is being written: start one again")}

  def handle_event("start_thread", %{"body" => body}, socket) do
    %{session: session, composer: %{anchor: anchor}} = socket.assigns

    {body, suggestion} = SuggestionMarkdown.read(body)

    case Reviewing.start_thread(session, anchor, body, suggestion) do
      {:ok, _thread} ->
        {:noreply, socket |> assign(:composer, nil) |> load(session)}

      {:error, error} ->
        {:noreply, put_flash(socket, :error, message(error))}
    end
  end

  def handle_event("edit_comment", %{"id" => id}, socket),
    do: {:noreply, assign(socket, editing: id, composer: nil)}

  def handle_event("cancel_edit", _params, socket), do: {:noreply, assign(socket, :editing, nil)}

  def handle_event("save_comment", %{"_id" => id, "body" => body}, socket) do
    {body, suggestion} = SuggestionMarkdown.read(body)

    case with_comment(id, &Reviewing.edit_draft(&1, body, suggestion)) do
      {:ok, _comment} ->
        {:noreply, socket |> assign(:editing, nil) |> load(socket.assigns.session)}

      {:error, error} ->
        {:noreply, put_flash(socket, :error, message(error))}
    end
  end

  def handle_event("keep_comment", %{"id" => id}, socket) do
    case with_comment(id, &Reviewing.keep_draft/1) do
      {:ok, _comment} -> {:noreply, load(socket, socket.assigns.session)}
      {:error, error} -> {:noreply, put_flash(socket, :error, message(error))}
    end
  end

  def handle_event("discard_comment", %{"id" => id}, socket) do
    case with_comment(id, &Reviewing.discard_draft/1) do
      :ok -> {:noreply, load(socket, socket.assigns.session)}
      {:error, error} -> {:noreply, put_flash(socket, :error, message(error))}
    end
  end

  # A reply Draft in a Thread already on the Forge.
  def handle_event("reply_in_forge", %{"id" => id}, socket),
    do: {:noreply, assign(socket, replying: id, composer: nil, editing: nil)}

  def handle_event("cancel_reply", _params, socket),
    do: {:noreply, assign(socket, :replying, nil)}

  def handle_event("save_reply", %{"_id" => id, "body" => body}, socket) do
    %{session: session, remote_threads: remote_threads} = socket.assigns
    remote = remote_threads.ok? && Enum.find(remote_threads.result, &(&1.id == id))

    with %Akshually.Forge.RemoteThread{} <- remote,
         {:ok, _thread} <- Reviewing.reply_in_forge_thread(session, remote, body) do
      {:noreply, socket |> assign(:replying, nil) |> load(session)}
    else
      {:error, error} ->
        {:noreply, put_flash(socket, :error, message(error))}

      _gone ->
        {:noreply, put_flash(socket, :error, "that Thread is no longer on the Pull Request")}
    end
  end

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
        {:noreply, put_flash(socket, :error, message(error))}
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

  def handle_event("reload", _params, socket), do: {:noreply, Reloading.reload(socket)}

  def handle_event("visit_thread", %{"direction" => direction} = params, socket) do
    direction = if direction == "previous", do: :previous, else: :next
    {:noreply, visit_thread(socket, direction, params["from"])}
  end

  def handle_event("toggle_viewed", %{"path" => path}, socket),
    do: {:noreply, Viewing.toggle(socket, path)}

  def handle_event("show_changes", %{"view" => view}, socket),
    do: {:noreply, Reloading.show(socket, view)}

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

      settled?(changeset) and listed?(changeset.result, path) ->
        %{generation: generation} = socket.assigns
        changeset = changeset.result

        {:noreply,
         start_async(socket, {:render, path}, fn ->
           {generation, Changeset.rendered(changeset, path)}
         end)}

      true ->
        {:noreply, socket}
    end
  end

  # The Changeset shown is the one chosen: while a new one loads, the old one is still on
  # screen, and nothing is made from it.
  defp settled?(changeset), do: changeset.ok? and !changeset.loading

  # Colours the file of `path` if it is in the Changeset and was not asked for yet.
  defp colour_file(socket, path) do
    %{changeset: changeset, requested: requested, generation: generation} = socket.assigns

    if settled?(changeset) and listed?(changeset.result, path) and
         not MapSet.member?(requested, path) do
      changeset = changeset.result

      socket
      |> assign(:requested, MapSet.put(requested, path))
      |> start_async({:colour, path}, fn -> {generation, Changeset.colour(changeset, path)} end)
    else
      socket
    end
  end

  # The human moved to a match: a folded file is unfolded, and a file not rendered yet is
  # rendered now, not when it is near.
  defp reveal_match(socket) do
    case Searching.current_path(socket) do
      nil -> socket
      path -> reveal(socket, path)
    end
  end

  defp reveal(socket, path) do
    send_update(FileDiff, id: "file-" <> path, folded: false)
    if socket.assigns.rendered[path], do: socket, else: colour_file(socket, path)
  end

  # The human asked for the next or previous unresolved Thread: its file is unfolded and
  # coloured, and the browser scrolls to the Thread and focuses it.
  defp visit_thread(socket, direction, from) do
    %{changeset: changeset, threads: threads, view: view, visiting: visiting} = socket.assigns

    with true <- changeset.ok?,
         visitable =
           ReadingAids.visitable(visitable_threads(socket, threads, view), changeset.result),
         %{} = thread <- ReadingAids.thread_to_visit(visitable, direction, from, visiting) do
      id = ReadingAids.dom_id(thread)

      socket
      |> assign(:visiting, id)
      |> reveal(thread.path)
      |> push_event("visit_thread", %{id: id})
    else
      _nothing_to_visit -> socket
    end
  end

  # The Threads of the diff: the ones already on the Forge too, on a Pull Request.
  defp visitable_threads(socket, threads, view) do
    %{remote_threads: remote_threads, replies: replies, replying: replying, session: session} =
      socket.assigns

    remote(remote_threads, replies, replying, session) ++ Reloading.placed(threads, view)
  end

  defp listed?(changeset, path), do: Enum.any?(changeset.files, &(&1.path == path))

  @impl true
  # A colour or a Rendered view carries the generation of the Changeset it was made from. One
  # that finishes after the Changeset was replaced is of the old one, and is dropped.
  def handle_async(:changeset, result, socket),
    do: {:noreply, Reloading.changeset_loaded(socket, result)}

  def handle_async({:colour, path}, {:ok, {generation, {:ok, file}}}, socket) do
    if generation == socket.assigns.generation,
      do: send_update(FileDiff, id: "file-" <> path, coloured: file)

    {:noreply, socket}
  end

  def handle_async({:render, path}, {:ok, {generation, {:ok, rendered}}}, socket) do
    if generation == socket.assigns.generation do
      send_update(FileDiff, id: "file-" <> path, rendered: rendered)

      {:noreply,
       socket
       |> assign(:rendered, Map.put(socket.assigns.rendered, path, rendered))
       |> Searching.refresh()}
    else
      {:noreply, socket}
    end
  end

  def handle_async(:check_disk, result, socket), do: {:noreply, Reloading.checked(socket, result)}
  def handle_async(:reload, result, socket), do: {:noreply, Reloading.reloaded(socket, result)}

  def handle_async(:check_forge, result, socket),
    do: {:noreply, Reloading.forge_checked(socket, result)}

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

  def handle_info(%Phoenix.Socket.Broadcast{event: "changeset", payload: %{by: by}}, socket),
    do:
      {:noreply,
       socket
       |> load(Reviewing.get_session!(socket.assigns.session.id))
       |> Reloading.changed(by)
       |> reload_remote_threads()}

  def handle_info({PublishDialog, :closed}, socket),
    do: {:noreply, assign(socket, :publishing, false)}

  def handle_info(:tick_disk, socket), do: {:noreply, Reloading.tick(socket)}
  def handle_info(:check_disk, socket), do: {:noreply, Reloading.check(socket)}
  def handle_info(:tick_forge, socket), do: {:noreply, Reloading.tick_forge(socket)}
  def handle_info(:check_forge, socket), do: {:noreply, Reloading.check_forge(socket)}

  def handle_info(%Phoenix.Socket.Broadcast{}, socket) do
    {:noreply, load(socket, Reviewing.get_session!(socket.assigns.session.id))}
  end

  attr :what, :atom, required: true, values: [:close, :approve]
  attr :session, :map, required: true
  attr :drafts, :integer, required: true

  # The question before an end that can't be undone, with Cancel keeping everything.
  defp confirm(assigns) do
    ~H"""
    <div data-confirm={@what} role="alert" class="alert alert-warning flex justify-between">
      <span>{question(@what, @session, @drafts)}</span>
      <span class="flex gap-2">
        <button class="btn btn-sm btn-ghost" phx-click="cancel_confirm">Cancel</button>
        <button
          id="confirm-end"
          class="btn btn-sm btn-error"
          phx-click={if @what == :approve, do: "approve", else: "close"}
        >
          {confirm_label(@what, @session)}
        </button>
      </span>
    </div>
    """
  end

  defp question(:approve, _session, drafts),
    do:
      "Approve with #{drafts} #{if drafts == 1, do: "Draft", else: "Drafts"} not handed over? " <>
        "They are discarded and the agent never sees them."

  defp question(:close, %{agent: :co_reviewer}, _drafts),
    do: "Close this Session? Your unsent Drafts are discarded. The co-Reviewer is told to stop."

  defp question(:close, %{source: :pull_request}, _drafts),
    do: "Close this Session? Your unpublished changes are discarded."

  defp question(:close, _local, _drafts), do: "Abandon this Session? The agent is told to stop."

  defp confirm_label(:approve, _session), do: "Approve"
  defp confirm_label(:close, %{agent: :co_reviewer}), do: "Close Session"
  defp confirm_label(:close, %{source: :pull_request}), do: "Close Session"
  defp confirm_label(:close, _local), do: "Abandon"

  defp verdict_label(verdict), do: PublishDialog.verdict_label(verdict)

  # A Comment the page still shows may be gone (discarded in another view): the id comes from
  # the browser, so a missing one is an answer and not a crash.
  defp with_comment(id, action) do
    case Reviewing.get_comment(id) do
      {:ok, comment} -> action.(comment)
      {:error, _not_found} -> {:error, "that Comment is no longer there"}
    end
  end

  defp message(binary) when is_binary(binary), do: binary

  defp message(%{errors: errors}),
    do: Enum.map_join(errors, "; ", &(Map.get(&1, :message) || Exception.message(&1)))

  defp message(error), do: Exception.message(error)

  # --- what the page shows ---

  defp general_threads(threads),
    do: Enum.filter(threads, &(&1.kind in [:file, :review] and not &1.outdated))

  # A Thread whose code is gone has no place in the diff: it has a section of its own.
  defp outdated_threads(threads), do: Enum.filter(threads, & &1.outdated)

  defp threads_of(threads, path),
    do: Enum.filter(threads, &(&1.kind == :lines and &1.path == path and not &1.outdated))

  # The Threads the Forge already has on a Pull Request, once read: none while they are being
  # read, or when they can't be (the page says so).
  # Each carries the human's reply Drafts in it, and whether a reply is being written.
  defp remote(%{ok?: true, result: threads}, replies, replying, session) do
    for thread <- threads do
      drafts =
        for reply <- replies, reply.forge_id == thread.id, comment <- reply.comments, do: comment

      %{
        thread
        | drafts: drafts,
          replying?: thread.id == replying,
          repliable?: reviewable?(session)
      }
    end
  end

  defp remote(_loading_or_failed, _replies, _replying, _session), do: []

  # Whether the Session passes the Turn to an agent: local work always, a Pull Request once a
  # co-Reviewer is in it (the human's questions go to it).
  defp agent_turns?(session), do: session.source == :local or session.agent == :co_reviewer

  # Comments are written while the Session is open.
  defp reviewable?(session), do: Reviewing.outcome(session) == nil

  defp file_threads(assigns, path) do
    threads_of(
      remote(assigns.remote_threads, assigns.replies, assigns.replying, assigns.session) ++
        Reloading.placed(assigns.threads, assigns.view),
      path
    )
  end

  # The Comment being edited, for the file whose Threads hold it: the other files are not
  # told, so editing one Comment does not draw every file again.
  defp editing_in(nil, _threads), do: nil

  defp editing_in(editing, threads) do
    if Enum.any?(threads, fn thread ->
         Enum.any?(editable_comments(thread), &(&1.id == editing))
       end),
       do: editing
  end

  # A Thread already on the Forge holds the human's reply Drafts; the Forge's own Comments
  # can't be edited and have no id.
  defp editable_comments(%Akshually.Forge.RemoteThread{drafts: drafts}), do: drafts
  defp editable_comments(thread), do: thread.comments

  # The composer, for the file it is on.
  defp composer_in(%{anchor: %{kind: :lines, path: path}} = composer, path), do: composer
  defp composer_in(_composer, _path), do: nil

  # A Comment being written on lines that the Changeset now shown has no line for (a reload
  # or the agent's `review` moved them away) is kept in General, so what was typed isn't lost.
  defp unplaced?(
         %{anchor: %{kind: :lines, path: path, side: side, end: last}},
         %{ok?: true} = changeset
       ) do
    file = Enum.find(changeset.result.files, &(&1.path == path))

    is_nil(file) or
      not Enum.any?(file.lines, &(Map.get(&1, side) == last and &1.kind != :hunk))
  end

  defp unplaced?(_composer, _changeset), do: false

  # "Hand over 2 Drafts": what the next Round carries, a reopened Thread being one of it too.
  defp hand_over_label(threads) do
    count = Reviewing.to_hand_over(threads)
    noun = if Enum.any?(threads, & &1.reopened), do: "item", else: "Draft"
    "Hand over #{count} #{noun}#{if count == 1, do: "", else: "s"}"
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} wide>
      <div class="flex items-center justify-between gap-4">
        <div class="min-w-0">
          <h1 class="truncate text-xl font-semibold">
            {if @session.source == :pull_request, do: @session.title, else: @session.branch}
          </h1>
          <p class="truncate text-sm opacity-70">
            {if @session.source == :pull_request,
              do: Reviewing.name(@session),
              else: @session.repo}
          </p>
        </div>
        <div :if={Reviewing.outcome(@session) == nil} class="flex shrink-0 items-center gap-3">
          <span
            :if={agent_turns?(@session)}
            data-turn={@session.turn}
            class="badge badge-outline"
          >
            {if @session.turn == :human, do: "Your Turn", else: "Agent's Turn"}
          </span>
          <button
            :if={
              agent_turns?(@session) and @session.turn == :human and
                Reviewing.to_hand_over(@threads) > 0
            }
            class="btn btn-secondary"
            phx-click="hand_over_round"
          >
            {hand_over_label(@threads)}
          </button>
          <button
            :if={agent_turns?(@session) and @session.turn == :agent}
            class="btn btn-outline"
            phx-click="take_turn_back"
          >
            Take the Turn back
          </button>
          <button class="btn" phx-click="ask_close">Close</button>
          <%!-- A Pull Request's Verdict is given by Publishing its Drafts. --%>
          <button
            :if={@session.source == :pull_request}
            class="btn btn-primary"
            phx-click="open_publish"
          >
            Publish…
          </button>
          <%!-- A co-review of local work has no Verdict: it is only closed. --%>
          <button
            :if={
              @session.source == :local and @session.agent != :co_reviewer and
                @session.turn == :human
            }
            class="btn btn-primary"
            phx-click="ask_approve"
          >
            Approve
          </button>
        </div>
        <span :if={Reviewing.outcome(@session) == :approved} class="badge badge-success badge-lg">
          Approved
        </span>
        <span :if={Reviewing.outcome(@session) == :abandoned} class="badge badge-warning badge-lg">
          Abandoned
        </span>
        <span :if={Reviewing.outcome(@session) == :closed} class="badge badge-neutral badge-lg">
          Closed
        </span>
        <span
          :if={Reviewing.outcome(@session) == :published}
          data-published
          class="badge badge-success badge-lg"
        >
          Published · {verdict_label(Reviewing.publication(@session).verdict)}
        </span>
      </div>

      <.confirm
        :if={@confirming && Reviewing.outcome(@session) == nil}
        what={@confirming}
        session={@session}
        drafts={Reviewing.to_hand_over(@threads)}
      />
      <ReadingAids.bar changeset={@changeset} />
      <.live_component
        :if={@publishing and Reviewing.outcome(@session) == nil}
        module={PublishDialog}
        id="publish"
        session={@session}
      />

      <Reloading.bar
        offered={@offered}
        view={@view}
        since_available={@since_available}
        source={@session.source}
        pull_request_state={@pull_request_state}
      />
      <p
        :if={
          agent_turns?(@session) and @session.turn == :agent and Reviewing.outcome(@session) == nil
        }
        data-waiting
        class="alert alert-info alert-soft text-sm"
      >
        Waiting for the agent. You can go on writing Comments: {if @session.source == :local,
          do: "they go with the next Round.",
          else: "your questions go with the next Round, the rest waits for Publish."}
      </p>

      <SearchBar.bar search={@search} />

      <section id="general" class="flex flex-col gap-1">
        <h2 class="text-sm font-semibold opacity-70">General</h2>
        <.thread
          :for={
            thread <-
              general_threads(remote(@remote_threads, @replies, @replying, @session) ++ @threads)
          }
          thread={thread}
          editing={@editing}
          open?={reviewable?(@session)}
        />
        <.async_result :let={_threads} assign={@remote_threads}>
          <:failed :let={{:error, message}}>
            <div role="alert" class="alert alert-warning">
              can't show the Threads already on the Pull Request: {message}
            </div>
          </:failed>
        </.async_result>
        <.composer
          :if={
            @composer &&
              (@composer.anchor.kind in [:file, :review] or unplaced?(@composer, @changeset))
          }
          anchor={@composer.anchor}
        />
        <div :if={reviewable?(@session)}>
          <button class="btn btn-ghost btn-sm" phx-click="comment_on_review">
            Comment on the Review
          </button>
        </div>
      </section>

      <section
        :if={
          outdated_threads(remote(@remote_threads, @replies, @replying, @session) ++ @threads) != []
        }
        id="outdated"
        class="flex flex-col gap-1"
      >
        <h2 class="text-sm font-semibold opacity-70">Outdated</h2>
        <.thread
          :for={
            thread <-
              outdated_threads(remote(@remote_threads, @replies, @replying, @session) ++ @threads)
          }
          thread={thread}
          editing={@editing}
          open?={reviewable?(@session)}
        />
      </section>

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
            generation={@generation}
            view={@view}
            threads={file_threads(assigns, file.path)}
            composer={composer_in(@composer, file.path)}
            editing={editing_in(@editing, file_threads(assigns, file.path))}
            open?={reviewable?(@session)}
            viewed?={Viewing.viewed?(@viewed, file.path)}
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
