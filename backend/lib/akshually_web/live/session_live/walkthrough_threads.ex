defmodule AkshuallyWeb.SessionLive.WalkthroughThreads do
  @moduledoc """
  Partitioning and rendering of Walkthrough Threads (Walkthrough-level, Step-level,
  Step-code-line, and Outdated Step Threads) for `AkshuallyWeb.SessionLive.WalkthroughView`.
  """

  use AkshuallyWeb, :html

  import AkshuallyWeb.ThreadComponents

  alias Akshually.Reviewing
  alias Akshually.Reviewing.Session
  alias Akshually.Reviewing.Thread
  alias Akshually.Reviewing.Walkthrough

  @typedoc "Walkthrough Threads partitioned by Anchor level and Outdated state."
  @type partitioned :: %{
          walkthrough: [map()],
          outdated: [map()],
          by_step: %{optional(String.t()) => [map()]},
          by_step_lines: %{optional({String.t(), String.t()}) => [map()]}
        }

  @doc """
  Partitions `threads` belonging to `walkthrough` into `:walkthrough`, `:outdated`,
  `:by_step` (keyed by `step_id`), and `:by_step_lines` (keyed by `{step_id, path}`).
  """
  @spec partition([map()], Walkthrough.t() | nil) :: partitioned()
  def partition(_threads, nil),
    do: %{walkthrough: [], outdated: [], by_step: %{}, by_step_lines: %{}}

  def partition(threads, %Walkthrough{id: wt_id}) do
    acc = %{walkthrough: [], outdated: [], by_step: %{}, by_step_lines: %{}}

    result =
      Enum.reduce(threads, acc, fn thread, acc ->
        cond do
          thread.walkthrough_id != wt_id ->
            acc

          thread.outdated ->
            %{acc | outdated: [thread | acc.outdated]}

          thread.kind == :walkthrough ->
            %{acc | walkthrough: [thread | acc.walkthrough]}

          thread.kind == :step ->
            %{acc | by_step: Map.update(acc.by_step, thread.step_id, [thread], &[thread | &1])}

          thread.kind == :step_lines ->
            key = {thread.step_id, thread.path}
            %{acc | by_step_lines: Map.update(acc.by_step_lines, key, [thread], &[thread | &1])}

          true ->
            acc
        end
      end)

    %{
      walkthrough: Enum.reverse(result.walkthrough),
      outdated: Enum.reverse(result.outdated),
      by_step: Map.new(result.by_step, fn {k, v} -> {k, Enum.reverse(v)} end),
      by_step_lines: Map.new(result.by_step_lines, fn {k, v} -> {k, Enum.reverse(v)} end)
    }
  end

  attr :threads, :list, required: true
  attr :walkthrough, Walkthrough, default: nil
  attr :requested_by_thread, Thread, default: nil
  attr :composer, :map, default: nil
  attr :editing, :string, default: nil
  attr :session, Session, required: true

  @doc "Walkthrough-level Threads section with its Composer, Back-to-Thread link, and Comment on Walkthrough button."
  @spec walkthrough_threads(map()) :: Phoenix.LiveView.Rendered.t()
  def walkthrough_threads(assigns) do
    open? = Reviewing.outcome(assigns.session) == nil
    wt_id = assigns.walkthrough && Reviewing.walkthrough_id(assigns.walkthrough)
    composing? = match?(%{anchor: %{kind: :walkthrough, walkthrough: ^wt_id}}, assigns.composer)
    assigns = assign(assigns, open?: open?, composing?: composing?)

    ~H"""
    <section :if={@walkthrough} id="walkthrough-threads" class="flex flex-col gap-1">
      <div class="flex flex-wrap items-center justify-between gap-2">
        <div class="flex min-w-0 flex-wrap items-center gap-2">
          <h2 class="min-w-0 break-words text-sm font-semibold text-base-content/70">
            {@walkthrough.title}
          </h2>
          <button
            :if={@requested_by_thread}
            type="button"
            data-back-to-thread={Reviewing.thread_id(@requested_by_thread)}
            class="btn btn-ghost btn-xs"
            phx-click="jump_to_thread"
            phx-value-id={@requested_by_thread.id}
          >
            Back to {Reviewing.thread_id(@requested_by_thread)}
          </button>
        </div>
        <button
          :if={@open?}
          type="button"
          class="btn btn-ghost btn-sm"
          phx-click="comment_on_walkthrough"
        >
          Comment on Walkthrough
        </button>
      </div>
      <.thread
        :for={thread <- @threads}
        thread={thread}
        editing={@editing}
        open?={@open?}
      />
      <.composer :if={@composing?} anchor={@composer.anchor} />
    </section>
    """
  end

  attr :threads, :list, required: true
  attr :walkthrough, Walkthrough, required: true
  attr :step_id, :string, required: true
  attr :composer, :map, default: nil
  attr :editing, :string, default: nil
  attr :open?, :boolean, required: true

  @doc "Step-level Threads section for the active Step, with Composer and Comment on Step button."
  @spec step_threads(map()) :: Phoenix.LiveView.Rendered.t()
  def step_threads(assigns) do
    wt_id = Reviewing.walkthrough_id(assigns.walkthrough)
    step_id = assigns.step_id

    composing? =
      match?(
        %{anchor: %{kind: :step, walkthrough: ^wt_id, step: ^step_id}},
        assigns.composer
      )

    assigns = assign(assigns, composing?: composing?)

    ~H"""
    <section id="step-threads" class="flex flex-col gap-1">
      <.thread
        :for={thread <- @threads}
        thread={thread}
        editing={@editing}
        open?={@open?}
      />
      <.composer :if={@composing?} anchor={@composer.anchor} />
      <div :if={@open?}>
        <button
          type="button"
          class="btn btn-ghost btn-sm"
          phx-click="comment_on_step"
          phx-value-step={@step_id}
        >
          Comment on Step
        </button>
      </div>
    </section>
    """
  end

  attr :threads, :list, required: true
  attr :composer, :map, default: nil
  attr :editing, :string, default: nil
  attr :open?, :boolean, required: true

  @doc "Step-code-line Threads and Composer rendered inline under a code pointer line."
  @spec line_threads(map()) :: Phoenix.LiveView.Rendered.t()
  def line_threads(assigns) do
    ~H"""
    <div :if={@threads != [] or @composer != nil} class="px-3 py-1 font-sans">
      <.thread
        :for={thread <- @threads}
        thread={thread}
        editing={@editing}
        open?={@open?}
      />
      <.composer :if={@composer} anchor={@composer.anchor} />
    </div>
    """
  end
end
