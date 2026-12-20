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

  import AkshuallyWeb.SessionLive.FileDiff.ExpandRow
  import AkshuallyWeb.SessionLive.FileDiff.Layout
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
     |> assign_new(:walkthroughs_by_thread, fn -> %{} end)
     |> assign_new(:comment_outside_hunks?, fn -> true end)
     |> assign_new(:expansions, fn -> %{} end)
     |> assign(assigns)
     |> start_folded()}
  end

  # The file changed (a reload, or the changes since the last Round instead of all of them):
  # what was drawn of the old one is not its lines, and it starts folded or not afresh.
  # A Changeset reload with a new generation also resets ephemeral context expansions.
  defp forget_old_file(socket, assigns) do
    socket =
      case {socket.assigns, assigns} do
        {%{file: old}, %{file: file}} when old != file ->
          assign(socket, coloured: nil, rendered: nil, folded: nil, expansions: %{})

        _same_or_first ->
          socket
      end

    case {socket.assigns, assigns} do
      {%{generation: old_gen}, %{generation: gen}} when old_gen != nil and old_gen != gen ->
        assign(socket, expansions: %{})

      _same_or_first ->
        socket
    end
  end

  defp start_folded(%{assigns: %{folded: nil, file: file, viewed?: viewed?}} = socket),
    do: assign(socket, :folded, start_folded?(file, viewed?))

  defp start_folded(socket), do: socket

  @impl true
  def handle_event("toggle_fold", _params, socket),
    do: {:noreply, assign(socket, :folded, not socket.assigns.folded)}

  def handle_event("expand_gap", %{"gap" => raw_gap, "direction" => raw_dir}, socket) do
    with %{coloured: %Changeset.FileDiff{} = coloured, expansions: expansions} <- socket.assigns,
         {:ok, gap_id} <- parse_gap(raw_gap),
         {:ok, direction} <- parse_direction(raw_dir) do
      {:noreply,
       assign(socket, :expansions, Changeset.expand_gap(coloured, expansions, gap_id, direction))}
    else
      _invalid -> {:noreply, socket}
    end
  end

  @impl true
  def render(assigns) do
    visible =
      if assigns.coloured && !assigns.rendered do
        visible_lines(assigns.coloured, assigns.marks, assigns.expansions)
      end

    assigns = assign(assigns, :visible, visible)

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
        linked_walkthroughs={Map.get(@walkthroughs_by_thread, Map.get(thread, :id), [])}
      />
      <.composer
        :if={file_composer?(@composer)}
        anchor={@composer.anchor}
        walkthrough_request?={Map.get(@composer, :walkthrough_request?, false)}
      />
      <div :if={!@folded} class="contents">
        <p :if={@file.binary?} class="px-3 py-2 text-sm text-base-content/70">Binary file</p>
        <%!-- Until the lines are shown, there is no line to put a Thread after. --%>
        <.thread
          :for={thread <- shown_above(@threads, @visible, @rendered)}
          thread={thread}
          editing={@editing}
          open?={@open?}
          linked_walkthroughs={Map.get(@walkthroughs_by_thread, Map.get(thread, :id), [])}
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
          :if={@visible && @layout == :stacked}
          class="viewer overflow-x-auto text-sm font-mono"
        >
          <%= for line <- @visible do %>
            <.diff_line
              line={line}
              path={@file.path}
              open?={hits(@open?, @view)}
              comment_outside_hunks?={@comment_outside_hunks?}
              composer={@composer}
              target={@myself}
            />
            <.annotations
              threads={after_numbers(@threads, line.old, line.new)}
              composer={@composer}
              numbers={{line.old, line.new}}
              editing={@editing}
              open?={@open?}
              walkthroughs_by_thread={@walkthroughs_by_thread}
            />
          <% end %>
        </div>
        <div
          :if={@visible && @layout == :side_by_side}
          class="viewer viewer-sbs text-sm font-mono"
        >
          <%= for row <- Changeset.side_by_side(@visible) do %>
            <div data-row class="viewer-row">
              <.side_by_side_row
                row={row}
                path={@file.path}
                open?={hits(@open?, @view)}
                comment_outside_hunks?={@comment_outside_hunks?}
                composer={@composer}
                target={@myself}
              />
            </div>
            <.annotations
              threads={after_numbers(@threads, row_old(row), row_new(row))}
              composer={@composer}
              numbers={{row_old(row), row_new(row)}}
              editing={@editing}
              open?={@open?}
              walkthroughs_by_thread={@walkthroughs_by_thread}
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
    assigns = assign(assigns, :counts, line_counts(assigns.file))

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
      <span :if={not @file.generated? and large?(@file)} class="badge badge-sm badge-outline">
        Large file
      </span>
      <span :if={@counts} data-line-counts class="flex items-center gap-1 font-mono">
        <span :if={@counts.added > 0} class="text-success">+{@counts.added}</span>
        <span :if={@counts.removed > 0} class="text-error">-{@counts.removed}</span>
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
        <button
          :if={@open?}
          type="button"
          class="btn btn-ghost btn-xs"
          phx-click="ask_walkthrough_on_file"
          phx-value-path={@file.path}
          data-file-walkthrough={@file.path}
          data-snap-header
        >
          Ask for walkthrough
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

  # The Threads and the composer drawn after a line (or a row): those anchored on the line
  # their range ends at, on the old or the new side.
  attr :threads, :list, required: true
  attr :composer, :map, default: nil
  attr :numbers, :any, required: true, doc: "the old and new line numbers it follows"
  attr :editing, :string, default: nil
  attr :open?, :boolean, default: true
  attr :walkthroughs_by_thread, :map, default: %{}
  attr :sbs?, :boolean, default: false, doc: "side by side: a Thread is under its own side"

  defp annotations(%{sbs?: true} = assigns) do
    assigns = assign(assigns, :composer_here?, composer_after?(assigns.composer, assigns.numbers))

    ~H"""
    <div :if={@threads != [] or @composer_here?} data-annotations class="viewer-row">
      <div :for={thread <- @threads} class={"annot-#{thread.side}"}>
        <.thread
          thread={thread}
          editing={@editing}
          open?={@open?}
          linked_walkthroughs={Map.get(@walkthroughs_by_thread, Map.get(thread, :id), [])}
        />
      </div>
      <div :if={@composer_here?} class={"annot-#{@composer.anchor.side}"}>
        <.composer
          anchor={@composer.anchor}
          walkthrough_request?={Map.get(@composer, :walkthrough_request?, false)}
        />
      </div>
    </div>
    """
  end

  defp annotations(assigns) do
    ~H"""
    <.thread
      :for={thread <- @threads}
      thread={thread}
      editing={@editing}
      open?={@open?}
      linked_walkthroughs={Map.get(@walkthroughs_by_thread, Map.get(thread, :id), [])}
    />
    <.composer
      :if={composer_after?(@composer, @numbers)}
      anchor={@composer.anchor}
      walkthrough_request?={Map.get(@composer, :walkthrough_request?, false)}
    />
    """
  end

  attr :row, :any,
    required: true,
    doc: "`{:full, line}`, or `{left, right}` with `nil` for an empty side"

  attr :path, :string, required: true
  attr :open?, :any, required: true, doc: "`hits/2`: true, false or :new_only"
  attr :comment_outside_hunks?, :boolean, default: true
  attr :composer, :map, default: nil
  attr :target, :any, default: nil

  # The old line on the left and the new on the right, or a hunk header or note across both.
  defp side_by_side_row(%{row: {:full, line}} = assigns) do
    assigns = assign(assigns, :line, line)

    ~H"""
    <.diff_line
      line={@line}
      path={@path}
      open?={@open?}
      comment_outside_hunks?={@comment_outside_hunks?}
      composer={@composer}
      target={@target}
    />
    """
  end

  defp side_by_side_row(%{row: {left, right}} = assigns) do
    assigns = assign(assigns, left: left, right: right)

    ~H"""
    <.cell
      line={@left}
      side="old"
      path={@path}
      open?={@open?}
      comment_outside_hunks?={@comment_outside_hunks?}
      composer={@composer}
    />
    <.cell
      line={@right}
      side="new"
      path={@path}
      open?={@open?}
      comment_outside_hunks?={@comment_outside_hunks?}
      composer={@composer}
    />
    """
  end

  attr :line, :map, default: nil
  attr :side, :string, required: true
  attr :path, :string, required: true
  attr :open?, :any, required: true, doc: "`hits/2`: true, false or :new_only"
  attr :comment_outside_hunks?, :boolean, default: true
  attr :composer, :map, default: nil

  defp cell(%{line: nil} = assigns) do
    ~H"""
    <span data-kind="empty" data-side={@side} class="viewer-line"></span>
    """
  end

  defp cell(assigns) do
    number = Map.fetch!(assigns.line, String.to_existing_atom(assigns.side))
    gutter = cell_gutter(assigns.line, assigns.side)
    expanded? = Map.get(assigns.line, :expanded?, false)

    line_open? = line_open?(expanded?, assigns.open?, assigns.comment_outside_hunks?)

    assigns =
      assign(assigns,
        number: number,
        gutter: gutter,
        expanded?: expanded?,
        line_open?: line_open?
      )

    ~H"""
    <span
      data-kind={@line.kind}
      data-side={@side}
      data-line={@number}
      data-gutter={@gutter}
      style={"--gutter-ch: #{String.length(@gutter)}"}
      data-search={@line.mark}
      class={["viewer-line", selected?(@composer, @path, @side, @number) && "viewer-line-selected"]}
    ><.line_button
      :if={hit?(@line_open?, @side) and @number}
      path={@path}
      side={@side}
      number={@number}
      expanded?={@expanded?}
    /><span class="viewer-code">{Phoenix.HTML.raw(@line.html)}</span></span>
    """
  end

  # The line numbers and the +/- are drawn from `data-gutter` by CSS, so they are not text
  # and are not copied with it. A line is a block, so a copy breaks lines without a newline.
  # The buttons over the two numbers start a Thread on that side of the line.
  attr :line, :map, required: true
  attr :path, :string, required: true
  attr :open?, :any, required: true, doc: "`hits/2`: true, false or :new_only"
  attr :comment_outside_hunks?, :boolean, default: true
  attr :composer, :map, default: nil
  attr :target, :any, default: nil

  defp diff_line(%{line: %{kind: :expand, gap: _gap, remaining: _remaining}} = assigns) do
    ~H"""
    <.expand_trailing_row line={@line} target={@target} />
    """
  end

  defp diff_line(%{line: %{kind: :hunk, gap: _gap, remaining: _remaining}} = assigns) do
    ~H"""
    <.expand_hunk_row line={@line} target={@target} />
    """
  end

  defp diff_line(assigns) do
    expanded? = Map.get(assigns.line, :expanded?, false)

    line_open? = line_open?(expanded?, assigns.open?, assigns.comment_outside_hunks?)

    assigns =
      assign(assigns,
        selected?: line_selected?(assigns.composer, assigns.path, assigns.line),
        expanded?: expanded?,
        line_open?: line_open?
      )

    ~H"""
    <span
      data-kind={@line.kind}
      data-side={side(@line)}
      data-line={number(@line)}
      data-gutter={gutter(@line)}
      data-search={@line.mark}
      class={["viewer-line", @selected? && "viewer-line-selected"]}
    ><.line_button
      :if={hit?(@line_open?, "old") and @line.old}
      path={@path}
      side="old"
      number={@line.old}
      expanded?={@expanded?}
    /><.line_button
      :if={hit?(@line_open?, "new") and @line.new}
      path={@path}
      side="new"
      number={@line.new}
      expanded?={@expanded?}
    />{Phoenix.HTML.raw(@line.html)}</span>
    """
  end

  attr :path, :string, required: true
  attr :side, :string, required: true
  attr :number, :integer, required: true
  attr :expanded?, :boolean, default: false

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
      phx-value-expanded={@expanded? && "true"}
    ></button>
    """
  end

  defp line_open?(true, _open?, false), do: false
  defp line_open?(_expanded?, open?, _comment_outside_hunks?), do: open?
end
