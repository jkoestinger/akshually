defmodule Akshually.Search do
  @moduledoc """
  Search: finding text in the code of a Changeset. It looks in the lines of a diff (added,
  removed and context lines, not hunk headers) and never in Threads.

  Matching ignores case. A match is where the query starts in a line, so a line holding the
  query twice has two matches. Matches come in file order, then line order, then column order.
  """

  use Boundary, top_level?: true, deps: [], exports: []

  @type file :: %{path: String.t(), lines: [%{kind: atom(), text: String.t()}]}
  @type match :: %{path: String.t(), index: non_neg_integer(), start: non_neg_integer()}

  @doc "The matches of `query` in the lines of `files`; none for an empty query."
  @spec find([file()], String.t()) :: [match()]
  def find(_files, ""), do: []

  def find(files, query) do
    needle = String.downcase(query)

    for file <- files,
        {line, index} <- Enum.with_index(file.lines),
        line.kind in [:added, :removed, :context],
        start <- starts(String.downcase(line.text), needle) do
      %{path: file.path, index: index, start: start}
    end
  end

  defp starts(text, needle) do
    text |> :binary.matches(needle) |> Enum.map(fn {start, _length} -> start end)
  end

  @doc "The index of the match after (or before) `current` out of `count`, wrapping round."
  @spec step(non_neg_integer(), non_neg_integer() | nil, :next | :previous) ::
          non_neg_integer() | nil
  def step(0, _current, _direction), do: nil
  def step(_count, nil, _direction), do: 0
  def step(count, current, :next), do: rem(current + 1, count)
  def step(count, current, :previous), do: rem(current - 1 + count, count)
end
