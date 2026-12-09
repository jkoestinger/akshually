defmodule AkshuallyWeb.SessionLive.Show do
  @moduledoc """
  The Window's page for one Session: its Changeset as a plain diff with the Threads at their
  Anchors, General Threads above it, Hand over and Approve.

  It follows the Session without a reload: every change to it is broadcast, and the page
  reads the Session and its Threads again. The Changeset is computed from git off the
  LiveView's process, since `git` can be slow.
  """

  use AkshuallyWeb, :live_view

  import AkshuallyWeb.ThreadComponents

  alias Akshually.Reviewing

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Reviewing.get_session(id) do
      {:ok, session} ->
        if connected?(socket), do: AkshuallyWeb.Endpoint.subscribe("session:" <> session.id)

        {:ok,
         socket
         |> assign(composer: nil, editing: nil)
         |> load(session)
         |> assign_async(:changeset, fn -> load_changeset(session) end)}

      {:error, _not_found} ->
        {:ok, socket |> put_flash(:error, "there is no such Session") |> push_navigate(to: ~p"/")}
    end
  end

  defp load(socket, session) do
    assign(socket, session: session, threads: Reviewing.threads(session))
  end

  defp load_changeset(session) do
    case Reviewing.changeset(session) do
      {:ok, changeset} -> {:ok, %{changeset: changeset}}
      {:error, message} -> {:error, message}
    end
  end

  # --- events ---

  @impl true
  def handle_event("approve", _params, socket) do
    case Reviewing.approve(socket.assigns.session) do
      {:ok, session} ->
        {:noreply, assign(socket, :session, session)}

      {:error, _error} ->
        {:noreply, put_flash(socket, :error, "can't approve: this Session has ended")}
    end
  end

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

  def handle_event("start_thread", %{"body" => body}, socket) do
    %{session: session, composer: %{anchor: anchor}} = socket.assigns

    case Reviewing.start_thread(session, anchor, body) do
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
    comment = Reviewing.get_comment!(id)

    case Reviewing.edit_draft(comment, body, comment.suggestion) do
      {:ok, _comment} ->
        {:noreply, socket |> assign(:editing, nil) |> load(socket.assigns.session)}

      {:error, error} ->
        {:noreply, put_flash(socket, :error, message(error))}
    end
  end

  def handle_event("discard_comment", %{"id" => id}, socket) do
    case Reviewing.discard_draft(Reviewing.get_comment!(id)) do
      :ok -> {:noreply, load(socket, socket.assigns.session)}
      {:error, error} -> {:noreply, put_flash(socket, :error, message(error))}
    end
  end

  def handle_event("hand_over_round", _params, socket) do
    case Reviewing.hand_over_round(socket.assigns.session) do
      {:ok, _round} -> {:noreply, assign(socket, composer: nil, editing: nil)}
      {:error, error} -> {:noreply, put_flash(socket, :error, message(error))}
    end
  end

  @impl true
  def handle_info(%Phoenix.Socket.Broadcast{}, socket) do
    {:noreply, load(socket, Reviewing.get_session!(socket.assigns.session.id))}
  end

  defp message(%{errors: errors}),
    do: Enum.map_join(errors, "; ", &(Map.get(&1, :message) || Exception.message(&1)))

  defp message(error), do: Exception.message(error)

  # --- what the page shows ---

  defp general_threads(threads), do: Enum.filter(threads, &(&1.kind in [:file, :review]))

  defp drafts(threads) do
    for thread <- threads, comment <- thread.comments, comment.round_id == nil, do: comment
  end

  # The Threads of `path` drawn after `line`: those anchored on the line their range ends at.
  defp threads_after(threads, path, line) do
    Enum.filter(threads, fn thread ->
      thread.kind == :lines and thread.path == path and
        thread.end_line == line_on(line, thread.side)
    end)
  end

  # Threads of `path` whose lines aren't in the diff (outside its hunks) show above its lines.
  defp unplaced_threads(threads, file) do
    Enum.filter(threads, fn thread ->
      thread.kind == :lines and thread.path == file.path and
        not Enum.any?(file.lines, &(thread.end_line == line_on(&1, thread.side)))
    end)
  end

  defp line_on(line, :old), do: line.old
  defp line_on(line, :new), do: line.new

  defp composer_after?(%{anchor: %{kind: :lines} = anchor}, path, line),
    do: anchor.path == path and anchor.end == line_on(line, anchor.side)

  defp composer_after?(_composer, _path, _line), do: false

  defp selected?(%{anchor: %{kind: :lines} = anchor}, path, line) do
    anchor.path == path and line_on(line, anchor.side) in anchor.start..anchor.end//1
  end

  defp selected?(_composer, _path, _line), do: false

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
        <div :if={Reviewing.outcome(@session) == nil} class="flex shrink-0 items-center gap-3">
          <span data-turn={@session.turn} class="badge badge-outline">
            {if @session.turn == :human, do: "Your Turn", else: "Agent's Turn"}
          </span>
          <button
            :if={@session.turn == :human and drafts(@threads) != []}
            class="btn btn-secondary"
            phx-click="hand_over_round"
          >
            Hand over {length(drafts(@threads))} {if length(drafts(@threads)) == 1,
              do: "Draft",
              else: "Drafts"}
          </button>
          <button class="btn btn-primary" phx-click="approve">Approve</button>
        </div>
        <span :if={Reviewing.outcome(@session) == :approved} class="badge badge-success badge-lg">
          Approved
        </span>
      </div>

      <section id="general" class="flex flex-col gap-1">
        <h2 class="text-sm font-semibold opacity-70">General</h2>
        <.thread :for={thread <- general_threads(@threads)} thread={thread} editing={@editing} />
        <.composer
          :if={@composer && @composer.anchor.kind in [:file, :review]}
          anchor={@composer.anchor}
        />
        <div :if={Reviewing.outcome(@session) == nil}>
          <button class="btn btn-ghost btn-sm" phx-click="comment_on_review">
            Comment on the Review
          </button>
        </div>
      </section>

      <div id="diff" class="flex flex-col gap-4">
        <.async_result :let={changeset} assign={@changeset}>
          <:loading><span class="loading loading-spinner"></span> Reading the changes</:loading>
          <:failed :let={{:error, message}}>
            <div role="alert" class="alert alert-error">{message}</div>
          </:failed>
          <p :if={changeset.files == []} class="opacity-70">There are no changes to review.</p>
          <section :for={file <- changeset.files} class="rounded-box border border-base-300">
            <h2 class="flex items-center border-b border-base-300 bg-base-200 px-3 py-2 font-mono text-sm">
              {file.path}
              <span :if={file.status != :modified} class="badge badge-sm ml-2">{file.status}</span>
              <button
                :if={Reviewing.outcome(@session) == nil}
                class="btn btn-ghost btn-xs ml-auto"
                phx-click="comment_on_file"
                phx-value-path={file.path}
                data-file-comment={file.path}
              >
                Comment on file
              </button>
            </h2>
            <p :if={file.binary?} class="px-3 py-2 text-sm opacity-70">Binary file</p>
            <.thread
              :for={thread <- unplaced_threads(@threads, file)}
              thread={thread}
              editing={@editing}
            />
            <div :if={not file.binary?} class="overflow-x-auto font-mono text-sm">
              <%= for line <- file.lines do %>
                <div
                  data-kind={line.kind}
                  class={[
                    line_class(line.kind),
                    selected?(@composer, file.path, line) && "ring-1 ring-warning"
                  ]}
                >
                  <.gutter file={file} line={line} side="old" session={@session} />
                  <.gutter file={file} line={line} side="new" session={@session} />
                  <span class="whitespace-pre pr-3">{prefix(line.kind)}{line.text}</span>
                </div>
                <.thread
                  :for={thread <- threads_after(@threads, file.path, line)}
                  thread={thread}
                  editing={@editing}
                />
                <.composer
                  :if={composer_after?(@composer, file.path, line)}
                  anchor={@composer.anchor}
                />
              <% end %>
            </div>
          </section>
        </.async_result>
      </div>
    </Layouts.app>
    """
  end

  attr :file, :map, required: true
  attr :line, :map, required: true
  attr :side, :string, required: true
  attr :session, :map, required: true

  # The line's number on one side, which starts a Thread there when clicked.
  defp gutter(assigns) do
    assigns =
      assign(
        assigns,
        :number,
        if(assigns.side == "old", do: assigns.line.old, else: assigns.line.new)
      )

    ~H"""
    <button
      :if={@number && Reviewing.outcome(@session) == nil}
      type="button"
      class="inline-block w-10 cursor-pointer select-none pr-2 text-right text-xs opacity-60 hover:opacity-100"
      data-anchor={"#{@file.path}:#{@side}:#{@number}"}
      phx-click="select_line"
      phx-value-path={@file.path}
      phx-value-side={@side}
      phx-value-line={@number}
    >
      {@number}
    </button>
    <span
      :if={@number == nil || Reviewing.outcome(@session) != nil}
      class="inline-block w-10 pr-2 text-right text-xs opacity-60 select-none"
    >
      {@number}
    </span>
    """
  end

  defp line_class(:added), do: "block bg-success/15"
  defp line_class(:removed), do: "block bg-error/15"
  defp line_class(:hunk), do: "block bg-info/10 px-3 opacity-70"
  defp line_class(_), do: "block"

  defp prefix(:added), do: "+"
  defp prefix(:removed), do: "-"
  defp prefix(:context), do: " "
  defp prefix(_), do: ""
end
