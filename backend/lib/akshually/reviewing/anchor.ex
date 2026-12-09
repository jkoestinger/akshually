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

  def excerpt(repo, %{kind: :file, path: path}) when is_binary(path) do
    with {:ok, _file, _changeset} <- changed_file(repo, path), do: {:ok, ""}
  end

  def excerpt(repo, %{kind: :lines, path: path, side: side, start: first, end: last})
      when is_binary(path) and side in [:old, :new] and is_integer(first) and is_integer(last) do
    with {:ok, file, changeset} <- changed_file(repo, path),
         {:ok, text} <- side_text(changeset, file, side) do
      lines = String.split(text, ~r/(?<=\n)/, trim: true)

      if first < 1 or first > last or last > length(lines),
        do: {:error, "#{path} has no #{side} lines #{first}-#{last}"},
        else: {:ok, lines |> Enum.slice(first - 1, last - first + 1) |> Enum.join()}
    end
  end

  def excerpt(_repo, anchor), do: {:error, "can't read the Anchor #{inspect(anchor)}"}

  defp changed_file(repo, path) do
    with {:ok, changeset} <- Changeset.local(repo) do
      case Enum.find(changeset.files, &(&1.path == path)) do
        nil -> {:error, "#{path} isn't changed"}
        file -> {:ok, file, changeset}
      end
    end
  end

  defp side_text(_changeset, %{status: :added, path: path}, :old),
    do: {:error, "#{path} has no old side"}

  defp side_text(_changeset, %{status: :deleted, path: path}, :new),
    do: {:error, "#{path} has no new side"}

  defp side_text(changeset, %{path: path}, side) do
    rev = if side == :old, do: changeset.base, else: changeset.tree
    Git.run(changeset.repo, ["show", "#{rev}:#{path}"])
  end
end
