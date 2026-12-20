defmodule AkshuallyWeb.SessionLive.WalkthroughView do
  @moduledoc """
  The focused Stepper for a Walkthrough: ordered Step list with visited progress in the
  left column, one Step at a time in the main pane with sanitized markdown prose, live
  syntax-highlighted code pointers with expandable context, and Previous/Next + keyboard
  navigation.
  """

  use AkshuallyWeb, :html

  import AkshuallyWeb.ThreadComponents, only: [markdown_body: 1]
  import Phoenix.LiveView, only: [connected?: 1, start_async: 3]

  alias Akshually.Reviewing
  alias Akshually.Reviewing.Session
  alias Akshually.Reviewing.Walkthrough
  alias AkshuallyWeb.SessionLive.WalkthroughPointerView
  alias AkshuallyWeb.SessionLive.WalkthroughThreads
  alias Phoenix.LiveView.AsyncResult

  @type socket :: Phoenix.LiveView.Socket.t()

  # Default lines of context shown above/below a pointer's target range, and expansion increment.
  @default_context 5
  @expand_lines 10

  @doc "Loads the Walkthrough for `session`, selects the first Step, and marks it visited."
  @spec init(socket(), Session.t()) :: socket()
  def init(socket, %Session{} = session) do
    open(socket, Reviewing.walkthrough(session), session)
  end

  @doc "Opens `walkthrough` in the Stepper, selects its first Step, marks it visited, and resolves its pointers."
  @spec open(socket(), Walkthrough.t() | nil, Session.t()) :: socket()
  def open(socket, walkthrough, %Session{} = session) do
    first_step = walkthrough && List.first(walkthrough.steps)
    walkthrough = maybe_mark_visited(walkthrough, first_step)
    active_id = first_step && first_step.step_id

    socket
    |> assign(:walkthrough, walkthrough)
    |> assign(:active_step_id, active_id)
    |> assign(:pointer_expansions, %{})
    |> resolve_active_pointers(session)
  end

  @doc "Reloads the Walkthrough after a Session broadcast, keeping the active Step when possible."
  @spec reload(socket(), Session.t()) :: socket()
  def reload(socket, %Session{} = session) do
    reload_walkthrough(socket, Reviewing.walkthrough(session), session)
  end

  @doc "Reloads `walkthrough` in the Stepper, preserving the active Step when it still exists."
  @spec reload_walkthrough(socket(), Walkthrough.t() | nil, Session.t()) :: socket()
  def reload_walkthrough(socket, walkthrough, %Session{} = session) do
    active_id = socket.assigns[:active_step_id]

    active_id =
      if walkthrough && Enum.any?(walkthrough.steps, &(&1.step_id == active_id)) do
        active_id
      else
        walkthrough && walkthrough.steps |> List.first() |> then(&(&1 && &1.step_id))
      end

    socket
    |> assign(:walkthrough, walkthrough)
    |> assign(:active_step_id, active_id)
    |> resolve_active_pointers(session)
  end

  @doc "Re-resolves the active Step's code pointers against the current Session and Changeset."
  @spec refresh_pointers(socket()) :: socket()
  def refresh_pointers(%{assigns: %{walkthrough: nil}} = socket), do: socket

  def refresh_pointers(socket) do
    resolve_active_pointers(socket, socket.assigns.session, force: true)
  end

  @doc "Applies the result of async pointer resolution, dropping stale in-flight results."
  @spec pointers_resolved(socket(), {:ok, {reference(), [map()]}} | {:exit, term()}) :: socket()
  def pointers_resolved(socket, {:ok, {ref, resolved}}) do
    if socket.assigns[:pointer_request_ref] == ref do
      assign(socket, :resolved_pointers, resolved)
    else
      socket
    end
  end

  def pointers_resolved(socket, {:exit, _reason}), do: socket

  @doc "Selects the Step with `step_id`, marks it visited, and resolves its code pointers."
  @spec select_step(socket(), String.t()) :: socket()
  def select_step(socket, step_id) do
    walkthrough = socket.assigns.walkthrough

    case walkthrough && Enum.find(walkthrough.steps, &(&1.step_id == step_id)) do
      nil ->
        socket

      step ->
        walkthrough = maybe_mark_visited(walkthrough, step)

        socket
        |> assign(:walkthrough, walkthrough)
        |> assign(:active_step_id, step.step_id)
        |> assign(:pointer_expansions, %{})
        |> resolve_active_pointers(socket.assigns.session)
    end
  end

  @doc "Moves to the previous or next Step in order."
  @spec step_nav(socket(), :previous | :next) :: socket()
  def step_nav(socket, direction) do
    steps = (socket.assigns.walkthrough && socket.assigns.walkthrough.steps) || []

    case adjacent_step(steps, socket.assigns.active_step_id, direction) do
      nil -> socket
      step -> select_step(socket, step.step_id)
    end
  end

  defp adjacent_step(steps, active_id, direction) do
    with idx when is_integer(idx) <- Enum.find_index(steps, &(&1.step_id == active_id)),
         next_idx when next_idx >= 0 and next_idx < length(steps) <-
           if(direction == :previous, do: idx - 1, else: idx + 1) do
      Enum.at(steps, next_idx)
    else
      _ -> nil
    end
  end

  @doc "Expands surrounding context lines above or below the code pointer at string `index`."
  @spec expand_pointer_param(socket(), String.t(), String.t()) :: socket()
  def expand_pointer_param(socket, index, direction) do
    dir = if direction == "above", do: :above, else: :below

    case Integer.parse(index) do
      {idx, ""} when idx >= 0 -> expand_pointer(socket, idx, dir)
      _invalid -> socket
    end
  end

  @doc "Expands surrounding context lines above or below the code pointer at `index`."
  @spec expand_pointer(socket(), non_neg_integer(), :above | :below) :: socket()
  def expand_pointer(socket, index, direction) when direction in [:above, :below] do
    expansions = socket.assigns.pointer_expansions
    current = Map.get(expansions, index, %{above: @default_context, below: @default_context})
    updated = Map.update!(current, direction, &(&1 + @expand_lines))

    socket
    |> assign(:pointer_expansions, Map.put(expansions, index, updated))
    |> resolve_active_pointers(socket.assigns.session)
  end

  attr :walkthrough, Walkthrough, default: nil
  attr :active_step_id, :string, default: nil
  attr :resolved_pointers, :list, required: true
  attr :session, Session, required: true
  attr :partitioned, :map, required: true
  attr :composer, :map, default: nil
  attr :editing, :string, default: nil

  @doc "The Walkthrough Stepper: Step sidebar with visited progress and the active Step pane."
  @spec stepper(map()) :: Phoenix.LiveView.Rendered.t()
  def stepper(assigns) do
    steps = (assigns.walkthrough && assigns.walkthrough.steps) || []
    active = Enum.find(steps, &(&1.step_id == assigns.active_step_id)) || List.first(steps)
    active_index = active && Enum.find_index(steps, &(&1.step_id == active.step_id))
    visited_count = Enum.count(steps, & &1.visited)
    open? = Reviewing.outcome(assigns.session) == nil
    wt_id = assigns.walkthrough && Reviewing.walkthrough_id(assigns.walkthrough)
    step_threads = (active && Map.get(assigns.partitioned.by_step, active.step_id, [])) || []

    {threads_by_pointer, unplaced_line_threads} =
      WalkthroughPointerView.assign_line_threads(
        assigns.resolved_pointers,
        step_line_threads(assigns.partitioned.by_step_lines, active)
      )

    composer_pointer =
      active &&
        WalkthroughPointerView.composer_pointer_index(
          assigns.composer,
          assigns.resolved_pointers,
          wt_id,
          active.step_id
        )

    assigns =
      assign(assigns,
        steps: steps,
        active: active,
        active_index: active_index,
        total_steps: length(steps),
        visited_count: visited_count,
        open?: open?,
        wt_id: wt_id,
        step_threads: step_threads,
        threads_by_pointer: threads_by_pointer,
        unplaced_line_threads: unplaced_line_threads,
        composer_pointer: composer_pointer
      )

    ~H"""
    <div
      :if={@walkthrough && @active}
      id="walkthrough-stepper"
      phx-hook=".WalkthroughKeys"
      class="grid grid-cols-1 gap-4 lg:grid-cols-[18rem_minmax(0,1fr)]"
    >
      <%!-- lg:max-h-[calc(100vh-2rem)] pairs with lg:top-4: 1rem top offset + 1rem bottom breathing room. --%>
      <aside
        id="walkthrough-steps"
        aria-label="Walkthrough steps"
        class="min-w-0 rounded-box border border-base-300 bg-base-100 p-3 self-start lg:sticky lg:top-4 lg:max-h-[calc(100vh-2rem)] lg:overflow-y-auto"
      >
        <div class="mb-2 flex items-center justify-between gap-2">
          <h2 class="text-sm font-semibold text-base-content/70">Steps</h2>
          <span data-step-progress class="text-xs font-semibold text-base-content/70">
            {@visited_count} of {@total_steps}
          </span>
        </div>
        <%!-- flex-col instead of daisyUI .menu because .menu's grid layout conflicts with wrapping multi-line buttons. --%>
        <ul class="flex flex-col gap-1">
          <li :for={step <- @steps} class="min-w-0">
            <button
              type="button"
              data-step-item={step.step_id}
              data-visited={to_string(step.visited)}
              aria-current={if step.step_id == @active.step_id, do: "step"}
              phx-click="select_step"
              phx-value-step={step.step_id}
              class={[
                "flex w-full min-w-0 cursor-pointer items-start gap-2 rounded-field px-3 py-2 text-left text-sm transition-colors focus-visible:outline-2 focus-visible:outline-primary",
                if(step.step_id == @active.step_id,
                  do: "bg-neutral text-neutral-content",
                  else: "hover:bg-base-content/10"
                )
              ]}
            >
              <span class="flex size-5 shrink-0 items-center justify-center text-xs font-mono">
                <%= if step.visited do %>
                  <.icon name="hero-check" class="size-4" />
                <% else %>
                  {step.position}
                <% end %>
              </span>
              <span class="min-w-0 flex-1 whitespace-normal break-words">{step.title}</span>
            </button>
          </li>
        </ul>
      </aside>

      <article
        id="walkthrough-step"
        data-step-id={@active.step_id}
        class="min-w-0 space-y-4"
      >
        <div class="rounded-box border border-base-300 bg-base-100 p-3 space-y-3">
          <div>
            <p class="text-xs font-semibold text-base-content/70">
              Step {@active.position} of {@total_steps}
            </p>
            <h2 class="text-base font-semibold">{@active.title}</h2>
          </div>
          <.markdown_body
            :if={@active.body != ""}
            id={"walkthrough-step-body-#{body_key(@walkthrough, @active)}"}
            phx-hook="MermaidDiagrams"
            phx-update="ignore"
            data-mermaid-body
            body={@active.body}
            class="text-sm"
          />
        </div>

        <WalkthroughPointerView.code_pointer
          :for={{resolved, index} <- Enum.with_index(@resolved_pointers)}
          resolved={resolved}
          index={index}
          wt_id={@wt_id}
          step_id={@active.step_id}
          line_threads={Map.get(@threads_by_pointer, index, [])}
          composer={if @composer_pointer == index, do: @composer}
          editing={@editing}
          open?={@open?}
        />

        <WalkthroughThreads.line_threads
          :if={@unplaced_line_threads != []}
          threads={@unplaced_line_threads}
          editing={@editing}
          open?={@open?}
        />

        <WalkthroughThreads.step_threads
          threads={@step_threads}
          walkthrough={@walkthrough}
          step_id={@active.step_id}
          composer={@composer}
          editing={@editing}
          open?={@open?}
        />

        <nav
          aria-label="Step navigation"
          class="flex items-center justify-between gap-3 pt-2"
        >
          <button
            type="button"
            data-step-nav="previous"
            class="btn btn-sm"
            phx-click="step_nav"
            phx-value-direction="previous"
            disabled={@active_index == 0}
          >
            <.icon name="hero-chevron-left" class="size-4" /> Previous
          </button>
          <span class="text-xs text-base-content/70">
            <kbd class="kbd kbd-sm">←</kbd> / <kbd class="kbd kbd-sm">→</kbd> to step
          </span>
          <button
            type="button"
            data-step-nav="next"
            class="btn btn-primary btn-sm"
            phx-click="step_nav"
            phx-value-direction="next"
            disabled={@active_index + 1 >= @total_steps}
          >
            Next <.icon name="hero-chevron-right" class="size-4" />
          </button>
        </nav>
      </article>

      <script :type={Phoenix.LiveView.ColocatedHook} name=".WalkthroughKeys">
        export default {
          mounted() {
            this.onKey = (event) => {
              if (event.ctrlKey || event.metaKey || event.altKey) return
              const target = event.target
              if (target && target.closest && target.closest("input, textarea, select, [contenteditable]")) return
              if (document.querySelector("dialog[open], [role=dialog]")) return
              if (event.key === "ArrowRight" || event.key === "j" || event.key === "n") {
                event.preventDefault()
                this.pushEvent("step_nav", {direction: "next"})
              } else if (event.key === "ArrowLeft" || event.key === "k" || event.key === "p") {
                event.preventDefault()
                this.pushEvent("step_nav", {direction: "previous"})
              }
            }
            window.addEventListener("keydown", this.onKey)
          },
          destroyed() {
            window.removeEventListener("keydown", this.onKey)
          }
        }
      </script>
    </div>
    """
  end

  defp step_line_threads(_by_step_lines, nil), do: []

  defp step_line_threads(by_step_lines, %{step_id: active_id}) do
    for {{^active_id, _path}, list} <- by_step_lines, thread <- list, do: thread
  end

  # Changes whenever the active Step or its markdown body changes so morphdom replaces the
  # `phx-update="ignore"` container cleanly instead of patching over client-rendered Mermaid SVGs.
  defp body_key(walkthrough, step) do
    :erlang.phash2({walkthrough.id, step.step_id, step.body})
  end

  defp maybe_mark_visited(nil, _step), do: nil
  defp maybe_mark_visited(walkthrough, nil), do: walkthrough
  defp maybe_mark_visited(walkthrough, %{visited: true}), do: walkthrough

  defp maybe_mark_visited(walkthrough, step) do
    case Reviewing.mark_step_visited(step) do
      {:ok, visited} -> %{walkthrough | steps: replace_step(walkthrough.steps, visited)}
      {:error, _} -> walkthrough
    end
  end

  defp replace_step(steps, visited) do
    Enum.map(steps, fn s -> if s.id == visited.id, do: visited, else: s end)
  end

  defp resolve_active_pointers(socket, session, opts \\ []) do
    active = active_step(socket.assigns)
    cache_key = pointer_cache_key(socket.assigns, active)

    cond do
      pointer_cache_hit?(socket, cache_key, opts) ->
        socket

      active == nil or active.pointers == [] ->
        assign(socket,
          resolved_pointers: [],
          pointer_cache_key: cache_key,
          pointer_request_ref: nil
        )

      not connected?(socket) or waiting_for_changeset?(socket, active.pointers) ->
        assign(socket, resolved_pointers: [], pointer_cache_key: nil, pointer_request_ref: nil)

      true ->
        start_pointer_resolution(socket, session, active, cache_key)
    end
  end

  defp active_step(%{walkthrough: nil}), do: nil

  defp active_step(%{walkthrough: wt, active_step_id: active_id}),
    do: Enum.find(wt.steps, &(&1.step_id == active_id))

  defp pointer_cache_key(assigns, active) do
    wt_id = assigns.walkthrough && assigns.walkthrough.id
    pointers = active && active.pointers
    {wt_id, assigns.active_step_id, pointers, assigns.pointer_expansions, assigns[:generation]}
  end

  defp pointer_cache_hit?(socket, cache_key, opts) do
    not Keyword.get(opts, :force, false) and
      socket.assigns[:pointer_cache_key] == cache_key and
      is_list(socket.assigns[:resolved_pointers])
  end

  defp start_pointer_resolution(socket, session, active, cache_key) do
    ref = make_ref()
    changeset = loaded_changeset(socket)
    expansions = socket.assigns.pointer_expansions

    socket
    |> assign(pointer_cache_key: cache_key, pointer_request_ref: ref)
    |> assign_new(:resolved_pointers, fn -> [] end)
    |> start_async(:resolve_pointers, fn ->
      {ref,
       active.pointers
       |> Enum.with_index()
       |> Enum.map(&resolve_step_pointer(session, changeset, expansions, &1))}
    end)
  end

  defp waiting_for_changeset?(socket, pointers) do
    has_diff? = Enum.any?(pointers, &(&1["kind"] == "diff"))

    has_diff? and
      match?(
        %AsyncResult{ok?: false, loading: loading} when not is_nil(loading),
        socket.assigns[:changeset]
      )
  end

  defp loaded_changeset(socket) do
    case socket.assigns[:changeset] do
      %AsyncResult{ok?: true, result: cs} -> cs
      _ -> nil
    end
  end

  defp resolve_step_pointer(session, changeset, expansions, {pointer, index}) do
    ctx = Map.get(expansions, index, %{above: @default_context, below: @default_context})

    opts =
      [context_above: ctx.above, context_below: ctx.below] ++
        if(changeset, do: [changeset: changeset], else: [])

    Reviewing.resolve_pointer(session, pointer, opts)
  end
end
