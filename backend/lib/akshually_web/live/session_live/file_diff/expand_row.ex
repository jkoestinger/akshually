defmodule AkshuallyWeb.SessionLive.FileDiff.ExpandRow do
  @moduledoc """
  Expandable `@@` hunk header and trailing hidden-line footer rows for
  `AkshuallyWeb.SessionLive.FileDiff`.
  """

  use AkshuallyWeb, :html

  alias Akshually.Changeset

  @doc "Parses an `expand_gap` event's `gap` parameter (`\"trailing\"` or non-negative integer)."
  @spec parse_gap(String.t()) :: {:ok, Changeset.gap_id()} | :error
  def parse_gap("trailing"), do: {:ok, :trailing}

  def parse_gap(gap) when is_binary(gap) do
    case Integer.parse(gap) do
      {n, ""} when n >= 0 -> {:ok, n}
      _ -> :error
    end
  end

  def parse_gap(_other), do: :error

  @doc ~s[Parses an `expand_gap` event's `direction` parameter (`"up"` or `"down"`).]
  @spec parse_direction(String.t()) :: {:ok, :up | :down} | :error
  def parse_direction("up"), do: {:ok, :up}
  def parse_direction("down"), do: {:ok, :down}
  def parse_direction(_other), do: :error

  attr :line, :map, required: true
  attr :target, :any, default: nil

  @doc "Diff line: expandable `@@` hunk header row with directional controls when more than one chunk remains."
  @spec expand_hunk_row(map()) :: Phoenix.LiveView.Rendered.t()
  def expand_hunk_row(assigns) do
    assigns = assign(assigns, :gap_value, to_string(assigns.line.gap))

    ~H"""
    <span data-kind="hunk" data-gutter="" data-expandable data-search={@line.mark} class="viewer-line"><span class="flex flex-1 items-center gap-2 whitespace-normal"><button
      :if={@line.directional?}
      type="button"
      class="btn btn-ghost btn-xs shrink-0"
      phx-click="expand_gap"
      phx-target={@target}
      phx-value-gap={@gap_value}
      phx-value-direction="down"
      data-expand-gap={@gap_value}
      data-expand-direction="down"
      aria-label={"Expand #{Changeset.expand_chunk()} lines down"}
      title={"Expand #{Changeset.expand_chunk()} lines down"}
    ><.icon name="hero-chevron-down" class="size-3" /></button><button
      :if={@line.directional?}
      type="button"
      class="btn btn-ghost btn-xs shrink-0"
      phx-click="expand_gap"
      phx-target={@target}
      phx-value-gap={@gap_value}
      phx-value-direction="up"
      data-expand-gap={@gap_value}
      data-expand-direction="up"
      aria-label={"Expand #{Changeset.expand_chunk()} lines up"}
      title={"Expand #{Changeset.expand_chunk()} lines up"}
    ><.icon name="hero-chevron-up" class="size-3" /></button><button
      type="button"
      phx-click="expand_gap"
      phx-target={@target}
      phx-value-gap={@gap_value}
      phx-value-direction="up"
      data-expand-hunk={@gap_value}
      data-expand-gap={!@line.directional? && @gap_value}
      data-expand-direction={!@line.directional? && "up"}
      class="flex w-full flex-1 cursor-pointer items-center gap-2 text-left hover:underline"
    ><.icon :if={!@line.directional?} name="hero-chevron-up" class="size-3 shrink-0" /><span>{Phoenix.HTML.raw(
      @line.html
    )}</span><span class="text-xs">({hidden_label(@line.remaining)})</span></button></span></span>
    """
  end

  attr :line, :map, required: true
  attr :target, :any, default: nil

  @doc "Diff line: expandable trailing footer row below the last hunk when hidden lines remain."
  @spec expand_trailing_row(map()) :: Phoenix.LiveView.Rendered.t()
  def expand_trailing_row(assigns) do
    assigns = assign(assigns, :gap_value, to_string(assigns.line.gap))

    ~H"""
    <span data-kind="expand" data-gutter="" data-expandable class="viewer-line"><button
      type="button"
      phx-click="expand_gap"
      phx-target={@target}
      phx-value-gap={@gap_value}
      phx-value-direction="down"
      data-expand-gap={@gap_value}
      data-expand-direction="down"
      class="flex w-full flex-1 cursor-pointer items-center gap-2 whitespace-normal text-left hover:underline"
    ><.icon name="hero-chevron-down" class="size-3 shrink-0" /><span>{trailing_label(@line.remaining)}</span></button></span>
    """
  end

  defp hidden_label(1), do: "1 hidden line"
  defp hidden_label(count), do: "#{count} hidden lines"

  defp trailing_label(remaining) do
    chunk = Changeset.expand_chunk()

    if remaining <= chunk do
      "Expand #{hidden_label(remaining)}"
    else
      "Expand #{chunk} lines (#{hidden_label(remaining)})"
    end
  end
end
