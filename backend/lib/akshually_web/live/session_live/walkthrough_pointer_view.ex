defmodule AkshuallyWeb.SessionLive.WalkthroughPointerView do
  @moduledoc """
  Renders individual Walkthrough Step code pointers and assigns `:step_lines` Threads and
  the line Composer to a single matching pointer row so duplicate DOM IDs never occur when
  multiple pointers reference the same file or when a diff hunk replaces lines.
  """

  use AkshuallyWeb, :html

  alias AkshuallyWeb.SessionLive.WalkthroughThreads

  @doc """
  Assigns each `:step_lines` Thread in `step_line_threads` to the first non-Outdated pointer
  in `resolved_pointers` whose rendered commentable lines include `{side, end_line}`.
  Returns `{threads_by_pointer_index, unplaced_threads}`.
  """
  @spec assign_line_threads([map()], [map()]) ::
          {%{optional(non_neg_integer()) => [map()]}, [map()]}
  def assign_line_threads(resolved_pointers, step_line_threads) do
    indexed = Enum.with_index(resolved_pointers)

    {by_pointer, unplaced} =
      Enum.reduce(step_line_threads, {%{}, []}, &place_line_thread(&1, &2, indexed))

    {Map.new(by_pointer, fn {idx, list} -> {idx, Enum.reverse(list)} end), Enum.reverse(unplaced)}
  end

  defp place_line_thread(thread, {placed, unplaced}, indexed) do
    side = thread.side || :new

    case find_matching_pointer(indexed, thread.path, side, thread.end_line) do
      nil -> {placed, [thread | unplaced]}
      idx -> {Map.update(placed, idx, [thread], &[thread | &1]), unplaced}
    end
  end

  defp find_matching_pointer(indexed, path, side, line) do
    Enum.find_value(indexed, fn {resolved, idx} ->
      if pointer_shows_line?(resolved, path, side, line), do: idx
    end)
  end

  @doc """
  Returns the single pointer index in `resolved_pointers` that should render the active
  `:step_lines` `composer`, or `nil` when none matches.
  """
  @spec composer_pointer_index(map() | nil, [map()], String.t() | nil, String.t()) ::
          non_neg_integer() | nil
  def composer_pointer_index(
        %{anchor: %{kind: :step_lines, walkthrough: wt_id, step: step_id, path: path, end: line}} =
          composer,
        resolved_pointers,
        wt_id,
        step_id
      ) do
    side = Map.get(composer.anchor, :side, :new)
    indexed = Enum.with_index(resolved_pointers)
    preferred = composer[:pointer_index]

    cond do
      is_integer(preferred) and
        match?({resolved, ^preferred} when is_map(resolved), Enum.at(indexed, preferred)) and
          pointer_shows_line?(Enum.at(resolved_pointers, preferred), path, side, line) ->
        preferred

      match =
          Enum.find(indexed, fn {resolved, _idx} ->
            pointer_shows_line?(resolved, path, side, line)
          end) ->
        elem(match, 1)

      true ->
        nil
    end
  end

  def composer_pointer_index(_composer, _resolved_pointers, _wt_id, _step_id), do: nil

  attr :resolved, :map, required: true
  attr :index, :integer, required: true
  attr :wt_id, :string, required: true
  attr :step_id, :string, required: true
  attr :line_threads, :list, required: true
  attr :composer, :map, default: nil
  attr :editing, :string, default: nil
  attr :open?, :boolean, required: true

  @doc "Renders one resolved code pointer card with expandable context and inline line Threads."
  @spec code_pointer(map()) :: Phoenix.LiveView.Rendered.t()
  def code_pointer(assigns) do
    pointer = assigns.resolved.pointer
    range = format_range(pointer["start_line"], pointer["end_line"])
    by_line = Enum.group_by(assigns.line_threads, &{&1.side || :new, &1.end_line})

    assigns = assign(assigns, pointer: pointer, range: range, by_line: by_line)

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
          class="border-b border-base-300 bg-base-200 px-3 py-1"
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

        <div class="viewer viewer-pointer font-mono text-xs overflow-x-auto py-1">
          <%= for line <- @resolved.lines do %>
            <% side = Map.get(line, :side, :new) %>
            <% commentable? = Map.get(line, :commentable?, true) %>
            <.pointer_line
              line={line}
              side={to_string(side)}
              commentable?={commentable?}
              wt_id={@wt_id}
              step_id={@step_id}
              path={@pointer["path"]}
              index={@index}
              open?={@open?}
            />
            <WalkthroughThreads.line_threads
              :if={commentable?}
              threads={Map.get(@by_line, {side, line.number}, [])}
              composer={
                line_composer(
                  @composer,
                  @wt_id,
                  @step_id,
                  @pointer["path"],
                  side,
                  line.number
                )
              }
              editing={@editing}
              open?={@open?}
            />
          <% end %>
        </div>

        <div
          :if={@resolved.can_expand_below?}
          class="border-t border-base-300 bg-base-200 px-3 py-1"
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
    </section>
    """
  end

  attr :line, :map, required: true
  attr :side, :string, required: true
  attr :commentable?, :boolean, required: true
  attr :wt_id, :string, required: true
  attr :step_id, :string, required: true
  attr :path, :string, required: true
  attr :index, :integer, required: true
  attr :open?, :boolean, required: true

  # Keep button and code span flush inside white-space: pre so template whitespace doesn't misalign lines.
  defp pointer_line(assigns) do
    ~H"""
    <span
      class="viewer-line"
      data-line={@line.number}
      data-side={@side}
      data-kind={Map.get(@line, :kind, :context)}
      data-target={to_string(@line.target?)}
      data-gutter={format_gutter(@line.number)}
    ><.pointer_line_button
      :if={@open? and @commentable?}
      wt_id={@wt_id}
      step_id={@step_id}
      path={@path}
      side={@side}
      index={@index}
      number={@line.number}
    /><span class="viewer-code">{raw(@line.html)}</span></span>
    """
  end

  attr :wt_id, :string, required: true
  attr :step_id, :string, required: true
  attr :path, :string, required: true
  attr :side, :string, required: true
  attr :index, :integer, required: true
  attr :number, :integer, required: true

  # Holds no text, so a copy leaves it behind.
  defp pointer_line_button(assigns) do
    ~H"""
    <button
      type="button"
      data-step-line={@number}
      aria-label={"Comment on line #{@number}"}
      class="line-hit"
      phx-click="select_step_line"
      phx-value-walkthrough={@wt_id}
      phx-value-step={@step_id}
      phx-value-path={@path}
      phx-value-side={@side}
      phx-value-pointer={@index}
      phx-value-line={@number}
    ></button>
    """
  end

  defp pointer_shows_line?(%{outdated?: true}, _path, _side, _line), do: false

  defp pointer_shows_line?(resolved, path, side, line) do
    resolved.pointer["path"] == path and
      Map.get(resolved, :side, :new) == side and
      Enum.any?(
        resolved.lines,
        &(Map.get(&1, :commentable?, true) and Map.get(&1, :side, :new) == side and
            &1.number == line)
      )
  end

  defp line_composer(
         %{
           anchor:
             %{
               kind: :step_lines,
               walkthrough: wt_id,
               step: step_id,
               path: path,
               end: line
             } = anchor
         } = composer,
         wt_id,
         step_id,
         path,
         side,
         line
       ) do
    if Map.get(anchor, :side, :new) == side, do: composer
  end

  defp line_composer(_composer, _wt_id, _step_id, _path, _side, _line), do: nil

  defp format_range(line, line), do: "#{line}"
  defp format_range(start_line, end_line), do: "#{start_line}-#{end_line}"

  defp format_gutter(number), do: String.pad_leading(Integer.to_string(number), 4)
end
