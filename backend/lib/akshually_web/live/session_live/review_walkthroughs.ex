defmodule AkshuallyWeb.SessionLive.ReviewWalkthroughs do
  @moduledoc """
  Attached Walkthrough coordination for Review Sessions in `AkshuallyWeb.SessionLive.Show`:
  the horizontal view switcher between the Changeset and each attached Walkthrough (`W1`, `W2`, …),
  Round 1 overview Walkthrough default landing vs. Round 2+ stay-put, and "View in diff"
  jump navigation.
  """

  use AkshuallyWeb, :html

  import Phoenix.LiveView, only: [push_event: 3]

  alias Akshually.Reviewing
  alias Akshually.Reviewing.Session
  alias Akshually.Reviewing.Thread
  alias AkshuallyWeb.SessionLive.FileViewer
  alias AkshuallyWeb.SessionLive.Threads
  alias AkshuallyWeb.SessionLive.WalkthroughThreads
  alias AkshuallyWeb.SessionLive.WalkthroughView

  @type socket :: Phoenix.LiveView.Socket.t()
  @type mode :: :diff | {:walkthrough, String.t()}

  @doc """
  Loads attached Walkthroughs for a Review `session`. On Round 1 (no Rounds handed over yet),
  lands on the first overview Walkthrough if one is attached; on Round 2+, starts on `:diff`.
  """
  @spec init(socket(), Session.t()) :: socket()
  def init(socket, %Session{} = session) do
    walkthroughs = Reviewing.walkthroughs(session)
    overview = if not Reviewing.has_rounds?(session), do: overview_walkthrough(walkthroughs)

    socket = assign(socket, :walkthroughs, walkthroughs)

    if overview do
      socket
      |> assign(:review_mode, {:walkthrough, overview.id})
      |> WalkthroughView.open(overview, session)
      |> sync_active()
    else
      socket
      |> assign(:review_mode, :diff)
      |> assign(
        walkthrough: nil,
        active_step_id: nil,
        pointer_expansions: %{},
        resolved_pointers: []
      )
    end
  end

  @doc """
  Reloads attached Walkthroughs after a Session broadcast. Keeps the human on their current
  view on Round 2+ (and whenever they already had Walkthroughs); lands on a newly arrived
  Round 1 overview Walkthrough when the Session had none before.
  """
  @spec reload(socket(), Session.t()) :: socket()
  def reload(socket, %Session{} = session) do
    previous = socket.assigns[:walkthroughs] || []
    walkthroughs = Reviewing.walkthroughs(session)
    socket = assign(socket, :walkthroughs, walkthroughs)
    reload_in_mode(socket, session, previous, walkthroughs)
  end

  defp reload_in_mode(
         %{assigns: %{review_mode: {:walkthrough, id}}} = socket,
         session,
         _previous,
         walkthroughs
       ) do
    case Enum.find(walkthroughs, &(&1.id == id)) do
      nil -> assign(socket, :review_mode, :diff)
      wt -> WalkthroughView.reload_walkthrough(socket, wt, session)
    end
  end

  defp reload_in_mode(
         %{assigns: %{review_mode: :diff}} = socket,
         session,
         [],
         walkthroughs
       ) do
    overview = if not Reviewing.has_rounds?(session), do: overview_walkthrough(walkthroughs)

    if overview do
      socket
      |> assign(:review_mode, {:walkthrough, overview.id})
      |> WalkthroughView.open(overview, session)
      |> sync_active()
    else
      socket
    end
  end

  defp reload_in_mode(socket, _session, _previous, _walkthroughs), do: socket

  @doc "Switches the Review Session between `:diff` and a specific attached Walkthrough (`W1`, …)."
  @spec select_view(socket(), String.t()) :: socket()
  def select_view(socket, "diff"), do: assign(socket, :review_mode, :diff)

  def select_view(socket, label) when is_binary(label) do
    walkthroughs = socket.assigns[:walkthroughs] || []

    case Enum.find(walkthroughs, &(Reviewing.walkthrough_id(&1) == label)) do
      nil ->
        socket

      wt ->
        socket
        |> assign(:review_mode, {:walkthrough, wt.id})
        |> WalkthroughView.open(wt, socket.assigns.session)
        |> sync_active()
    end
  end

  @doc "Switches to the Changeset view, reveals `path`, and scrolls to the pointed line."
  @spec jump_to_diff(socket(), String.t(), String.t(), String.t()) :: socket()
  def jump_to_diff(socket, path, side, line) do
    socket
    |> assign(:review_mode, :diff)
    |> FileViewer.reveal(path)
    |> push_event("scroll_to_diff", %{path: path, side: side, line: line})
  end

  @doc "Switches to the Changeset view, reveals the Thread's file if needed, and scrolls to `thread_id`."
  @spec jump_to_thread(socket(), String.t()) :: socket()
  def jump_to_thread(socket, thread_id) do
    threads = socket.assigns[:threads] || []

    case Enum.find(threads, &(&1.id == thread_id)) do
      nil ->
        assign(socket, :review_mode, :diff)

      thread ->
        socket
        |> assign(:review_mode, :diff)
        |> maybe_reveal_thread_file(thread)
        |> push_event("visit_thread", %{id: Threads.dom_id(thread)})
    end
  end

  defp maybe_reveal_thread_file(socket, %{kind: :lines, path: path}),
    do: FileViewer.reveal(socket, path)

  defp maybe_reveal_thread_file(socket, _other), do: socket

  @doc "Syncs the active Walkthrough's updated Step visited state back into `@walkthroughs`."
  @spec sync_active(socket()) :: socket()
  def sync_active(%{assigns: %{walkthrough: nil}} = socket), do: socket

  def sync_active(%{assigns: %{walkthrough: active, walkthroughs: walkthroughs}} = socket)
      when is_list(walkthroughs) do
    updated = Enum.map(walkthroughs, fn wt -> if wt.id == active.id, do: active, else: wt end)
    assign(socket, :walkthroughs, updated)
  end

  def sync_active(socket), do: socket

  @doc "Re-resolves active Walkthrough pointers when the Review's Changeset finishes loading or reloads."
  @spec changeset_updated(socket()) :: socket()
  def changeset_updated(%{assigns: %{review_mode: {:walkthrough, _id}}} = socket) do
    WalkthroughView.refresh_pointers(socket)
  end

  def changeset_updated(socket), do: socket

  @doc "Whether a Walkthrough view (rather than the Changeset) is currently shown."
  @spec active?(mode()) :: boolean()
  def active?({:walkthrough, _id}), do: true
  def active?(_mode), do: false

  @doc "Groups attached Walkthroughs that were triggered by a Thread by `requested_by_thread_id`."
  @spec by_thread([Reviewing.Walkthrough.t()]) :: %{String.t() => [Reviewing.Walkthrough.t()]}
  def by_thread(walkthroughs) do
    walkthroughs
    |> Enum.filter(&(&1.requested_by_thread_id != nil))
    |> Enum.group_by(& &1.requested_by_thread_id)
  end

  @doc "Computes Walkthrough Thread partitions and link maps for `Show.render/1`."
  @spec view_assigns(map()) :: keyword()
  def view_assigns(assigns) do
    [
      wt_threads: WalkthroughThreads.partition(assigns.threads, assigns.walkthrough),
      walkthroughs_by_thread: by_thread(assigns.walkthroughs),
      requested_by_thread: requested_by_thread(assigns.walkthrough, assigns.threads)
    ]
  end

  @doc "The Thread that triggered `walkthrough`, if any, looked up in `threads`."
  @spec requested_by_thread(Reviewing.Walkthrough.t() | nil, [Thread.t()]) :: Thread.t() | nil
  def requested_by_thread(%{requested_by_thread_id: id}, threads) when is_binary(id),
    do: Enum.find(threads, &(&1.id == id))

  def requested_by_thread(_walkthrough, _threads), do: nil

  attr :walkthrough, Reviewing.Walkthrough, default: nil
  attr :active_step_id, :string, default: nil
  attr :resolved_pointers, :list, required: true
  attr :session, Session, required: true
  attr :wt_threads, :map, required: true
  attr :requested_by_thread, Thread, default: nil
  attr :composer, :map, default: nil
  attr :editing, :string, default: nil

  @doc "The attached Walkthrough panel inside a Review Session: Outdated Threads, Walkthrough Threads, and Stepper."
  @spec walkthrough_panel(map()) :: Phoenix.LiveView.Rendered.t()
  def walkthrough_panel(assigns) do
    ~H"""
    <div class="space-y-4">
      <AkshuallyWeb.SessionLive.Sections.outdated
        threads={@wt_threads.outdated}
        editing={@editing}
        session={@session}
      />

      <AkshuallyWeb.SessionLive.WalkthroughThreads.walkthrough_threads
        threads={@wt_threads.walkthrough}
        walkthrough={@walkthrough}
        requested_by_thread={@requested_by_thread}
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
    """
  end

  attr :walkthroughs, :list, required: true
  attr :review_mode, :any, required: true

  @doc "The Review Session horizontal view switcher between the Changeset and each attached Walkthrough."
  @spec mode_switcher(map()) :: Phoenix.LiveView.Rendered.t()
  def mode_switcher(assigns) do
    ~H"""
    <nav
      id="review-mode-switcher"
      aria-label="Review views"
      class="rounded-box border border-base-300 bg-base-100 p-3"
    >
      <ul class="flex flex-wrap items-center gap-2">
        <li>
          <button
            type="button"
            data-review-view="diff"
            aria-current={if @review_mode == :diff, do: "page"}
            phx-click="select_review_view"
            phx-value-view="diff"
            class={mode_button_class(@review_mode == :diff)}
          >
            Diff
          </button>
        </li>
        <li :for={wt <- @walkthroughs} class="min-w-0 max-w-xs">
          <% label = Reviewing.walkthrough_id(wt) %>
          <% visited = Enum.count(wt.steps, & &1.visited) %>
          <% total = length(wt.steps) %>
          <% active? = @review_mode == {:walkthrough, wt.id} %>
          <button
            type="button"
            data-review-view={label}
            aria-current={if active?, do: "page"}
            title={wt.title}
            phx-click="select_review_view"
            phx-value-view={label}
            class={mode_button_class(active?, "max-w-full justify-start gap-2")}
          >
            <span class="shrink-0 font-mono text-xs text-base-content/70">{label}</span>
            <span class="min-w-0 truncate">{wt.title}</span>
            <span data-walkthrough-progress class="badge badge-outline badge-xs shrink-0">
              {visited}/{total}
            </span>
          </button>
        </li>
      </ul>
    </nav>
    """
  end

  defp mode_button_class(active?, extra \\ nil) do
    ["btn btn-sm", extra, if(active?, do: "btn-active", else: "btn-ghost")]
  end

  defp overview_walkthrough(walkthroughs) do
    Enum.find(walkthroughs, &(Map.get(&1, :requested_by_thread_id) == nil))
  end
end
