defmodule AkshuallyWeb.SessionLive.Reloading do
  @moduledoc """
  What keeps a Session's page in step with a Changeset that changes under it, for
  `AkshuallyWeb.SessionLive.Show`.

  While it is the human's Turn the page checks the disk every few seconds. A change is only
  offered, as a banner with a Reload button: what the human is reading is never replaced
  unasked. The Changeset is replaced when the human reloads, or when the agent asks for review
  again (its `review` call), with the Threads moved to where their code now is or marked
  Outdated (`Akshually.Reviewing.reanchor/2`, which says so to the page).

  The page shows the full Changeset or, once a Round was handed over, only what changed since
  it. Threads are anchored in the full Changeset: in the changes since the last Round, a new
  line is the same line, but an old line is the Round's code, so only Threads on new lines are
  placed in that view.
  """

  use Phoenix.Component

  import Phoenix.LiveView

  alias Akshually.PullRequestWatch
  alias Akshually.Reviewing
  alias AkshuallyWeb.SessionLive.FileDiff
  alias AkshuallyWeb.SessionLive.Searching
  alias Phoenix.LiveView.AsyncResult

  # How often the disk is looked at while it is the human's Turn.
  @disk_check_ms 3_000

  @doc "The page starts out showing the full Changeset, with nothing on offer, and starts checking."
  @spec init(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def init(socket) do
    if connected?(socket), do: schedule()

    assign(socket,
      offered: false,
      view: :full,
      generation: nil,
      loading_generation: nil,
      since_available: false,
      base_available: false,
      forge_etag: nil,
      forge_seen: false,
      disk_check_running: false,
      pull_request_state: :open
    )
  end

  @doc """
  Called whenever the Session was read again: an offer made for the human's Turn is withdrawn
  once the Turn is the agent's (its next `review` refreshes the Changeset anyway), and the
  changes since the last Round are on offer once there is a Round to compare with.
  """
  @spec settle(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def settle(socket) do
    session = socket.assigns.session

    socket
    |> assign(
      since_available: Reviewing.last_round_tree(session) != nil,
      base_available: Reviewing.session_base?(session)
    )
    |> assign(:offered, socket.assigns.offered and (checking?(session) or watching?(session)))
    |> take_forge_status()
  end

  # The backend watches every open Pull Request (`Akshually.PullRequestWatch`) and says what
  # it finds on the Session's topic; the page starts from what it found so far.
  defp take_forge_status(%{assigns: %{forge_seen: false, session: session}} = socket) do
    if connected?(socket) and watching?(session) do
      socket |> forge_watched(PullRequestWatch.status(session.id)) |> assign(:forge_seen, true)
    else
      socket
    end
  end

  defp take_forge_status(socket), do: socket

  @doc "The backend's watch of the Pull Request found something: a push is offered, a merge or close said."
  @spec forge_watched(Phoenix.LiveView.Socket.t(), PullRequestWatch.status()) ::
          Phoenix.LiveView.Socket.t()
  def forge_watched(socket, %{pushed?: pushed?, state: state}),
    do: assign(socket, offered: socket.assigns.offered or pushed?, pull_request_state: state)

  @doc """
  Asks the Forge now, off the page's process, whether the Pull Request was pushed to, merged
  or closed. Nothing is asked of a Window that isn't on an open Pull Request.
  """
  @spec check_forge(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def check_forge(socket) do
    %{session: session, forge_etag: etag} = socket.assigns

    if watching?(session) do
      start_async(socket, :check_forge, fn -> Reviewing.check_pull_request(session, etag) end)
    else
      socket
    end
  end

  @doc """
  What the Forge answered: a push is offered as a reload, and a merged or closed Pull Request
  is said so. A poll that failed (offline, rate limited) changes nothing: the next one is the
  retry.
  """
  @spec forge_checked(Phoenix.LiveView.Socket.t(), term()) :: Phoenix.LiveView.Socket.t()
  def forge_checked(socket, {:ok, {:ok, %{pushed?: pushed?, state: state}, etag}}) do
    assign(socket, offered: pushed?, pull_request_state: state, forge_etag: etag)
  end

  def forge_checked(socket, _unchanged_or_failed), do: socket

  @doc """
  Reads the Changeset in the view chosen, off the page's process. The one shown stays on
  screen, marked loading, until the new one lands (`changeset_loaded/2`).
  """
  @spec load_changeset(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def load_changeset(socket) do
    %{session: session, view: view} = socket.assigns
    generation = System.unique_integer([:positive, :monotonic])

    socket
    |> assign(
      loading_generation: generation,
      changeset: loading(socket.assigns[:changeset]),
      viewed: loading(socket.assigns[:viewed])
    )
    |> start_async(:changeset, fn ->
      case Reviewing.changeset(session, view) do
        {:ok, changeset} ->
          {:ok, generation, changeset, Reviewing.viewed_paths(session, changeset)}

        {:error, message} ->
          {:error, generation, message}
      end
    end)
  end

  defp loading(%AsyncResult{} = result), do: AsyncResult.loading(result)
  defp loading(nil), do: AsyncResult.loading()

  @doc """
  The Changeset arrived. It gets a generation of its own: what is coloured or rendered for
  it, and the placeholders waiting for it, carry that number, so nothing made for an earlier
  Changeset is ever drawn into this one. Search runs again over the new lines. A Changeset
  that can't be read replaces the one shown, so a view that was not loaded is not passed off
  as the one chosen.
  """
  @spec changeset_loaded(Phoenix.LiveView.Socket.t(), term()) :: Phoenix.LiveView.Socket.t()
  def changeset_loaded(socket, {:ok, {:ok, generation, changeset, viewed}}) do
    if generation == socket.assigns.loading_generation do
      socket
      |> assign(
        generation: generation,
        changeset: AsyncResult.ok(socket.assigns.changeset, changeset),
        viewed: AsyncResult.ok(socket.assigns.viewed, viewed)
      )
      |> Searching.refresh()
    else
      socket
    end
  end

  def changeset_loaded(socket, {:ok, {:error, generation, message}}) do
    if generation == socket.assigns.loading_generation,
      do: changeset_failed(socket, {:error, message}),
      else: socket
  end

  def changeset_loaded(socket, {:exit, reason}),
    do:
      changeset_failed(
        socket,
        {:error, "can't read the changes: #{Exception.format_exit(reason)}"}
      )

  defp changeset_failed(socket, error) do
    assign(socket,
      generation: nil,
      changeset: AsyncResult.failed(AsyncResult.loading(), error),
      viewed: AsyncResult.failed(AsyncResult.loading(), error)
    )
  end

  # LiveView drops the result of an async started again under its key before it finished, so a
  # check slower than the interval would never be heard: the timer waits for the one running.
  @doc "The timer ran: look at the disk unless a check is still running, and again later."
  @spec tick(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def tick(socket) do
    schedule()
    if socket.assigns.disk_check_running, do: socket, else: check(socket)
  end

  @doc "Looks at the disk off the page's process, when there is a change to offer."
  @spec check(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def check(socket) do
    %{session: session, changeset: changeset, view: view} = socket.assigns

    # In the view shown, to compare like with like.
    if checking?(session) and changeset.ok? do
      shown = changeset.result.tree

      socket
      |> assign(:disk_check_running, true)
      |> start_async(:check_disk, fn -> disk_change(session, view, shown) end)
    else
      socket
    end
  end

  # The tree of the work is cheap to read: only when it is not the one shown is the Changeset
  # read again, because the tree has the untracked files a Session may exclude, and only a
  # change in the files shown is worth a reload.
  defp disk_change(session, view, shown) do
    case Reviewing.work_tree(session) do
      {:ok, ^shown} ->
        {:ok, :unchanged}

      {:ok, tree} when is_binary(tree) ->
        with {:ok, fresh} <- Reviewing.changeset(session, view), do: {:ok, {:files, fresh.files}}

      other ->
        other
    end
  end

  @doc "What the disk check found: offers a reload when the files shown would change."
  @spec checked(Phoenix.LiveView.Socket.t(), term()) :: Phoenix.LiveView.Socket.t()
  def checked(socket, {:ok, {:ok, :unchanged}}),
    do: assign(socket, offered: false, disk_check_running: false)

  def checked(socket, {:ok, {:ok, {:files, files}}}) do
    %{session: session, changeset: changeset} = socket.assigns

    assign(socket,
      offered: checking?(session) and changeset.ok? and files != changeset.result.files,
      disk_check_running: false
    )
  end

  # A repository that went away or broke has nothing to offer.
  def checked(socket, _failed), do: assign(socket, :disk_check_running, false)

  @doc "The human asked for the reload: Threads follow their code, and the page is told once done."
  @spec reload(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def reload(socket) do
    session = socket.assigns.session
    start_async(socket, :reload, fn -> reload_session(session) end)
  end

  @doc "Reloading failed."
  @spec reloaded(Phoenix.LiveView.Socket.t(), term()) :: Phoenix.LiveView.Socket.t()
  def reloaded(socket, {:ok, :ok}), do: socket

  def reloaded(socket, _failed),
    do: put_flash(socket, :error, "can't reload the changes: the work can't be read")

  @doc """
  The Changeset changed under the page (`by` says who made it: the `:human` by a reload or the
  `:agent` by a `review` call): shows the new one. The agent's call also shows what changed
  since the last Round, as the Rust app does, when there was a Round.
  """
  @spec changed(Phoenix.LiveView.Socket.t(), :human | :agent) :: Phoenix.LiveView.Socket.t()
  def changed(socket, by) do
    session = socket.assigns.session

    view =
      cond do
        by == :agent and Reviewing.last_round_tree(session) != nil -> :since_last_round
        by == :agent -> :full
        true -> socket.assigns.view
      end

    socket
    |> assign(session: session, view: view, offered: false, forge_etag: nil)
    |> redraw()
  end

  @doc """
  Rounds the agent never got were withdrawn (the human took the Turn back): the changes
  since the last Round are now those since the one before it, or, with none left, no longer
  on offer and the page goes back to the full Changeset.
  """
  @spec rewound(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def rewound(%{assigns: %{view: :since_last_round}} = socket) do
    if Reviewing.last_round_tree(socket.assigns.session) == nil,
      do: socket |> assign(:view, :full) |> redraw(),
      else: redraw(socket)
  end

  def rewound(socket), do: socket

  @doc """
  A page opened once a Round was handed over starts on the changes since it, as the Rust app
  did, and the changes since the last Round are the ones since the Round just handed over
  after the human hands over another.
  """
  @spec start_view(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def start_view(%{assigns: %{since_available: true}} = socket),
    do: assign(socket, :view, :since_last_round)

  def start_view(socket), do: socket

  @doc "The human handed over a Round: the changes shown, if since the last Round, are redrawn."
  @spec handed_over(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def handed_over(%{assigns: %{view: :since_last_round}} = socket) do
    socket
    |> assign(:session, Reviewing.get_session!(socket.assigns.session.id))
    |> redraw()
  end

  def handed_over(socket), do: socket

  @doc "The human chose which changes to see."
  @spec show(Phoenix.LiveView.Socket.t(), String.t()) :: Phoenix.LiveView.Socket.t()
  def show(socket, "since_last_round") when socket.assigns.since_available,
    do: socket |> assign(:view, :since_last_round) |> redraw()

  def show(socket, "full"), do: socket |> assign(:view, :full) |> redraw()

  def show(socket, "whole_branch") when socket.assigns.base_available,
    do: socket |> assign(:view, :whole_branch) |> redraw()

  def show(socket, _other), do: socket

  # Nothing drawn so far belongs to the Changeset about to arrive.
  defp redraw(socket) do
    for {path, _rendered} <- socket.assigns.rendered,
        do: send_update(FileDiff, id: "file-" <> path, rendered: nil)

    socket
    |> assign(requested: MapSet.new(), rendered: %{})
    |> load_changeset()
  end

  @doc "The tree of the Changeset on screen, which a Round handed over now is compared against."
  @spec shown_tree(Phoenix.LiveView.Socket.t()) :: String.t() | nil
  def shown_tree(%{assigns: %{changeset: %{ok?: true, result: changeset}}}), do: changeset.tree
  def shown_tree(_socket), do: nil

  @doc """
  The Threads the view shows in the diff. Threads are anchored in the Changeset since the
  Session base (or the whole of the work), so only their new-side lines are the same in the
  changes since the last Round and in the whole branch, whose old side is not the same code.
  """
  @spec placed([map()], :full | :since_last_round | :whole_branch) :: [map()]
  def placed(threads, :full), do: threads
  def placed(threads, _other_view), do: Enum.filter(threads, &(&1.side != :old))

  # Only a Session waiting on the human is looked at: during the agent's Turn nothing is
  # offered, because its next `review` brings the new Changeset.
  # A Pull Request has no disk to look at (its pushes are looked for from the Forge).
  defp checking?(session),
    do: session.source == :local and session.ending == nil and session.turn == :human

  defp reload_session(%{source: :pull_request} = session),
    do: Reviewing.reload_pull_request(session, :human)

  defp reload_session(session), do: Reviewing.reanchor(session, :human)

  defp watching?(session), do: session.source == :pull_request and session.ending == nil

  defp schedule do
    Process.send_after(
      self(),
      :tick_disk,
      Application.get_env(:akshually, :disk_check_ms, @disk_check_ms)
    )
  end

  attr :offered, :boolean, required: true
  attr :view, :atom, required: true
  attr :since_available, :boolean, required: true
  attr :base_available, :boolean, default: false
  attr :source, :atom, default: :local
  attr :pull_request_state, :atom, default: :open

  @doc "The banner offering a reload, and the choice of which changes to see."
  @spec bar(map()) :: Phoenix.LiveView.Rendered.t()
  def bar(assigns) do
    ~H"""
    <div
      :if={@pull_request_state != :open}
      data-pull-request-state={@pull_request_state}
      role="status"
      class="alert alert-warning"
    >
      This Pull Request was {@pull_request_state} on its Forge. Your Threads and Drafts are kept.
    </div>
    <div :if={@offered} data-reload-offer role="alert" class="alert alert-info flex justify-between">
      <span :if={@source == :local}>The work changed on disk.</span>
      <span :if={@source == :pull_request}>New commits were pushed to the Pull Request.</span>
      <button class="btn btn-sm" phx-click="reload">Reload</button>
    </div>
    <div
      :if={@since_available or @base_available}
      class="join"
      role="group"
      aria-label="Changes shown"
    >
      <button
        :for={{view, label} <- views(@since_available, @base_available)}
        class={["btn btn-sm join-item", @view == view && "btn-active"]}
        aria-pressed={to_string(@view == view)}
        phx-click="show_changes"
        phx-value-view={view}
      >
        {label}
      </button>
    </div>
    """
  end

  # The changes on offer, in the order of the buttons: since the last Round, once there is one;
  # all of what the review is about, which is what changed since `start` when it left a Session
  # base; and then the whole branch.
  defp views(since_last_round?, base?) do
    [
      since_last_round? && {:since_last_round, "Since last Round"},
      {:full, if(base?, do: "Since Session base", else: "Everything")},
      base? && {:whole_branch, "Whole branch"}
    ]
    |> Enum.filter(& &1)
  end
end
