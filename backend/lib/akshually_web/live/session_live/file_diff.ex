defmodule AkshuallyWeb.SessionLive.FileDiff do
  @moduledoc """
  One file of the Changeset in the Window: a placeholder as tall as the file will be until the
  page says the file is near the viewport, then its coloured lines. A markdown file can be
  switched to its Rendered view, rendered text with the blocks of changed lines tinted.

  A component of its own, so that showing one file patches that file and not all of them.
  The page tells it, with `send_update`, its coloured lines, its Rendered view and the marks
  Search put on its lines (a map of line index to `:match` or `:current`).
  """

  use AkshuallyWeb, :live_component

  @impl true
  def update(assigns, socket) do
    {:ok,
     socket
     |> assign_new(:coloured, fn -> nil end)
     |> assign_new(:rendered, fn -> nil end)
     |> assign_new(:marks, fn -> %{} end)
     |> assign(assigns)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <section
      id={"section-" <> @file.path}
      data-file={@file.path}
      data-state={state(@file, @coloured, @rendered)}
      data-current={current(@marks)}
      phx-hook=".SearchScroll"
      class="rounded-box border border-base-300"
    >
      <h2 class="flex items-center border-b border-base-300 bg-base-200 px-3 py-2 font-mono text-sm">
        {@file.path}
        <span :if={@file.status != :modified} class="badge badge-sm ml-2">{@file.status}</span>
        <button
          :if={markdown?(@file)}
          type="button"
          phx-click="toggle_rendered"
          phx-value-path={@file.path}
          class="btn btn-xs btn-ghost ml-auto font-sans"
        >
          {if @rendered, do: "Diff", else: "Rendered"}
        </button>
      </h2>
      <p :if={@file.binary?} class="px-3 py-2 text-sm opacity-70">Binary file</p>
      <div
        :if={state(@file, @coloured, @rendered) == "waiting"}
        id={"waiting-" <> @file.path}
        phx-hook="AkshuallyWeb.SessionLive.Show.NearViewport"
        data-path={@file.path}
        style={"min-height: #{length(@file.lines) * 1.25}rem"}
      >
      </div>
      <pre
        :if={@coloured && !@rendered}
        class="viewer overflow-x-auto text-sm"
      ><code><.diff_line :for={{line, index} <- Enum.with_index(@coloured.lines)} line={line} mark={@marks[index]} /></code></pre>
      <div :if={@rendered} data-rendered class="rendered space-y-2 p-4">
        <p :if={@rendered.removed > 0} class="text-sm opacity-70">
          {@rendered.removed} {if @rendered.removed == 1, do: "line", else: "lines"} removed, see the diff
        </p>
        <div
          :for={block <- @rendered.blocks}
          data-block
          data-changed={block.changed? || nil}
          data-search={block_mark(block, @marks)}
          class="rendered-block"
        >
          {Phoenix.HTML.raw(block.html)}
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

  # The line numbers and the +/- are drawn from `data-gutter` by CSS, so they are not text
  # and are not copied with it. A line is a block, so a copy breaks lines without a newline.
  attr :line, :map, required: true
  attr :mark, :atom, default: nil

  defp diff_line(assigns) do
    ~H"""
    <span data-kind={@line.kind} data-gutter={gutter(@line)} data-search={@mark} class="viewer-line">{Phoenix.HTML.raw(
      @line.html
    )}</span>
    """
  end

  defp gutter(%{kind: kind, old: old, new: new}) when kind in [:added, :removed, :context] do
    marker = %{added: "+", removed: "-", context: " "}[kind]
    "#{pad(old)} #{pad(new)} #{marker}"
  end

  defp gutter(_line), do: ""

  defp pad(nil), do: "    "
  defp pad(number), do: number |> Integer.to_string() |> String.pad_leading(4)
end
