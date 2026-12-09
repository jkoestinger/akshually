defmodule AkshuallyWeb.SessionLive.FileDiff do
  @moduledoc """
  One file of the Changeset in the Window: a placeholder as tall as the file will be until the
  page says the file is near the viewport, then its coloured lines, stacked or side by side,
  with the file's Threads after the lines they are anchored on and the composer where a new
  Thread is being written.

  A component of its own, so that showing one file patches that file and not all of them.
  """

  use AkshuallyWeb, :live_component

  import AkshuallyWeb.ThreadComponents

  alias Akshually.Changeset

  @impl true
  def update(%{coloured: coloured}, socket), do: {:ok, assign(socket, :coloured, coloured)}

  def update(assigns, socket) do
    {:ok, socket |> assign(assigns) |> assign_new(:coloured, fn -> nil end)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <section
      data-file={@file.path}
      data-state={state(@file, @coloured)}
      data-layout={@layout}
      class="rounded-box border border-base-300"
    >
      <h2 class="flex items-center border-b border-base-300 bg-base-200 px-3 py-2 font-mono text-sm">
        {@file.path}
        <span :if={@file.status != :modified} class="badge badge-sm ml-2">{@file.status}</span>
        <button
          :if={@open?}
          class="btn btn-ghost btn-xs ml-auto"
          phx-click="comment_on_file"
          phx-value-path={@file.path}
          data-file-comment={@file.path}
        >
          Comment on file
        </button>
      </h2>
      <p :if={@file.binary?} class="px-3 py-2 text-sm opacity-70">Binary file</p>
      <%!-- Until the lines are shown, there is no line to put a Thread after. --%>
      <.thread
        :for={thread <- if(@coloured, do: unplaced(@threads, @coloured), else: @threads)}
        thread={thread}
        editing={@editing}
      />
      <div
        :if={state(@file, @coloured) == "waiting"}
        id={"waiting-" <> @file.path}
        phx-hook="AkshuallyWeb.SessionLive.Show.NearViewport"
        data-path={@file.path}
        style={"min-height: #{length(@file.lines) * 1.25}rem"}
      >
      </div>
      <div :if={@coloured && @layout == :stacked} class="viewer overflow-x-auto text-sm font-mono">
        <%= for line <- @coloured.lines do %>
          <.diff_line line={line} path={@file.path} open?={@open?} composer={@composer} />
          <.annotations
            threads={after_numbers(@threads, line.old, line.new)}
            composer={@composer}
            numbers={{line.old, line.new}}
            editing={@editing}
          />
        <% end %>
      </div>
      <div :if={@coloured && @layout == :side_by_side} class="viewer viewer-sbs text-sm font-mono">
        <%= for row <- Changeset.side_by_side(@coloured.lines) do %>
          <div data-row class="viewer-row">
            <.row row={row} path={@file.path} open?={@open?} composer={@composer} />
          </div>
          <.annotations
            threads={after_numbers(@threads, row_old(row), row_new(row))}
            composer={@composer}
            numbers={{row_old(row), row_new(row)}}
            editing={@editing}
          />
        <% end %>
      </div>
    </section>
    """
  end

  # The Threads and the composer drawn after a line (or a row): those anchored on the line
  # their range ends at, on the old or the new side.
  attr :threads, :list, required: true
  attr :composer, :map, default: nil
  attr :numbers, :any, required: true, doc: "the old and new line numbers it follows"
  attr :editing, :string, default: nil

  defp annotations(assigns) do
    ~H"""
    <.thread :for={thread <- @threads} thread={thread} editing={@editing} />
    <.composer :if={composer_after?(@composer, @numbers)} anchor={@composer.anchor} />
    """
  end

  # A row of the side-by-side layout: the old line on the left and the new on the right, or a
  # hunk header or note across both.
  attr :row, :any, required: true
  attr :path, :string, required: true
  attr :open?, :boolean, required: true
  attr :composer, :map, default: nil

  defp row(%{row: {:full, line}} = assigns) do
    assigns = assign(assigns, :line, line)

    ~H"""
    <.diff_line line={@line} path={@path} open?={@open?} composer={@composer} />
    """
  end

  defp row(%{row: {left, right}} = assigns) do
    assigns = assign(assigns, left: left, right: right)

    ~H"""
    <.cell line={@left} side="old" path={@path} open?={@open?} composer={@composer} />
    <.cell line={@right} side="new" path={@path} open?={@open?} composer={@composer} />
    """
  end

  attr :line, :map, default: nil
  attr :side, :string, required: true
  attr :path, :string, required: true
  attr :open?, :boolean, required: true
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
      class={["viewer-line", selected?(@composer, @path, @side, @number) && "viewer-line-selected"]}
    ><.hit :if={@open? and @number} path={@path} side={@side} number={@number} />{Phoenix.HTML.raw(
      @line.html
    )}</span>
    """
  end

  defp cell_gutter(line, "old"), do: pad(line.old) <> " " <> marker(line.kind)
  defp cell_gutter(line, "new"), do: pad(line.new) <> " " <> marker(line.kind)

  defp marker(:added), do: "+"
  defp marker(:removed), do: "-"
  defp marker(_context), do: " "

  defp state(%{binary?: true}, _coloured), do: "binary"
  defp state(_file, nil), do: "waiting"
  defp state(_file, _coloured), do: "shown"

  # The line numbers and the +/- are drawn from `data-gutter` by CSS, so they are not text
  # and are not copied with it. A line is a block, so a copy breaks lines without a newline.
  # The buttons over the two numbers start a Thread on that side of the line.
  attr :line, :map, required: true
  attr :path, :string, required: true
  attr :open?, :boolean, required: true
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
      class={["viewer-line", @selected? && "viewer-line-selected"]}
    ><.hit :if={@open? and @line.old} path={@path} side="old" number={@line.old} /><.hit
      :if={@open? and @line.new}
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
  defp hit(assigns) do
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

  defp after_numbers(threads, old, new) do
    Enum.filter(threads, &(&1.end_line == number_on(%{old: old, new: new}, &1.side)))
  end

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
