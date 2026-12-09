defmodule Akshually.Reviewing.Anchor do
  @moduledoc """
  Where a Thread is attached: a line range on the old or new side of a file, a whole file,
  or the Review as a whole.

  An Anchor is a map: `%{kind: :lines, path: "lib.rs", side: :new, start: 2, end: 3}`,
  `%{kind: :file, path: "lib.rs"}` or `%{kind: :review}`. Lines are 1-based and inclusive.
  """

  alias Akshually.Changeset
  alias Akshually.Git

  @type t ::
          %{
            kind: :lines,
            path: String.t(),
            side: :old | :new,
            start: pos_integer(),
            end: pos_integer()
          }
          | %{kind: :file, path: String.t()}
          | %{kind: :review}

  @doc """
  The anchored code in the Changeset of the work in `repo`: for a line range, the lines read
  from the whole file on that side (the Changeset's base for the old side, its tree for the
  new one, as the diff was made from them), line endings kept; for the other Anchors, an empty string. An error says why
  the Anchor doesn't fit the Changeset.

  Blocks on `git`.
  """
  @spec excerpt(Path.t(), map()) :: {:ok, String.t()} | {:error, String.t()}
  def excerpt(_repo, %{kind: :review}), do: {:ok, ""}

  def excerpt(repo, anchor) do
    with {:ok, changeset} <- Changeset.local(repo), do: excerpt_in(changeset, anchor)
  end

  @doc "Like `excerpt/2`, in `changeset`, for a Session whose Changeset is not the default one."
  @spec excerpt_in(Changeset.t(), map()) :: {:ok, String.t()} | {:error, String.t()}
  def excerpt_in(_changeset, %{kind: :review}), do: {:ok, ""}

  def excerpt_in(changeset, %{kind: :file, path: path}) when is_binary(path) do
    with {:ok, _file} <- changed_file(changeset, path), do: {:ok, ""}
  end

  def excerpt_in(changeset, %{kind: :lines, path: path, side: side, start: first, end: last})
      when is_binary(path) and side in [:old, :new] and is_integer(first) and is_integer(last) do
    with {:ok, file} <- changed_file(changeset, path),
         {:ok, text} <- side_text(changeset, file, side) do
      lines = String.split(text, ~r/(?<=\n)/, trim: true)

      cond do
        first < 1 or first > last or last > length(lines) ->
          {:error, "#{path} has no #{side} lines #{first}-#{last}"}

        not takes_comment_at?(changeset, file, side, first, last) ->
          {:error,
           "#{path}: #{side} lines #{first}-#{last} aren't within one hunk of the Pull Request's " <>
             "diff, the only place the Forge takes line comments; comment on the whole file instead"}

        true ->
          {:ok, lines |> Enum.slice(first - 1, last - first + 1) |> Enum.join()}
      end
    end
  end

  def excerpt_in(_changeset, anchor), do: {:error, "can't read the Anchor #{inspect(anchor)}"}

  # A Forge takes line comments only within a hunk of its diff (GitHub refuses the rest). Local
  # work has no such limit, nor has a file whose diff came without hunks.
  defp takes_comment_at?(%{read: read}, file, side, first, last) when is_function(read, 2) do
    case for(%{kind: :hunk, text: header} <- file.lines, do: hunk_span(header, side)) do
      [] ->
        true

      spans ->
        Enum.any?(spans, fn {from, count} ->
          count > 0 and from <= first and last < from + count
        end)
    end
  end

  defp takes_comment_at?(_changeset, _file, _side, _first, _last), do: true

  # `@@ -3,4 +5,6 @@` holds old lines 3-6 and new lines 5-10; a missing count is 1.
  defp hunk_span(header, side) do
    # An unmatched group at the end is left out of the match, so a missing count is "".
    [_, old, old_count, new | rest] =
      Regex.run(~r/^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@/, header)

    {from, count} = if side == :old, do: {old, old_count}, else: {new, List.first(rest, "")}
    {String.to_integer(from), if(count == "", do: 1, else: String.to_integer(count))}
  end

  defp changed_file(changeset, path) do
    case Enum.find(changeset.files, &(&1.path == path)) do
      nil -> {:error, "#{path} isn't changed"}
      file -> {:ok, file}
    end
  end

  @doc """
  The whole text of one side of `file` in `changeset`: the Changeset's base for the old
  side, its tree for the new one. An error when the file has no such side.
  """
  @spec side_text(Changeset.t(), Changeset.FileDiff.t(), :old | :new) ::
          {:ok, String.t()} | {:error, String.t()}
  def side_text(_changeset, %{status: :added, path: path}, :old),
    do: {:error, "#{path} has no old side"}

  def side_text(_changeset, %{status: :deleted, path: path}, :new),
    do: {:error, "#{path} has no new side"}

  # A Forge's Changeset is not in a repository: it reads the text itself.
  def side_text(%{read: read}, %{path: path}, side) when is_function(read, 2) do
    case read.(side, path) do
      {:error, message} -> {:error, message}
      text -> {:ok, text}
    end
  end

  def side_text(changeset, %{path: path}, side) do
    rev = if side == :old, do: changeset.base, else: changeset.tree
    Git.run(changeset.repo, ["show", "#{rev}:#{path}"])
  end
end
