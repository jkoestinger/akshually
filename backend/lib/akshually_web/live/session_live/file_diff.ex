defmodule AkshuallyWeb.SessionLive.FileDiff do
  @moduledoc """
  One file of the Changeset in the Window: a placeholder as tall as the file will be until the
  page says the file is near the viewport, then its coloured lines, stacked or side by side,
  with whole-file Threads and a file composer directly under its header, and line Threads and
  line composers after the lines they are anchored on. A markdown file can be switched to its
  Rendered view, rendered text with the blocks of changed lines tinted; whole-file Threads and
  a file composer still appear above the rendered content.

  A component of its own, so that showing one file patches that file and not all of them.
  The page tells it, with `send_update`, its coloured lines, its Rendered view and the marks
  Search put on its lines (a map of line index to `:match` or `:current`).

  A file can be folded to its header: it starts folded when it is generated or ticked as
  viewed, the human can fold and unfold it by hand, and the page unfolds it (`folded: false`)
  when it takes the human to a Search match or a line Thread in it (visiting a whole-file
  Thread leaves it folded). A folded file still renders its whole-file Threads and file
  composer under its header, while drawing no diff body and not colouring its lines until
  unfolded.
  """

  use AkshuallyWeb, :live_component

  import AkshuallyWeb.ThreadComponents

  alias Akshually.Changeset

  @impl true
  def update(assigns, socket) do
    {:ok,
     socket
     |> forget_old_file(assigns)
     |> assign_new(:coloured, fn -> nil end)
     |> assign_new(:rendered, fn -> nil end)
     |> assign_new(:marks, fn -> %{} end)
     |> assign_new(:folded, fn -> nil end)
     |> assign_new(:viewed?, fn -> false end)
     |> assign_new(:generation, fn -> nil end)
     |> assign_new(:view, fn -> :full end)
     |> assign(assigns)
     |> start_folded()}
  end

  # The file changed (a reload, or the changes since the last Round instead of all of them):
  # what was drawn of the old one is not its lines, and it starts folded or not afresh.
  defp forget_old_file(socket, %{file: file}) do
    case socket.assigns do
      %{file: old} when old != file ->
        assign(socket, coloured: nil, rendered: nil, folded: nil)

      _same_or_first ->
        socket
    end
  end

  defp forget_old_file(socket, _without_file), do: socket

  defp start_folded(%{assigns: %{folded: nil, file: file, viewed?: viewed?}} = socket),
    do: assign(socket, :folded, file.generated? or viewed? or large?(file))

  defp start_folded(socket), do: socket

  # A file that changes more than this many lines, or whose diff takes more than this many
  # bytes, starts folded: drawing it would drown the rest of the Review.
  @large_lines 2_000
  @large_bytes 1024 * 1024

  defp large?(file) do
    changed = Enum.count(file.lines, &(&1.kind in [:added, :removed]))
    changed > @large_lines or Enum.sum_by(file.lines, &byte_size(&1.text)) > @large_bytes
  end

  @impl true
  def handle_event("toggle_fold", _params, socket),
    do: {:noreply, assign(socket, :folded, not socket.assigns.folded)}

  @impl true
  def render(assigns) do
    ~H"""
    <section
      id={"section-" <> @file.path}
      data-file={@file.path}
      data-state={state(@file, @coloured, @rendered)}
      data-layout={@layout}
      data-folded={to_string(@folded)}
      data-current={current(@marks)}
      phx-hook=".SearchScroll"
      class="overflow-clip rounded-box border border-base-300"
    >
      <.file_header
        file={@file}
        folded={@folded}
        rendered?={@rendered != nil}
        open?={@open?}
        viewed?={@viewed?}
        target={@myself}
      />
      <.thread
        :for={thread <- whole_file_threads(@threads)}
        thread={thread}
        editing={@editing}
        open?={@open?}
      />
      <.composer :if={file_composer?(@composer)} anchor={@composer.anchor} />
      <div :if={!@folded} class="contents">
        <p :if={@file.binary?} class="px-3 py-2 text-sm text-base-content/70">Binary file</p>
        <%!-- Until the lines are shown, there is no line to put a Thread after. --%>
        <.thread
          :for={thread <- shown_above(@threads, @coloured, @rendered)}
          thread={thread}
          editing={@editing}
          open?={@open?}
        />
        <div
          :if={state(@file, @coloured, @rendered) == "waiting"}
          id={"waiting-#{@generation}-#{@file.path}"}
          phx-hook="AkshuallyWeb.SessionLive.Show.NearViewport"
          data-path={@file.path}
          style={"min-height: #{length(@file.lines) * 1.25}rem"}
        >
        </div>
        <div
          :if={@coloured && !@rendered && @layout == :stacked}
          class="viewer overflow-x-auto text-sm font-mono"
        >
          <%= for line <- marked(@coloured.lines, @marks) do %>
            <.diff_line
              line={line}
              path={@file.path}
              open?={hits(@open?, @view)}
              composer={@composer}
            />
            <.annotations
              threads={after_numbers(@threads, line.old, line.new)}
              composer={@composer}
              numbers={{line.old, line.new}}
              editing={@editing}
              open?={@open?}
            />
          <% end %>
        </div>
        <div
          :if={@coloured && !@rendered && @layout == :side_by_side}
          class="viewer viewer-sbs text-sm font-mono"
        >
          <%= for row <- Changeset.side_by_side(marked(@coloured.lines, @marks)) do %>
            <div data-row class="viewer-row">
              <.side_by_side_row
                row={row}
                path={@file.path}
                open?={hits(@open?, @view)}
                composer={@composer}
              />
            </div>
            <.annotations
              threads={after_numbers(@threads, row_old(row), row_new(row))}
              composer={@composer}
              numbers={{row_old(row), row_new(row)}}
              editing={@editing}
              open?={@open?}
              sbs?
            />
          <% end %>
        </div>
        <div :if={@rendered} data-rendered class="rendered space-y-2 p-4">
          <p :if={@rendered.removed > 0} class="text-sm text-base-content/70">
            {@rendered.removed} {if @rendered.removed == 1, do: "line", else: "lines"} removed, see the diff
          </p>
          <.rendered_block :for={block <- @rendered.blocks} block={block} marks={@marks} />
        </div>
      </div>
      <script :type={Phoenix.LiveView.ColocatedHook} name=".SearchScroll">
        // Scrolls to the file's current search match: to the file first, which brings it near
        // enough to be rendered, then to the match itself once its line is there.
        export default {
          mounted() { this.scroll() },
          updated() { this.scroll() },
          scroll() {
            const current = this.el.dataset.current
            if (!current) { this.done = this.pending = null; return }
            if (this.done === current) return
            const match = this.el.querySelector('[data-search="current"]')
            if (match) {
              this.done = current
              match.scrollIntoView({block: "center"})
            } else if (this.pending !== current) {
              this.pending = current
              this.el.scrollIntoView({block: "start"})
            }
          }
        }
      </script>
    </section>
    """
  end

  attr :file, Changeset.FileDiff, required: true
  attr :folded, :boolean, required: true
  attr :rendered?, :boolean, required: true, doc: "the Rendered view is shown"
  attr :open?, :boolean, required: true
  attr :viewed?, :boolean, required: true
  attr :target, :any, required: true, doc: "the File, which folds itself"

  defp file_header(assigns) do
    ~H"""
    <h2
      data-file-header
      class="sticky top-[var(--search-bar-height,0px)] z-10 flex items-center gap-2 border-b border-base-300 bg-base-200 px-3 py-2 font-mono text-sm"
    >
      <button
        type="button"
        class="btn btn-ghost btn-xs btn-square"
        phx-click="toggle_fold"
        phx-target={@target}
        data-fold-toggle={@file.path}
        data-snap-header
        aria-expanded={to_string(!@folded)}
        aria-label={if @folded, do: "Expand #{@file.path}", else: "Collapse #{@file.path}"}
      >
        <.icon
          name={if @folded, do: "hero-chevron-right", else: "hero-chevron-down"}
          class="size-4"
        />
      </button>
      {@file.path}
      <span :if={@file.status != :modified} class="badge badge-sm">{@file.status}</span>
      <span :if={@file.generated?} class="badge badge-sm badge-outline">Generated file</span>
      <span :if={large?(@file) and not @file.generated?} class="badge badge-sm badge-outline">
        Large file
      </span>
      <span class="ml-auto flex items-center gap-2 font-sans">
        <button
          :if={markdown?(@file)}
          type="button"
          phx-click="toggle_rendered"
          phx-value-path={@file.path}
          data-snap-header
          class="btn btn-xs btn-ghost"
        >
          {if @rendered?, do: "Diff", else: "Rendered"}
        </button>
        <button
          :if={@open?}
          class="btn btn-ghost btn-xs"
          phx-click="comment_on_file"
          phx-value-path={@file.path}
          data-file-comment={@file.path}
          data-snap-header
        >
          Comment on file
        </button>
        <.labelled_control
          type="checkbox"
          class="gap-1 text-xs"
          checked={@viewed?}
          phx-click="toggle_viewed"
          phx-value-path={@file.path}
          data-viewed-toggle={@file.path}
          data-snap-header
          title="Toggle file viewed (v)"
        >
          Viewed
        </.labelled_control>
      </span>
    </h2>
    """
  end

  attr :block, :map, required: true
  attr :marks, :map, required: true, doc: "the Search marks of the file's lines"

  defp rendered_block(assigns) do
    ~H"""
    <div
      data-block
      data-changed={@block.changed? || nil}
      data-search={block_mark(@block, @marks)}
      class="rendered-block"
    >
      {Phoenix.HTML.raw(@block.html)}
    </div>
    """
  end

  # Each line with the Search mark of its index in the file, which a side-by-side row loses.
  defp marked(lines, marks) do
    lines
    |> Enum.with_index()
    |> Enum.map(fn {line, index} -> Map.put(line, :mark, marks[index]) end)
  end

  defp state(%{binary?: true}, _coloured, _rendered), do: "binary"
  defp state(_file, _coloured, rendered) when rendered != nil, do: "rendered"
  defp state(_file, nil, _rendered), do: "waiting"
  defp state(_file, _coloured, _rendered), do: "shown"

  defp markdown?(%{binary?: true}), do: false

  defp markdown?(%{path: path}),
    do: path |> String.downcase() |> String.ends_with?([".md", ".markdown"])

  # The index of the line holding the current match, for the scroll hook.
  defp current(marks) do
    Enum.find_value(marks, fn {index, kind} -> kind == :current && index end)
  end

  # A block is current when its lines hold the current match, a match when they hold any.
  defp block_mark(block, marks) do
    kinds = for line <- block.first..block.last//1, kind = marks[line - 1], do: kind

    cond do
      :current in kinds -> "current"
      kinds != [] -> "match"
      true -> nil
    end
  end

  # The Threads and the composer drawn after a line (or a row): those anchored on the line
  # their range ends at, on the old or the new side.
  attr :threads, :list, required: true
  attr :composer, :map, default: nil
  attr :numbers, :any, required: true, doc: "the old and new line numbers it follows"
  attr :editing, :string, default: nil
  attr :open?, :boolean, default: true
  attr :sbs?, :boolean, default: false, doc: "side by side: a Thread is under its own side"

  defp annotations(%{sbs?: true} = assigns) do
    assigns = assign(assigns, :composer_here?, composer_after?(assigns.composer, assigns.numbers))

    ~H"""
    <div :if={@threads != [] or @composer_here?} data-annotations class="viewer-row">
      <div :for={thread <- @threads} class={"annot-#{thread.side}"}>
        <.thread thread={thread} editing={@editing} open?={@open?} />
      </div>
      <div :if={@composer_here?} class={"annot-#{@composer.anchor.side}"}>
        <.composer anchor={@composer.anchor} />
      </div>
    </div>
    """
  end

  defp annotations(assigns) do
    ~H"""
    <.thread :for={thread <- @threads} thread={thread} editing={@editing} open?={@open?} />
    <.composer :if={composer_after?(@composer, @numbers)} anchor={@composer.anchor} />
    """
  end

  attr :row, :any,
    required: true,
    doc: "`{:full, line}`, or `{left, right}` with `nil` for an empty side"

  attr :path, :string, required: true
  attr :open?, :any, required: true, doc: "`hits/2`: true, false or :new_only"
  attr :composer, :map, default: nil

  # The old line on the left and the new on the right, or a hunk header or note across both.
  defp side_by_side_row(%{row: {:full, line}} = assigns) do
    assigns = assign(assigns, :line, line)

    ~H"""
    <.diff_line line={@line} path={@path} open?={@open?} composer={@composer} />
    """
  end

  defp side_by_side_row(%{row: {left, right}} = assigns) do
    assigns = assign(assigns, left: left, right: right)

    ~H"""
    <.cell line={@left} side="old" path={@path} open?={@open?} composer={@composer} />
    <.cell line={@right} side="new" path={@path} open?={@open?} composer={@composer} />
    """
  end

  attr :line, :map, default: nil
  attr :side, :string, required: true
  attr :path, :string, required: true
  attr :open?, :any, required: true, doc: "`hits/2`: true, false or :new_only"
  attr :composer, :map, default: nil

  defp cell(%{line: nil} = assigns) do
    ~H"""
    <span data-kind="empty" data-side={@side} class="viewer-line"></span>
    """
  end

  defp cell(assigns) do
    number = Map.fetch!(assigns.line, String.to_existing_atom(assigns.side))
    assigns = assign(assigns, :number, number)

    ~H"""
    <span
      data-kind={@line.kind}
      data-side={@side}
      data-line={@number}
      data-gutter={cell_gutter(@line, @side)}
      style={"--gutter-ch: #{String.length(cell_gutter(@line, @side))}"}
      data-search={@line.mark}
      class={["viewer-line", selected?(@composer, @path, @side, @number) && "viewer-line-selected"]}
    ><.line_button :if={hit?(@open?, @side) and @number} path={@path} side={@side} number={@number} /><span class="viewer-code">{Phoenix.HTML.raw(
      @line.html
    )}</span></span>
    """
  end

  defp cell_gutter(line, "old"), do: pad(line.old) <> " " <> marker(line.kind)
  defp cell_gutter(line, "new"), do: pad(line.new) <> " " <> marker(line.kind)

  defp marker(:added), do: "+"
  defp marker(:removed), do: "-"
  defp marker(_context), do: " "

  # The line numbers and the +/- are drawn from `data-gutter` by CSS, so they are not text
  # and are not copied with it. A line is a block, so a copy breaks lines without a newline.
  # The buttons over the two numbers start a Thread on that side of the line.
  attr :line, :map, required: true
  attr :path, :string, required: true
  attr :open?, :any, required: true, doc: "`hits/2`: true, false or :new_only"
  attr :composer, :map, default: nil

  defp diff_line(assigns) do
    assigns =
      assign(assigns, :selected?, line_selected?(assigns.composer, assigns.path, assigns.line))

    ~H"""
    <span
      data-kind={@line.kind}
      data-side={side(@line)}
      data-line={number(@line)}
      data-gutter={gutter(@line)}
      data-search={@line.mark}
      class={["viewer-line", @selected? && "viewer-line-selected"]}
    ><.line_button :if={hit?(@open?, "old") and @line.old} path={@path} side="old" number={@line.old} /><.line_button
      :if={hit?(@open?, "new") and @line.new}
      path={@path}
      side="new"
      number={@line.new}
    />{Phoenix.HTML.raw(@line.html)}</span>
    """
  end

  attr :path, :string, required: true
  attr :side, :string, required: true
  attr :number, :integer, required: true

  # Holds no text, so a copy leaves it behind.
  defp line_button(assigns) do
    ~H"""
    <button
      type="button"
      class="line-hit"
      data-hit={@side}
      data-anchor={"#{@path}:#{@side}:#{@number}"}
      aria-label={"Comment on #{@side} line #{@number}"}
      phx-click="select_line"
      phx-value-path={@path}
      phx-value-side={@side}
      phx-value-line={@number}
    ></button>
    """
  end

  # Where a line can be clicked to start a Thread: both sides, or in the changes since the
  # last Round only the new one, since an old line there is the Round's code, which a Thread
  # can't be anchored on.
  defp hits(false, _view), do: false
  defp hits(true, :since_last_round), do: :new_only
  defp hits(true, _view), do: true

  defp hit?(open, "new"), do: open != false
  defp hit?(open, "old"), do: open == true

  # The side a line is on, for the Threads that start on it: a removed line is on the old side,
  # a context or added one on the new.
  defp side(%{kind: :removed}), do: "old"
  defp side(%{kind: kind}) when kind in [:added, :context], do: "new"
  defp side(_hunk_or_note), do: nil

  defp number(%{kind: :removed, old: old}), do: old
  defp number(%{kind: kind, new: new}) when kind in [:added, :context], do: new
  defp number(_hunk_or_note), do: nil

  defp gutter(%{kind: kind, old: old, new: new}) when kind in [:added, :removed, :context] do
    marker = %{added: "+", removed: "-", context: " "}[kind]
    "#{pad(old)} #{pad(new)} #{marker}"
  end

  defp gutter(_line), do: ""

  defp pad(nil), do: "    "
  defp pad(number), do: number |> Integer.to_string() |> String.pad_leading(4)

  # --- Threads and the composer, by line number ---

  defp row_old({:full, _line}), do: nil
  defp row_old({left, _right}), do: left && left.old

  defp row_new({:full, _line}), do: nil
  defp row_new({_left, right}), do: right && right.new

  defp whole_file_threads(threads), do: Enum.filter(threads, &(&1.kind == :file))

  defp line_threads(threads), do: Enum.filter(threads, &(&1.kind == :lines))

  defp file_composer?(%{anchor: %{kind: :file}}), do: true
  defp file_composer?(_composer), do: false

  defp after_numbers(threads, old, new) do
    threads
    |> line_threads()
    |> Enum.filter(&(&1.end_line == number_on(%{old: old, new: new}, &1.side)))
  end

  # A Rendered view has no lines to put a line Thread after, so line Threads are not shown in it.
  defp shown_above(_threads, _coloured, rendered) when rendered != nil, do: []
  defp shown_above(threads, nil, _rendered), do: line_threads(threads)

  defp shown_above(threads, coloured, _rendered),
    do: threads |> line_threads() |> unplaced(coloured)

  # Threads whose last line isn't in the diff (outside its hunks) show above the lines.
  defp unplaced(threads, coloured) do
    Enum.reject(threads, fn thread ->
      Enum.any?(coloured.lines, &(thread.end_line == number_on(&1, thread.side)))
    end)
  end

  defp number_on(numbers, :old), do: numbers.old
  defp number_on(numbers, :new), do: numbers.new

  defp composer_after?(%{anchor: %{side: side, end: last}}, {old, new}),
    do: last == number_on(%{old: old, new: new}, side)

  defp composer_after?(_composer, _numbers), do: false

  defp line_selected?(composer, path, line) do
    selected?(composer, path, "old", line.old) or selected?(composer, path, "new", line.new)
  end

  defp selected?(%{anchor: %{path: path, side: side} = anchor}, path, side_name, number)
       when is_integer(number) do
    Atom.to_string(side) == side_name and number in anchor.start..anchor.end//1
  end

  defp selected?(_composer, _path, _side, _number), do: false
end
