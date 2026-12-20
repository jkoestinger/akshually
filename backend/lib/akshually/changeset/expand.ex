defmodule Akshually.Changeset.Expand do
  @moduledoc """
  Pure hidden-line gap calculation and context expansion for `Akshually.Changeset`.
  """

  alias Akshually.Changeset.Diff
  alias Akshually.Changeset.FileDiff

  # Reveals enough surrounding code to orient the reader without flooding the diff; matches
  # standard code-review viewers and keeps each click scannable (#264).
  @expand_chunk 20

  @typedoc "Identifier of a collapsible gap: 0-based hunk index for gaps before a hunk, or `:trailing`."
  @type gap_id :: non_neg_integer() | :trailing

  @typedoc "A collapsible run of unchanged lines outside the diff's hunks."
  @type gap :: %{
          id: gap_id(),
          kind: :above | :between | :trailing,
          old_start: pos_integer(),
          new_start: pos_integer(),
          count: pos_integer()
        }

  @typedoc "How many lines have been revealed from the top (`:down`) and bottom (`:up`) of a gap."
  @type expansion :: %{down: non_neg_integer(), up: non_neg_integer()}

  @typedoc "Per-file expansion state, keyed by `t:gap_id/0`."
  @type expansions :: %{optional(gap_id()) => expansion()}

  @doc "The number of hidden lines revealed per expansion click."
  @spec expand_chunk() :: pos_integer()
  def expand_chunk, do: @expand_chunk

  @doc """
  Computes the expandable hidden-line gaps of a coloured `file`, keyed by `t:gap_id/0`.

  Returns an empty map for binary, added, deleted, or uncoloured files, and omits gaps with
  zero hidden lines (such as a first hunk starting at line 1 or adjacent hunks).
  """
  @spec gaps(FileDiff.t()) :: %{optional(gap_id()) => gap()}
  def gaps(%FileDiff{binary?: true}), do: %{}
  def gaps(%FileDiff{status: status}) when status != :modified, do: %{}
  def gaps(%FileDiff{source_lines: nil}), do: %{}

  def gaps(%FileDiff{lines: lines, source_lines: %{old_count: old_count, new: new_lines}}) do
    new_count = tuple_size(new_lines)
    headers = hunk_headers(lines)

    if headers == [] do
      %{}
    else
      headers
      |> collect_hunk_gaps(old_count, new_count)
      |> maybe_put_trailing_gap(List.last(headers), old_count, new_count)
    end
  end

  defp hunk_headers(lines) do
    for %{kind: :hunk, text: text} <- lines,
        {:ok, header} <- [Diff.hunk_header(text)],
        do: header
  end

  defp collect_hunk_gaps([first | rest], old_count, new_count) do
    initial =
      case above_gap(first, old_count, new_count) do
        nil -> %{}
        gap -> %{0 => gap}
      end

    {gaps, _prev} =
      rest
      |> Enum.with_index(1)
      |> Enum.reduce({initial, first}, fn {header, idx}, {acc, prev} ->
        acc =
          case between_gap(idx, prev, header, old_count, new_count) do
            nil -> acc
            gap -> Map.put(acc, idx, gap)
          end

        {acc, header}
      end)

    gaps
  end

  defp above_gap(
         %{old_start: os, old_count: oc, new_start: ns, new_count: nc},
         old_count,
         new_count
       ) do
    old_first = first_line(os, oc)
    new_first = first_line(ns, nc)
    count = min(min(old_first - 1, new_first - 1), min(old_count, new_count))

    if count > 0 do
      %{id: 0, kind: :above, old_start: 1, new_start: 1, count: count}
    end
  end

  defp between_gap(idx, prev, curr, old_count, new_count) do
    old_start = next_line(prev.old_start, prev.old_count)
    new_start = next_line(prev.new_start, prev.new_count)
    old_end = min(first_line(curr.old_start, curr.old_count) - 1, old_count)
    new_end = min(first_line(curr.new_start, curr.new_count) - 1, new_count)
    count = min(old_end - old_start + 1, new_end - new_start + 1)

    if count > 0 do
      %{id: idx, kind: :between, old_start: old_start, new_start: new_start, count: count}
    end
  end

  defp maybe_put_trailing_gap(gaps, last, old_count, new_count) do
    old_start = next_line(last.old_start, last.old_count)
    new_start = next_line(last.new_start, last.new_count)
    count = min(old_count - old_start + 1, new_count - new_start + 1)

    if count > 0 do
      Map.put(gaps, :trailing, %{
        id: :trailing,
        kind: :trailing,
        old_start: old_start,
        new_start: new_start,
        count: count
      })
    else
      gaps
    end
  end

  @doc """
  Advances `expansions` for `gap_id` in `direction` (`:up` or `:down`) by up to
  `#{@expand_chunk}` lines, or all remaining lines in the gap when `#{@expand_chunk}` or fewer
  remain. Returns `expansions` unchanged when `gap_id` does not exist or is already fully
  expanded.
  """
  @spec expand_gap(FileDiff.t(), expansions(), gap_id(), :up | :down) :: expansions()
  def expand_gap(%FileDiff{} = file, expansions, gap_id, direction)
      when direction in [:up, :down] do
    case Map.get(gaps(file), gap_id) do
      nil ->
        expansions

      gap ->
        current = Map.get(expansions, gap_id, %{down: 0, up: 0})
        remaining = max(gap.count - current.down - current.up, 0)

        if remaining == 0 do
          expansions
        else
          step = min(@expand_chunk, remaining)
          updated = advance(gap.kind, direction, current, step)
          Map.put(expansions, gap_id, updated)
        end
    end
  end

  @doc """
  Materialises `expansions` into `lines` (which may carry `:mark` from Search), annotating
  remaining expandable `@@` hunk headers with `:gap`, `:remaining`, and `:directional?`,
  removing fully expanded `@@` headers, and appending a `:trailing` `:expand` footer line
  when hidden lines remain after the last hunk.
  """
  @spec expand_lines(FileDiff.t(), [map()], expansions()) :: [map()]
  def expand_lines(%FileDiff{source_lines: nil}, lines, _expansions), do: lines

  def expand_lines(%FileDiff{source_lines: %{new: new_lines}} = file, lines, expansions) do
    file_gaps = gaps(file)

    if map_size(file_gaps) == 0 do
      lines
    else
      {expanded, _hunk_idx} =
        Enum.flat_map_reduce(lines, 0, fn
          %{kind: :hunk} = line, idx ->
            {expand_hunk(line, idx, Map.get(file_gaps, idx), expansions, new_lines), idx + 1}

          line, idx ->
            {[line], idx}
        end)

      expanded ++ expand_trailing(Map.get(file_gaps, :trailing), expansions, new_lines)
    end
  end

  defp advance(:above, _direction, %{down: down, up: up}, step),
    do: %{down: down, up: up + step}

  defp advance(:trailing, _direction, %{down: down, up: up}, step),
    do: %{down: down + step, up: up}

  defp advance(:between, :down, %{down: down, up: up}, step),
    do: %{down: down + step, up: up}

  defp advance(:between, :up, %{down: down, up: up}, step),
    do: %{down: down, up: up + step}

  defp expand_hunk(line, _idx, nil, _expansions, _new_lines), do: [line]

  defp expand_hunk(line, idx, gap, expansions, new_lines) do
    %{down: down, up: up} = Map.get(expansions, idx, %{down: 0, up: 0})
    remaining = max(gap.count - down - up, 0)
    top = materialize(new_lines, gap.old_start, gap.new_start, down)

    bottom =
      materialize(
        new_lines,
        gap.old_start + gap.count - up,
        gap.new_start + gap.count - up,
        up
      )

    if remaining == 0 do
      top ++ bottom
    else
      annotated =
        Map.merge(line, %{
          gap: idx,
          remaining: remaining,
          directional?: gap.kind == :between and remaining > @expand_chunk
        })

      top ++ [annotated] ++ bottom
    end
  end

  defp expand_trailing(nil, _expansions, _new_lines), do: []

  defp expand_trailing(gap, expansions, new_lines) do
    %{down: down} = Map.get(expansions, :trailing, %{down: 0, up: 0})
    remaining = max(gap.count - down, 0)
    revealed = materialize(new_lines, gap.old_start, gap.new_start, down)

    if remaining == 0 do
      revealed
    else
      footer = %{
        kind: :expand,
        gap: :trailing,
        remaining: remaining,
        text: "",
        html: "",
        old: nil,
        new: nil,
        mark: nil
      }

      revealed ++ [footer]
    end
  end

  defp materialize(_new_lines, _old_start, _new_start, 0), do: []

  defp materialize(new_lines, old_start, new_start, count) do
    for offset <- 0..(count - 1)//1 do
      old_n = old_start + offset
      new_n = new_start + offset

      %{
        kind: :context,
        text: "",
        html: elem(new_lines, new_n - 1),
        old: old_n,
        new: new_n,
        expanded?: true,
        mark: nil
      }
    end
  end

  # In unified diff headers, a 0-count hunk anchors after `start` (e.g. `@@ -5,0 +6,2 @@`),
  # so the hunk's first position and the next unchanged line are both `start + 1`; a
  # non-empty hunk starts at `start` and ends at `start + count - 1`.
  defp first_line(start, 0), do: start + 1
  defp first_line(start, _count), do: start

  defp next_line(start, 0), do: start + 1
  defp next_line(start, count), do: start + count
end
