defmodule AkshuallyWeb.SessionLive.FileDiff do
  @moduledoc """
  One file of the Changeset in the Window: a placeholder as tall as the file will be until the
  page says the file is near the viewport, then its coloured lines, with the file's Threads
  after the lines they are anchored on and the composer where a new Thread is being written.

  A component of its own, so that showing one file patches that file and not all of them.
  """

  use AkshuallyWeb, :live_component

  import AkshuallyWeb.ThreadComponents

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
      <div :if={@coloured} class="viewer overflow-x-auto text-sm font-mono">
        <%= for line <- @coloured.lines do %>
          <.diff_line
            line={line}
            path={@file.path}
            open?={@open?}
            selected?={selected?(@composer, line)}
          />
          <.thread :for={thread <- after_line(@threads, line)} thread={thread} editing={@editing} />
          <.composer :if={composer_after?(@composer, line)} anchor={@composer.anchor} />
        <% end %>
      </div>
    </section>
    """
  end

  defp state(%{binary?: true}, _coloured), do: "binary"
  defp state(_file, nil), do: "waiting"
  defp state(_file, _coloured), do: "shown"

  # The line numbers and the +/- are drawn from `data-gutter` by CSS, so they are not text
  # and are not copied with it. A line is a block, so a copy breaks lines without a newline.
  # The buttons over the two numbers start a Thread on that side of the line.
  attr :line, :map, required: true
  attr :path, :string, required: true
  attr :open?, :boolean, required: true
  attr :selected?, :boolean, required: true

  defp diff_line(assigns) do
    ~H"""
    <span
      data-kind={@line.kind}
      data-gutter={gutter(@line)}
      class={["viewer-line", @selected? && "viewer-line-selected"]}
    ><button
      :for={{side, number} <- [{"old", @line.old}, {"new", @line.new}]}
      :if={@open? and number != nil}
      type="button"
      class="line-hit"
      data-side={side}
      data-anchor={"#{@path}:#{side}:#{number}"}
      aria-label={"Comment on #{side} line #{number}"}
      phx-click="select_line"
      phx-value-path={@path}
      phx-value-side={side}
      phx-value-line={number}
    ></button>{Phoenix.HTML.raw(@line.html)}</span>
    """
  end

  defp gutter(%{kind: kind, old: old, new: new}) when kind in [:added, :removed, :context] do
    marker = %{added: "+", removed: "-", context: " "}[kind]
    "#{pad(old)} #{pad(new)} #{marker}"
  end

  defp gutter(_line), do: ""

  defp pad(nil), do: "    "
  defp pad(number), do: number |> Integer.to_string() |> String.pad_leading(4)

  # The Threads drawn after `line`: those anchored on the line their range ends at.
  defp after_line(threads, line),
    do: Enum.filter(threads, &(&1.end_line == number_on(line, &1.side)))

  # Threads whose last line isn't in the diff (outside its hunks) show above the lines.
  defp unplaced(threads, coloured) do
    Enum.reject(threads, fn thread ->
      Enum.any?(coloured.lines, &(thread.end_line == number_on(&1, thread.side)))
    end)
  end

  defp number_on(line, :old), do: line.old
  defp number_on(line, :new), do: line.new

  defp composer_after?(%{anchor: anchor}, line), do: anchor.end == number_on(line, anchor.side)
  defp composer_after?(nil, _line), do: false

  defp selected?(%{anchor: anchor}, line),
    do: number_on(line, anchor.side) in anchor.start..anchor.end//1

  defp selected?(nil, _line), do: false
end
