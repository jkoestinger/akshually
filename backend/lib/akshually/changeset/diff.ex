defmodule Akshually.Changeset.Diff do
  @moduledoc """
  Pure unified diff parsing and side-by-side layout for `Akshually.Changeset`.
  """

  alias Akshually.Changeset.FileDiff

  @typedoc "A row of the side-by-side layout: a line across both sides, or the old line and the new."
  @type row :: {:full, FileDiff.line()} | {FileDiff.line() | nil, FileDiff.line() | nil}

  @typedoc "Start lines and line counts of one unified diff hunk header."
  @type hunk_header :: %{
          old_start: non_neg_integer(),
          old_count: non_neg_integer(),
          new_start: non_neg_integer(),
          new_count: non_neg_integer()
        }

  @hunk_regex ~r/^@@ -(?<old_start>\d+)(?:,(?<old_count>\d+))? \+(?<new_start>\d+)(?:,(?<new_count>\d+))? @@/

  @doc """
  The lines of a file as rows of the side-by-side layout. A context line is on both sides; a run
  of removed lines sits across from the run of added lines that follows it, in order, and the
  shorter run leaves its side empty. Hunk headers and notes span both sides.
  """
  @spec side_by_side([FileDiff.line()]) :: [row()]
  def side_by_side(lines), do: rows(lines, [], [], [])

  # `removed` and `added` are the runs seen so far, newest first; `acc` is the rows, newest first.
  defp rows([], removed, added, acc), do: Enum.reverse(flush(removed, added, acc))

  defp rows([%{kind: :removed} = line | rest], removed, [], acc),
    do: rows(rest, [line | removed], [], acc)

  defp rows([%{kind: :removed} = line | rest], removed, added, acc),
    do: rows(rest, [line], [], flush(removed, added, acc))

  defp rows([%{kind: :added} = line | rest], removed, added, acc),
    do: rows(rest, removed, [line | added], acc)

  defp rows([%{kind: :context} = line | rest], removed, added, acc),
    do: rows(rest, [], [], [{line, line} | flush(removed, added, acc)])

  defp rows([line | rest], removed, added, acc),
    do: rows(rest, [], [], [{:full, line} | flush(removed, added, acc)])

  # A removed line after an added one starts a new run.
  defp flush(removed, added, acc) do
    removed = Enum.reverse(removed)
    added = Enum.reverse(added)
    pairs = zip_pad(removed, added)
    Enum.reverse(pairs, acc)
  end

  defp zip_pad([], []), do: []
  defp zip_pad([left | lefts], []), do: [{left, nil} | zip_pad(lefts, [])]
  defp zip_pad([], [right | rights]), do: [{nil, right} | zip_pad([], rights)]
  defp zip_pad([left | lefts], [right | rights]), do: [{left, right} | zip_pad(lefts, rights)]

  @doc "Parses the output of `git diff --no-renames` into a list of `FileDiff` structs."
  @spec parse_files(String.t()) :: [FileDiff.t()]
  def parse_files(diff) do
    diff
    |> String.split(~r/^diff --git /m)
    # What comes before the first file is not one: a warning git printed, or nothing.
    |> tl()
    |> Enum.map(&parse_file(String.split(&1, "\n")))
  end

  @doc """
  The lines of a unified diff of one file that has no header, as a Forge gives it: hunks
  from their `@@` lines on.
  """
  @spec parse_patch(String.t()) :: [FileDiff.line()]
  def parse_patch(patch), do: patch |> String.split("\n") |> hunks()

  @doc """
  Parses a unified diff hunk header (`@@ -old,count +new,count @@`), returning its old and new
  start lines and counts. Omitted counts default to `1`; explicit `0` counts are preserved.
  """
  @spec hunk_header(String.t()) :: {:ok, hunk_header()} | :error
  def hunk_header(header) when is_binary(header) do
    case Regex.named_captures(@hunk_regex, header) do
      %{
        "old_start" => old_start,
        "old_count" => old_count,
        "new_start" => new_start,
        "new_count" => new_count
      } ->
        {:ok,
         %{
           old_start: String.to_integer(old_start),
           old_count: parse_count(old_count),
           new_start: String.to_integer(new_start),
           new_count: parse_count(new_count)
         }}

      nil ->
        :error
    end
  end

  defp parse_count(""), do: 1
  defp parse_count(count), do: String.to_integer(count)

  # There are no renames, so both sides name the same path: the header is `a/<path> b/<path>`,
  # and the path is half of what is left less the ` b/`.
  defp header_path("a/" <> rest), do: binary_part(rest, 0, div(byte_size(rest) - 3, 2))

  # Git quotes a name that holds a quote, a tab, a newline or a backslash, C style:
  # `"a/<path>" "b/<path>"`.
  defp header_path("\"a/" <> rest) do
    [quoted | _second_name] = :binary.split(rest, "\" \"b/")
    unquote_c(quoted, <<>>)
  end

  defp unquote_c(<<"\\", digits::binary-size(3), rest::binary>>, acc)
       when digits >= "000" and digits <= "377",
       do: unquote_c(rest, acc <> <<String.to_integer(digits, 8)>>)

  defp unquote_c(<<"\\", escaped, rest::binary>>, acc),
    do: unquote_c(rest, acc <> <<escape_char(escaped)>>)

  defp unquote_c(<<char, rest::binary>>, acc), do: unquote_c(rest, acc <> <<char>>)
  defp unquote_c(<<>>, acc), do: acc

  defp escape_char(?t), do: ?\t
  defp escape_char(?n), do: ?\n
  defp escape_char(?r), do: ?\r
  defp escape_char(?a), do: 7
  defp escape_char(?b), do: 8
  defp escape_char(?f), do: 12
  defp escape_char(?v), do: 11
  defp escape_char(other), do: other

  defp parse_file([header_line | lines]) do
    path = header_path(header_line)

    {header, body} =
      Enum.split_while(lines, &(not String.starts_with?(&1, ["@@", "Binary files"])))

    status =
      cond do
        Enum.any?(header, &String.starts_with?(&1, "new file mode")) -> :added
        Enum.any?(header, &String.starts_with?(&1, "deleted file mode")) -> :deleted
        true -> :modified
      end

    binary? = match?(["Binary files" <> _ | _], body)

    %FileDiff{
      path: path,
      status: status,
      binary?: binary?,
      lines: if(binary?, do: [], else: hunks(body))
    }
  end

  defp hunks(lines) do
    {parsed, _position} = Enum.flat_map_reduce(lines, {nil, nil}, &hunk_line/2)
    parsed
  end

  defp hunk_line("@@ " <> _ = header, _position) do
    case hunk_header(header) do
      {:ok, %{old_start: old, new_start: new}} -> {[line(:hunk, header)], {old, new}}
      :error -> {[], {nil, nil}}
    end
  end

  defp hunk_line("\\" <> _ = note, position), do: {[line(:note, note)], position}

  defp hunk_line("+" <> text, {old, new}) when is_integer(new),
    do: {[line(:added, text, nil, new)], {old, new + 1}}

  defp hunk_line("-" <> text, {old, new}) when is_integer(old),
    do: {[line(:removed, text, old, nil)], {old + 1, new}}

  defp hunk_line(" " <> text, {old, new}) when is_integer(old),
    do: {[line(:context, text, old, new)], {old + 1, new + 1}}

  # The empty string after the diff's last newline.
  defp hunk_line(_other, position), do: {[], position}

  defp line(kind, text, old \\ nil, new \\ nil), do: %{kind: kind, text: text, old: old, new: new}
end
