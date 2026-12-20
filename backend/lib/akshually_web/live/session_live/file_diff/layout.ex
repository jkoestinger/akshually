defmodule AkshuallyWeb.SessionLive.FileDiff.Layout do
  @moduledoc """
  Pure presentation, Search mark, gutter, and Thread or composer placement rules for one file
  in `AkshuallyWeb.SessionLive.FileDiff`.
  """

  alias Akshually.Changeset
  alias Akshually.Changeset.FileDiff

  # A file that changes more than this many lines, or whose diff takes more than this many
  # bytes, starts folded: drawing it would drown the rest of the Review.
  @large_lines 2_000
  @large_bytes 1024 * 1024

  # --- File classification and fold state ---

  @doc """
  Whether `file` exceeds the changed-line (`#{@large_lines}`) or diff-byte (`#{@large_bytes}`)
  thresholds that make it start folded.
  """
  @spec large?(FileDiff.t()) :: boolean()
  def large?(file) do
    changed = Enum.count(file.lines, &(&1.kind in [:added, :removed]))
    changed > @large_lines or Enum.sum_by(file.lines, &byte_size(&1.text)) > @large_bytes
  end

  @doc """
  Whether `file` should start folded when first rendered: true when it is generated, ticked
  as `viewed?`, or `large?/1`.
  """
  @spec start_folded?(FileDiff.t(), boolean()) :: boolean()
  def start_folded?(file, viewed?), do: file.generated? or viewed? or large?(file)

  @doc """
  The `data-state` value for `file` given its `coloured` lines and `rendered` view: `"binary"`,
  `"rendered"`, `"waiting"`, or `"shown"`, in that precedence order.
  """
  @spec state(FileDiff.t(), map() | nil, map() | nil) :: String.t()
  def state(%{binary?: true}, _coloured, _rendered), do: "binary"
  def state(_file, _coloured, rendered) when rendered != nil, do: "rendered"
  def state(_file, nil, _rendered), do: "waiting"
  def state(_file, _coloured, _rendered), do: "shown"

  @doc """
  Whether `file` can be shown in its Rendered view: a non-binary `.md` or `.markdown` file
  (matched case-insensitively).
  """
  @spec markdown?(FileDiff.t()) :: boolean()
  def markdown?(%{binary?: true}), do: false

  def markdown?(%{path: path}),
    do: path |> String.downcase() |> String.ends_with?([".md", ".markdown"])

  @doc """
  The number of `:added` and `:removed` lines in `file`, or `nil` when `file` is binary or
  has no added or removed lines.
  """
  @spec line_counts(FileDiff.t()) :: %{added: non_neg_integer(), removed: non_neg_integer()} | nil
  def line_counts(%{binary?: true}), do: nil

  def line_counts(%{lines: lines}) do
    case Enum.reduce(lines, {0, 0}, fn
           %{kind: :added}, {added, removed} -> {added + 1, removed}
           %{kind: :removed}, {added, removed} -> {added, removed + 1}
           _other, acc -> acc
         end) do
      {0, 0} -> nil
      {added, removed} -> %{added: added, removed: removed}
    end
  end

  # --- Search marks ---

  @doc """
  Adds `:mark` from `marks` (keyed by 0-based line index) to each line in `lines`, so a
  side-by-side row keeps its Search mark after pairing.
  """
  @spec marked([map()], %{optional(non_neg_integer()) => :match | :current}) :: [map()]
  def marked(lines, marks) do
    lines
    |> Enum.with_index()
    |> Enum.map(fn {line, index} -> Map.put(line, :mark, marks[index]) end)
  end

  @doc """
  Marks `coloured`'s original diff lines with Search `marks`, then materialises `expansions`
  so Search marks stay anchored to original diff lines regardless of expanded context or
  removed `@@` headers.
  """
  @spec visible_lines(FileDiff.t(), %{optional(non_neg_integer()) => :match | :current}, map()) ::
          [map()]
  def visible_lines(coloured, marks, expansions) do
    marked_lines = marked(coloured.lines, marks)
    Changeset.expand_lines(coloured, marked_lines, expansions)
  end

  @doc """
  The 0-based line index holding the `:current` Search match in `marks`, or `nil` when none.
  """
  @spec current(%{optional(non_neg_integer()) => :match | :current}) :: non_neg_integer() | nil
  def current(marks) do
    Enum.find_value(marks, fn {index, kind} -> kind == :current && index end)
  end

  @doc """
  The Search mark (`"current"`, `"match"`, or `nil`) for a Rendered view `block` whose 1-based
  line range is `block.first..block.last`, against 0-based `marks`. `:current` takes precedence
  over `:match`.
  """
  @spec block_mark(
          %{first: pos_integer(), last: pos_integer()},
          %{optional(non_neg_integer()) => :match | :current}
        ) :: String.t() | nil
  def block_mark(block, marks) do
    kinds = for line <- block.first..block.last//1, kind = marks[line - 1], do: kind

    cond do
      :current in kinds -> "current"
      kinds != [] -> "match"
      true -> nil
    end
  end

  # --- Line and cell formatting, commentability ---

  @doc """
  Which sides of a line can be clicked to start a Thread: `false` when the Session is not
  `open?`, `:new_only` in the `:since_last_round` view (an old line there is the Round's code,
  which a Thread can't be anchored on), or `true` for both sides.
  """
  @spec hits(boolean(), atom()) :: boolean() | :new_only
  def hits(false, _view), do: false
  def hits(true, :since_last_round), do: :new_only
  def hits(true, _view), do: true

  @doc """
  Whether `side` (`"old"` or `"new"`) can be clicked given the commentability returned by
  `hits/2`.
  """
  @spec hit?(boolean() | :new_only, String.t()) :: boolean()
  def hit?(open, "new"), do: open != false
  def hit?(open, "old"), do: open == true

  @doc """
  The side a diff `line` belongs to: `"old"` for `:removed`, `"new"` for `:added` or
  `:context`, and `nil` for a hunk header or note.
  """
  @spec side(map()) :: String.t() | nil
  def side(%{kind: :removed}), do: "old"
  def side(%{kind: kind}) when kind in [:added, :context], do: "new"
  def side(_hunk_or_note), do: nil

  @doc """
  The primary line number of a diff `line`: `old` for `:removed`, `new` for `:added` or
  `:context`, and `nil` for a hunk header or note.
  """
  @spec number(map()) :: pos_integer() | nil
  def number(%{kind: :removed, old: old}), do: old
  def number(%{kind: kind, new: new}) when kind in [:added, :context], do: new
  def number(_hunk_or_note), do: nil

  @doc """
  The stacked-layout `data-gutter` string for `line` (4-character padded old and new numbers
  plus marker), or `""` for a hunk header or note.
  """
  @spec gutter(map()) :: String.t()
  def gutter(%{kind: kind, old: old, new: new}) when kind in [:added, :removed, :context] do
    "#{pad(old)} #{pad(new)} #{marker(kind)}"
  end

  def gutter(_line), do: ""

  @doc """
  The side-by-side cell `data-gutter` string for `line` on `side` (`"old"` or `"new"`).
  """
  @spec cell_gutter(map(), String.t()) :: String.t()
  def cell_gutter(line, "old"), do: pad(line.old) <> " " <> marker(line.kind)
  def cell_gutter(line, "new"), do: pad(line.new) <> " " <> marker(line.kind)

  defp marker(:added), do: "+"
  defp marker(:removed), do: "-"
  defp marker(_context), do: " "

  defp pad(nil), do: "    "
  defp pad(number), do: number |> Integer.to_string() |> String.pad_leading(4)

  @doc """
  The old-side line number of a side-by-side `row`, or `nil` for a `{:full, line}` row or an
  empty left cell.
  """
  @spec row_old({:full, map()} | {map() | nil, map() | nil}) :: pos_integer() | nil
  def row_old({:full, _line}), do: nil
  def row_old({left, _right}), do: left && left.old

  @doc """
  The new-side line number of a side-by-side `row`, or `nil` for a `{:full, line}` row or an
  empty right cell.
  """
  @spec row_new({:full, map()} | {map() | nil, map() | nil}) :: pos_integer() | nil
  def row_new({:full, _line}), do: nil
  def row_new({_left, right}), do: right && right.new

  # --- Threads and composer placement ---

  @doc "Filters `threads` to those anchored to the whole file (`kind: :file`)."
  @spec whole_file_threads([map()]) :: [map()]
  def whole_file_threads(threads), do: Enum.filter(threads, &(&1.kind == :file))

  @doc "Filters `threads` to those anchored to lines (`kind: :lines`)."
  @spec line_threads([map()]) :: [map()]
  def line_threads(threads), do: Enum.filter(threads, &(&1.kind == :lines))

  @doc "Whether `composer` is anchored to the whole file (`kind: :file`)."
  @spec file_composer?(map() | nil) :: boolean()
  def file_composer?(%{anchor: %{kind: :file}}), do: true
  def file_composer?(_composer), do: false

  @doc """
  The line Threads from `threads` whose `end_line` matches `old` (when anchored on `:old`)
  or `new` (when anchored on `:new`).
  """
  @spec after_numbers([map()], pos_integer() | nil, pos_integer() | nil) :: [map()]
  def after_numbers(threads, old, new) do
    threads
    |> line_threads()
    |> Enum.filter(&(&1.end_line == number_on(%{old: old, new: new}, &1.side)))
  end

  @doc """
  The line Threads from `threads` to display above the diff body: none in the Rendered view
  (which has no lines to anchor on), all line Threads while `coloured` lines have not loaded,
  and otherwise those whose `end_line` is outside the visible lines (accepts either a list of
  lines or a map/struct carrying `:lines`).
  """
  @spec shown_above([map()], [map()] | map() | nil, map() | nil) :: [map()]
  def shown_above(_threads, _coloured, rendered) when rendered != nil, do: []
  def shown_above(threads, nil, _rendered), do: line_threads(threads)

  def shown_above(threads, %{lines: lines}, _rendered),
    do: threads |> line_threads() |> unplaced(lines)

  def shown_above(threads, lines, _rendered) when is_list(lines),
    do: threads |> line_threads() |> unplaced(lines)

  # Threads whose last line isn't in the diff (outside its hunks) show above the lines.
  defp unplaced(threads, lines) do
    Enum.reject(threads, fn thread ->
      Enum.any?(lines, &(thread.end_line == number_on(&1, thread.side)))
    end)
  end

  defp number_on(numbers, :old), do: numbers.old
  defp number_on(numbers, :new), do: numbers.new

  @doc """
  Whether `composer` is a line composer ending at `{old, new}` on its anchored side.
  """
  @spec composer_after?(map() | nil, {pos_integer() | nil, pos_integer() | nil}) :: boolean()
  def composer_after?(%{anchor: %{side: side, end: last}}, {old, new}),
    do: last == number_on(%{old: old, new: new}, side)

  def composer_after?(_composer, _numbers), do: false

  @doc """
  Whether stacked diff `line` in `path` falls within `composer`'s selected line range on
  either its old or new side.
  """
  @spec line_selected?(map() | nil, String.t(), map()) :: boolean()
  def line_selected?(composer, path, line) do
    selected?(composer, path, "old", line.old) or selected?(composer, path, "new", line.new)
  end

  @doc """
  Whether line `number` on `side_name` (`"old"` or `"new"`) of `path` falls within
  `composer`'s selected line range.
  """
  @spec selected?(map() | nil, String.t(), String.t(), pos_integer() | nil) :: boolean()
  def selected?(%{anchor: %{path: path, side: side} = anchor}, path, side_name, number)
      when is_integer(number) do
    Atom.to_string(side) == side_name and number in anchor.start..anchor.end//1
  end

  def selected?(_composer, _path, _side, _number), do: false
end
