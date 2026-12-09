defmodule Akshually.Reviewing.Reanchor do
  @moduledoc """
  Re-anchoring: when a new Changeset arrives, a Thread follows its code by content, or
  becomes Outdated when that code is gone. The rules are the Rust core's (`reanchor.rs`).

  The excerpt is looked for on the Anchor's side of the Anchor's file: as it is first, then
  with small edits (more than half of its meaningful lines unchanged, ignoring indentation).
  Among equal matches, the one nearest the Thread's last place wins.
  """

  @doc """
  Where the lines `excerpt` now are in `text`, the whole text of one side of the file, as
  `{first, last}` (1-based, inclusive), or `nil` when they can't be found. `near` is the
  line the Thread was last at.
  """
  @spec locate(String.t(), String.t(), pos_integer()) :: {pos_integer(), pos_integer()} | nil
  def locate(excerpt, text, near) do
    lines = lines(text)
    wanted = lines(excerpt)
    size = length(wanted)

    if size == 0 or size > length(lines) do
      nil
    else
      windows =
        lines
        |> Enum.chunk_every(size, 1, :discard)
        |> Enum.with_index()

      distance = fn at -> abs(at - (near - 1)) end

      exact =
        windows
        |> Enum.filter(fn {window, _at} -> window == wanted end)
        |> Enum.min_by(fn {_window, at} -> distance.(at) end, fn -> nil end)

      case exact || similar(windows, wanted, distance) do
        nil -> nil
        {_window, at} -> {at + 1, at + size}
      end
    end
  end

  # More than half of the meaningful lines the same, the most of them winning; a tie goes to
  # the nearer window, and a still-equal one to the later (as Rust's `max_by_key` does).
  defp similar(windows, wanted, distance) do
    meaningful = Enum.count(wanted, &meaningful?/1)

    windows
    |> Enum.map(fn {window, at} ->
      {similar_lines(window, wanted), -distance.(at), at, window}
    end)
    |> Enum.filter(fn {same, _near, _at, _window} -> same * 2 > meaningful end)
    # Sorted ascending, the last of equal keys is the later window.
    |> Enum.sort_by(fn {same, near, at, _window} -> {same, near, at} end)
    |> List.last()
    |> case do
      nil -> nil
      {_same, _near, at, window} -> {window, at}
    end
  end

  defp similar_lines(window, wanted) do
    window
    |> Enum.zip(wanted)
    |> Enum.count(fn {a, b} -> meaningful?(b) and String.trim(a) == String.trim(b) end)
  end

  # Blank lines and lone brackets match almost anywhere, so they don't count as evidence.
  defp meaningful?(line), do: String.match?(line, ~r/[[:alnum:]]/u)

  # Lines without their terminators, as Rust's `str::lines` has them.
  defp lines(text) do
    text
    |> String.split("\n")
    |> then(fn parts -> if List.last(parts) == "", do: Enum.drop(parts, -1), else: parts end)
    |> Enum.map(&String.trim_trailing(&1, "\r"))
  end
end
