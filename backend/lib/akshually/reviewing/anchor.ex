defmodule Akshually.Reviewing.Anchor do
  @moduledoc """
  Where a Thread is attached and how it follows changing code: a line range on the old or
  new side of a file, a whole file, or the Review as a whole.

  An Anchor is a map: `%{kind: :lines, path: "lib.rs", side: :new, start: 2, end: 3}`,
  `%{kind: :file, path: "lib.rs"}` or `%{kind: :review}`. Lines are 1-based and inclusive.

  When a new Changeset arrives, a Thread follows its excerpt on the Anchor's side of the
  Anchor's file — as it is first, then with small edits (more than half of its meaningful
  lines unchanged, ignoring indentation), nearest the Thread's last place winning — or
  becomes Outdated when that code is gone (the Rust core's `reanchor.rs` rules).
  """

  alias Akshually.Changeset
  alias Akshually.Reviewing.Thread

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
          | %{kind: :walkthrough, walkthrough: String.t()}
          | %{kind: :step, walkthrough: String.t(), step: String.t()}
          | %{
              required(:kind) => :step_lines,
              required(:walkthrough) => String.t(),
              required(:step) => String.t(),
              required(:path) => String.t(),
              required(:start) => pos_integer(),
              required(:end) => pos_integer(),
              optional(:side) => :old | :new
            }

  @doc "The Anchor of `thread`, as a map."
  @spec of(Thread.t()) :: t()
  def of(%Thread{kind: :lines} = thread) do
    %{
      kind: :lines,
      path: thread.path,
      side: thread.side,
      start: thread.start_line,
      end: thread.end_line
    }
  end

  def of(%Thread{kind: :file, path: path}), do: %{kind: :file, path: path}
  def of(%Thread{kind: :review}), do: %{kind: :review}

  def of(%Thread{kind: :walkthrough, walkthrough_number: number}),
    do: %{kind: :walkthrough, walkthrough: "W#{number}"}

  def of(%Thread{kind: :step, walkthrough_number: number, step_id: step_id}),
    do: %{kind: :step, walkthrough: "W#{number}", step: step_id}

  def of(%Thread{kind: :step_lines} = thread) do
    base = %{
      kind: :step_lines,
      walkthrough: "W#{thread.walkthrough_number}",
      step: thread.step_id,
      path: thread.path,
      start: thread.start_line,
      end: thread.end_line
    }

    if thread.side == :old, do: Map.put(base, :side, :old), else: base
  end

  @doc """
  The anchored code in `changeset`: for a line range, the lines read from the whole file on
  that side, line endings kept; for the other Anchors, an empty string. An error says why
  the Anchor doesn't fit `changeset`.

  Pass `comments_outside_hunks?: true` when the Forge (such as GitLab) accepts line comments
  on unchanged lines outside the diff's hunks.

  Blocks on `git` or on the Forge.
  """
  @spec excerpt_in(Changeset.t(), map(), keyword()) :: {:ok, String.t()} | {:error, String.t()}
  def excerpt_in(changeset, anchor, opts \\ [])

  def excerpt_in(_changeset, %{kind: :review}, _opts), do: {:ok, ""}

  def excerpt_in(changeset, %{kind: :file, path: path}, _opts) when is_binary(path) do
    with {:ok, _file} <- changed_file(changeset, path), do: {:ok, ""}
  end

  def excerpt_in(
        changeset,
        %{kind: :lines, path: path, side: side, start: first, end: last},
        opts
      )
      when is_binary(path) and side in [:old, :new] and is_integer(first) and is_integer(last) do
    with {:ok, file} <- changed_file(changeset, path),
         {:ok, text} <- Changeset.side_text(changeset, file, side) do
      lines = String.split(text, ~r/(?<=\n)/, trim: true)

      cond do
        first < 1 or first > last or last > length(lines) ->
          {:error, "#{path} has no #{side} lines #{first}-#{last}"}

        not takes_comment_at?(changeset, file, side, first, last, opts) ->
          {:error,
           "#{path}: #{side} lines #{first}-#{last} aren't within one hunk of the Pull Request's " <>
             "diff, the only place the Forge takes line comments; comment on the whole file instead"}

        true ->
          {:ok, lines |> Enum.slice(first - 1, last - first + 1) |> Enum.join()}
      end
    else
      {:error, {:no_side, message}} -> {:error, message}
      {:error, message} -> {:error, message}
    end
  end

  def excerpt_in(_changeset, anchor, _opts),
    do: {:error, "can't read the Anchor #{inspect(anchor)}"}

  @doc """
  Moves each Thread in `threads` to where its code now is in `changeset`, or marks it
  Outdated when that code is gone (and places it again if it comes back). Forge Threads are
  left alone. Returns `{:error, message}` without changing any Thread when the Forge cannot
  serve a file's text.
  """
  @spec reanchor([Thread.t()], Changeset.t()) :: :ok | {:error, String.t()}
  def reanchor(threads, %Changeset{} = changeset) do
    with {:ok, moves} <- locate_all(threads, changeset) do
      Enum.each(moves, &move/1)
      :ok
    end
  end

  # A Forge takes line comments only within a hunk of its diff unless it supports comments
  # outside hunks (GitLab does; GitHub refuses them). Local work has no such limit, nor has
  # a file whose diff came without hunks.
  defp takes_comment_at?(changeset, file, side, first, last, opts) do
    cond do
      Keyword.get(opts, :comments_outside_hunks?, false) -> true
      Changeset.forge?(changeset) -> in_any_hunk?(file.lines, side, first, last)
      true -> true
    end
  end

  defp in_any_hunk?(lines, side, first, last) do
    hunk_lines = Enum.filter(lines, &(&1.kind == :hunk))

    hunk_lines == [] or
      Enum.any?(hunk_lines, fn %{text: header} ->
        case Changeset.hunk_header(header) do
          {:ok, hunk} ->
            {from, count} = hunk_span(hunk, side)
            count > 0 and from <= first and last < from + count

          :error ->
            false
        end
      end)
  end

  defp hunk_span(hunk, :old), do: {hunk.old_start, hunk.old_count}
  defp hunk_span(hunk, :new), do: {hunk.new_start, hunk.new_count}

  defp changed_file(changeset, path) do
    case Enum.find(changeset.files, &(&1.path == path)) do
      nil -> {:error, "#{path} isn't changed"}
      file -> {:ok, file}
    end
  end

  # Where each Thread goes. A file the Forge can't give is no reason to Outdate anything: the
  # Threads stay as they were, and the error says why.
  defp locate_all(threads, changeset) do
    Enum.reduce_while(threads, {:ok, []}, fn thread, {:ok, moves} ->
      case follow(thread, changeset) do
        {:error, message} -> {:halt, {:error, message}}
        nil -> {:cont, {:ok, moves}}
        move -> {:cont, {:ok, [move | moves]}}
      end
    end)
  end

  # The replies in a Thread of the Forge go where the Forge's Thread is, which is not ours to move.
  defp follow(%Thread{forge_id: id}, _changeset) when is_binary(id), do: nil

  defp follow(thread, changeset) do
    with {:ok, place} <- locate(thread, changeset) do
      {start, last, outdated} =
        case place do
          {start, last} -> {start, last, false}
          :kept -> {thread.start_line, thread.end_line, false}
          :gone -> {thread.start_line, thread.end_line, true}
        end

      if {start, last, outdated} != {thread.start_line, thread.end_line, thread.outdated},
        do: {thread, %{start_line: start, end_line: last, outdated: outdated}}
    end
  end

  defp move({thread, attrs}),
    do: thread |> Ash.Changeset.for_update(:reanchor, attrs) |> Ash.update!()

  # A File Thread goes Outdated only when its file leaves the Changeset, a General Thread never.
  # Walkthrough Threads follow Step revisions, not Changesets.
  defp locate(%Thread{kind: kind}, _changeset)
       when kind in [:review, :walkthrough, :step, :step_lines],
       do: {:ok, :kept}

  defp locate(%Thread{kind: :file, path: path}, changeset),
    do: {:ok, if(Enum.any?(changeset.files, &(&1.path == path)), do: :kept, else: :gone)}

  defp locate(%Thread{kind: :lines} = thread, changeset) do
    case Enum.find(changeset.files, &(&1.path == thread.path)) do
      nil -> {:ok, :gone}
      file -> locate_lines(thread, changeset, file)
    end
  end

  defp locate_lines(thread, changeset, file) do
    case Changeset.side_text(changeset, file, thread.side) do
      {:ok, text} ->
        {:ok, locate_excerpt(thread.excerpt, text, thread.start_line) || :gone}

      {:error, {:no_side, _message}} ->
        {:ok, :gone}

      {:error, message} ->
        {:error, message}
    end
  end

  defp locate_excerpt(excerpt, text, near) do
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
