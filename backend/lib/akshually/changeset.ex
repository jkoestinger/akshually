defmodule Akshually.Changeset do
  @moduledoc """
  The Changeset of a repository's local work: what the Review shows.

  It is this branch against its merge-base with the default branch, plus uncommitted
  changes (staged or not) and untracked, non-ignored files. It is computed by shelling out
  to git each time it is asked for and never stored (see `CODING_STANDARDS.md`).
  """

  alias Akshually.Git

  defmodule FileDiff do
    @moduledoc "One file of a Changeset, with its diff as lines."

    @type line :: %{
            kind: :hunk | :context | :added | :removed | :note,
            text: String.t(),
            old: pos_integer() | nil,
            new: pos_integer() | nil
          }

    @type t :: %__MODULE__{
            path: String.t(),
            status: :added | :deleted | :modified,
            binary?: boolean(),
            lines: [line()]
          }

    defstruct path: nil, status: :modified, binary?: false, lines: []
  end

  @type t :: %__MODULE__{files: [FileDiff.t()]}
  defstruct files: []

  @doc """
  The Changeset of the work in `repo`, which must be the root of a working tree.

  Blocks on `git`, so call it from a task, not from a process that must stay responsive.
  """
  @spec local(Path.t()) :: {:ok, t()} | {:error, String.t()}
  def local(repo) do
    with {:ok, base} <- base(repo),
         {:ok, tree} <- Git.working_tree(repo),
         {:ok, diff} <-
           Git.run(repo, ["diff", "--no-color", "--no-ext-diff", "--no-renames", base, tree]) do
      {:ok, parse(diff)}
    end
  end

  # With no default branch to fork from, the work is whatever differs from HEAD.
  @doc "The commit the Changeset is against: the merge-base with the default branch, else HEAD."
  @spec base(Path.t()) :: {:ok, String.t()} | {:error, String.t()}
  def base(repo) do
    case Git.default_branch(repo) do
      nil -> Git.head(repo)
      default -> Git.merge_base(repo, default)
    end
  end

  @doc "Parses the output of `git diff --no-renames` into a Changeset."
  @spec parse(String.t()) :: t()
  def parse(diff) do
    files =
      diff
      |> String.split(~r/^diff --git /m, trim: true)
      |> Enum.map(&parse_file(String.split(&1, "\n")))

    %__MODULE__{files: files}
  end

  defp parse_file(["a/" <> rest | lines]) do
    # There are no renames, so both sides name the same path: the header is
    # `a/<path> b/<path>`, and the path is half of what is left less the ` b/`.
    path = binary_part(rest, 0, div(byte_size(rest) - 3, 2))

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

  defp hunk_line("@@ " <> _ = header, _position), do: {[line(:hunk, header)], hunk_start(header)}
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

  # `@@ -3,4 +5,6 @@ context` starts the old side at 3 and the new side at 5.
  defp hunk_start(header) do
    [_, old, new] = Regex.run(~r/^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@/, header)
    {String.to_integer(old), String.to_integer(new)}
  end
end
