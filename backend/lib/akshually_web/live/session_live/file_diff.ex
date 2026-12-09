defmodule AkshuallyWeb.SessionLive.FileDiff do
  @moduledoc """
  One file of the Changeset in the Window: a placeholder as tall as the file will be until the
  page says the file is near the viewport, then its coloured lines.

  A component of its own, so that showing one file patches that file and not all of them.
  """

  use AkshuallyWeb, :live_component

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
      <h2 class="border-b border-base-300 bg-base-200 px-3 py-2 font-mono text-sm">
        {@file.path}
        <span :if={@file.status != :modified} class="badge badge-sm ml-2">{@file.status}</span>
      </h2>
      <p :if={@file.binary?} class="px-3 py-2 text-sm opacity-70">Binary file</p>
      <div
        :if={state(@file, @coloured) == "waiting"}
        id={"waiting-" <> @file.path}
        phx-hook="AkshuallyWeb.SessionLive.Show.NearViewport"
        data-path={@file.path}
        style={"min-height: #{length(@file.lines) * 1.25}rem"}
      >
      </div>
      <pre :if={@coloured && @layout == :stacked} class="viewer overflow-x-auto text-sm"><code><.diff_line :for={line <- @coloured.lines} line={line} /></code></pre>
      <div :if={@coloured && @layout == :side_by_side} class="viewer viewer-sbs text-sm">
        <div :for={row <- Changeset.side_by_side(@coloured.lines)} data-row class="viewer-row">
          <.row row={row} />
        </div>
      </div>
    </section>
    """
  end

  # A row of the side-by-side layout: the old line on the left and the new on the right, or a
  # hunk header or note across both.
  attr :row, :any, required: true

  defp row(%{row: {:full, line}} = assigns) do
    assigns = assign(assigns, :line, line)

    ~H"""
    <.diff_line line={@line} />
    """
  end

  defp row(%{row: {left, right}} = assigns) do
    assigns = assign(assigns, left: left, right: right)

    ~H"""
    <.cell line={@left} side="old" />
    <.cell line={@right} side="new" />
    """
  end

  attr :line, :map, default: nil
  attr :side, :string, required: true

  defp cell(%{line: nil} = assigns) do
    ~H"""
    <span data-kind="empty" data-side={@side} class="viewer-line"></span>
    """
  end

  defp cell(assigns) do
    ~H"""
    <span
      data-kind={@line.kind}
      data-side={@side}
      data-line={Map.fetch!(@line, if(@side == "old", do: :old, else: :new))}
      data-gutter={cell_gutter(@line, @side)}
      class="viewer-line"
    >{Phoenix.HTML.raw(@line.html)}</span>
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
  attr :line, :map, required: true

  defp diff_line(assigns) do
    ~H"""
    <span
      data-kind={@line.kind}
      data-side={side(@line)}
      data-line={number(@line)}
      data-gutter={gutter(@line)}
      class="viewer-line"
    >{Phoenix.HTML.raw(@line.html)}</span>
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
end
