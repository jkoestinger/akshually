defmodule AkshuallyWeb.SessionLive.WalkthroughView do
  @moduledoc """
  The focused Stepper for a Walkthrough: ordered Step list with visited progress in the
  left column, one Step at a time in the main pane with sanitized markdown prose, live
  syntax-highlighted code pointers with expandable context, and Previous/Next + keyboard
  navigation.
  """

  use AkshuallyWeb, :html

  alias Akshually.Markdown
  alias Akshually.Reviewing
  alias Akshually.Reviewing.Session
  alias Akshually.Reviewing.Walkthrough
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
    resolve_active_pointers(socket, socket.assigns.session)
  end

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

    assigns =
      assign(assigns,
        steps: steps,
        active: active,
        active_index: active_index,
        total_steps: length(steps),
        visited_count: visited_count,
        open?: open?,
        wt_id: wt_id,
        step_threads: step_threads
      )

    ~H"""
    <div
      :if={@walkthrough && @active}
      id="walkthrough-stepper"
      phx-hook=".WalkthroughKeys"
      class="grid grid-cols-1 gap-4 lg:grid-cols-[16rem_minmax(0,1fr)]"
    >
      <aside
        id="walkthrough-steps"
        aria-label="Walkthrough steps"
        class="rounded-box border border-base-300 bg-base-100 p-3 self-start"
      >
        <div class="mb-2 flex items-center justify-between gap-2">
          <h2 class="text-sm font-semibold text-base-content/70">Steps</h2>
          <span data-step-progress class="text-xs font-semibold text-base-content/70">
            {@visited_count} of {@total_steps}
          </span>
        </div>
        <ul class="menu w-full gap-1 p-0">
          <li :for={step <- @steps}>
            <button
              type="button"
              data-step-item={step.step_id}
              data-visited={to_string(step.visited)}
              aria-current={if step.step_id == @active.step_id, do: "step"}
              phx-click="select_step"
              phx-value-step={step.step_id}
              class={[
                "flex items-center gap-2 text-left",
                step.step_id == @active.step_id && "menu-active"
              ]}
            >
              <span class="flex size-5 shrink-0 items-center justify-center text-xs font-mono">
                <%= if step.visited do %>
                  <.icon name="hero-check" class="size-4" />
                <% else %>
                  {step.position}
                <% end %>
              </span>
              <span class="min-w-0 truncate">{step.title}</span>
            </button>
          </li>
        </ul>
      </aside>

      <article
        id="walkthrough-step"
        data-step-id={@active.step_id}
        class="min-w-0 space-y-4"
      >
        <div class="rounded-box border border-base-300 bg-base-100 p-4 space-y-3">
          <div>
            <p class="text-xs font-semibold text-base-content/70">
              Step {@active.position} of {@total_steps}
            </p>
            <h2 class="text-lg font-semibold">{@active.title}</h2>
          </div>
          <div :if={@active.body != ""} class="markdown text-sm">
            {raw(Markdown.to_html(@active.body))}
          </div>
        </div>

        <.code_pointer
          :for={{resolved, index} <- Enum.with_index(@resolved_pointers)}
          resolved={resolved}
          index={index}
          wt_id={@wt_id}
          step_id={@active.step_id}
          line_threads={
            Map.get(@partitioned.by_step_lines, {@active.step_id, resolved.pointer["path"]}, [])
          }
          composer={@composer}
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

  attr :resolved, :map, required: true
  attr :index, :integer, required: true
  attr :wt_id, :string, required: true
  attr :step_id, :string, required: true
  attr :line_threads, :list, required: true
  attr :composer, :map, default: nil
  attr :editing, :string, default: nil
  attr :open?, :boolean, required: true

  defp code_pointer(assigns) do
    pointer = assigns.resolved.pointer
    range = format_range(pointer["start_line"], pointer["end_line"])
    visible_numbers = MapSet.new(assigns.resolved.lines, & &1.number)
    by_line = Enum.group_by(assigns.line_threads, & &1.end_line)

    unplaced_threads =
      Enum.reject(assigns.line_threads, &MapSet.member?(visible_numbers, &1.end_line))

    assigns =
      assign(assigns,
        pointer: pointer,
        range: range,
        by_line: by_line,
        unplaced_threads: unplaced_threads
      )

    ~H"""
    <section
      data-pointer={@index}
      class="rounded-box border border-base-300 bg-base-100 overflow-clip"
    >
      <header class="flex flex-wrap items-center justify-between gap-2 border-b border-base-300 bg-base-200 px-3 py-2">
        <div class="min-w-0">
          <span class="font-mono text-xs font-semibold">
            {@pointer["path"]}:{@range}
          </span>
          <p :if={@pointer["caption"]} class="text-xs text-base-content/70">
            {@pointer["caption"]}
          </p>
        </div>
        <div class="flex items-center gap-2">
          <button
            :if={@pointer["kind"] == "diff" and not @resolved.outdated?}
            type="button"
            data-jump-to-diff={@pointer["path"]}
            class="btn btn-ghost btn-xs"
            phx-click="jump_to_diff"
            phx-value-path={@pointer["path"]}
            phx-value-side={@pointer["side"] || "new"}
            phx-value-line={@pointer["start_line"]}
          >
            View in diff
          </button>
          <span :if={@resolved.outdated?} data-outdated class="badge badge-warning badge-sm">
            Outdated
          </span>
        </div>
      </header>

      <%= if @resolved.outdated? do %>
        <div class="p-3">
          <.code_excerpt code={@resolved.excerpt} />
        </div>
      <% else %>
        <div
          :if={@resolved.can_expand_above?}
          class="border-b border-base-300 bg-base-200/50 px-3 py-1"
        >
          <button
            type="button"
            data-expand="above"
            class="btn btn-ghost btn-xs"
            phx-click="expand_pointer"
            phx-value-index={@index}
            phx-value-direction="above"
          >
            <.icon name="hero-chevron-up" class="size-3" /> Show more lines above
          </button>
        </div>

        <div class="viewer font-mono text-xs overflow-x-auto py-1">
          <div :for={line <- @resolved.lines}>
            <div
              class="viewer-line relative"
              data-line={line.number}
              data-kind={Map.get(line, :kind, :context)}
              data-target={to_string(line.target?)}
              data-gutter={format_gutter(line.number)}
            >
              <button
                :if={@open?}
                type="button"
                data-step-line={line.number}
                aria-label={"Comment on line #{line.number}"}
                class="viewer-line-button"
                phx-click="select_step_line"
                phx-value-walkthrough={@wt_id}
                phx-value-step={@step_id}
                phx-value-path={@pointer["path"]}
                phx-value-line={line.number}
              />
              <span class="viewer-code">{raw(line.html)}</span>
            </div>
            <WalkthroughThreads.line_threads
              threads={Map.get(@by_line, line.number, [])}
              composer={line_composer(@composer, @wt_id, @step_id, @pointer["path"], line.number)}
              editing={@editing}
              open?={@open?}
            />
          </div>
        </div>

        <div
          :if={@resolved.can_expand_below?}
          class="border-t border-base-300 bg-base-200/50 px-3 py-1"
        >
          <button
            type="button"
            data-expand="below"
            class="btn btn-ghost btn-xs"
            phx-click="expand_pointer"
            phx-value-index={@index}
            phx-value-direction="below"
          >
            <.icon name="hero-chevron-down" class="size-3" /> Show more lines below
          </button>
        </div>
      <% end %>

      <WalkthroughThreads.line_threads
        :if={@unplaced_threads != []}
        threads={@unplaced_threads}
        editing={@editing}
        open?={@open?}
      />
    </section>
    """
  end

  defp line_composer(
         %{
           anchor: %{
             kind: :step_lines,
             walkthrough: wt_id,
             step: step_id,
             path: path,
             end: line
           }
         } = composer,
         wt_id,
         step_id,
         path,
         line
       ),
       do: composer

  defp line_composer(_composer, _wt_id, _step_id, _path, _line), do: nil

  defp format_range(line, line), do: "#{line}"
  defp format_range(start_line, end_line), do: "#{start_line}-#{end_line}"

  defp format_gutter(number), do: String.pad_leading(Integer.to_string(number), 4)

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

  defp resolve_active_pointers(socket, session) do
    walkthrough = socket.assigns.walkthrough
    active_id = socket.assigns.active_step_id
    expansions = socket.assigns.pointer_expansions

    active = walkthrough && Enum.find(walkthrough.steps, &(&1.step_id == active_id))

    resolved =
      case active do
        nil ->
          []

        step ->
          changeset = loaded_changeset(socket)

          step.pointers
          |> Enum.with_index()
          |> Enum.map(&resolve_step_pointer(session, changeset, expansions, &1))
      end

    assign(socket, :resolved_pointers, resolved)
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
