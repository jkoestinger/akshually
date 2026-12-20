defmodule Akshually.Reviewing.WalkthroughPointers do
  @moduledoc """
  Excerpt capture and live code pointer resolution for Walkthrough Steps across local
  repositories, Changesets (`diff` pointers), and Pull Request Forges (`file` pointers at
  pinned `head_sha`).
  """

  alias Akshually.Changeset
  alias Akshually.Forge
  alias Akshually.Highlight
  alias Akshually.Reviewing
  alias Akshually.Reviewing.PullRequests
  alias Akshually.Reviewing.Session

  # Lines of surrounding context shown above and below a pointer's target range by default.
  @default_context 5

  @doc """
  Captures the plain-text excerpt for `pointer` from `source` at creation or update time,
  storing it under `"excerpt"` so stale pointers can still show what the Step originally
  referenced.
  """
  @spec capture_excerpt(map(), Session.t(), Changeset.t() | nil) :: map()
  def capture_excerpt(%{"kind" => "diff"} = pointer, _session, %Changeset{} = changeset) do
    side = side_atom(pointer["side"])

    excerpt =
      with %Changeset.FileDiff{} = file <-
             Enum.find(changeset.files, &(&1.path == pointer["path"])),
           diff_lines = hunk_lines(file.lines),
           {first_idx, last_idx} <-
             find_diff_range(diff_lines, side, pointer["start_line"], pointer["end_line"]) do
        diff_excerpt(diff_lines, first_idx, last_idx, side)
      else
        _missing -> ""
      end

    Map.put(pointer, "excerpt", excerpt)
  end

  def capture_excerpt(%{"kind" => "diff"} = pointer, _session, _no_changeset) do
    Map.put(pointer, "excerpt", "")
  end

  def capture_excerpt(pointer, %Session{} = session, _changeset) do
    excerpt =
      case read_file(session, pointer["path"]) do
        {:ok, content} ->
          slice_plain_lines(content, pointer["start_line"], pointer["end_line"]) || ""

        :error ->
          ""
      end

    Map.put(pointer, "excerpt", excerpt)
  end

  @doc """
  Resolves a Step's code `pointer` against `session` (and `opts[:changeset]` when already
  loaded), returning syntax-highlighted lines covering the target range plus surrounding
  context (`:context_above`, `:context_below`).

  Falls back to `outdated?: true` with the captured excerpt when the file, diff hunk, or
  pointed lines are missing or no longer match what was captured.
  """
  @spec resolve_pointer(Session.t(), map(), keyword()) :: map()
  def resolve_pointer(session, pointer, opts \\ [])

  def resolve_pointer(%Session{} = session, %{"kind" => "diff"} = pointer, opts) do
    above = Keyword.get(opts, :context_above, @default_context)
    below = Keyword.get(opts, :context_below, @default_context)

    with {:ok, changeset} <- resolve_changeset(session, opts),
         %Changeset.FileDiff{} = file <-
           Enum.find(changeset.files, &(&1.path == pointer["path"])),
         {:ok, coloured_file} <- Changeset.colour(changeset, file.path) do
      slice_diff_pointer(pointer, changeset, coloured_file, above, below)
    else
      _missing -> outdated_pointer(pointer)
    end
  end

  def resolve_pointer(%Session{} = session, pointer, opts) do
    path = pointer["path"]
    above = Keyword.get(opts, :context_above, @default_context)
    below = Keyword.get(opts, :context_below, @default_context)

    case read_file(session, path) do
      {:ok, content} -> slice_file_pointer(pointer, content, above, below)
      :error -> outdated_pointer(pointer)
    end
  end

  @doc """
  Reads 1-based inclusive lines `first..last` from `path` in `session`'s repository (or pinned
  Pull Request head) to capture an excerpt for a `:step_lines` Anchor.
  """
  @spec read_line_slice(Session.t(), String.t(), pos_integer(), pos_integer()) ::
          {:ok, String.t()} | {:error, String.t()}
  def read_line_slice(%Session{} = session, path, first, last)
      when is_binary(path) and is_integer(first) and is_integer(last) do
    with {:ok, content} <- read_file_or_changeset(session, path),
         lines = String.split(content, ~r/(?<=\n)/, trim: true),
         true <- last <= length(lines) do
      {:ok, lines |> Enum.slice(first - 1, last - first + 1) |> Enum.join()}
    else
      :error -> {:error, "can't read #{path}"}
      false -> {:error, "#{path} has no lines #{first}-#{last}"}
    end
  end

  defp read_file_or_changeset(session, path) do
    case read_file(session, path) do
      {:ok, content} ->
        {:ok, content}

      :error ->
        with {:ok, changeset} <- Reviewing.changeset(session),
             %Changeset.FileDiff{} = file <- Enum.find(changeset.files, &(&1.path == path)),
             {:ok, text} <- read_diff_side_text(changeset, file) do
          {:ok, String.replace(text, "\r\n", "\n")}
        else
          _ -> :error
        end
    end
  end

  defp read_diff_side_text(changeset, file) do
    case Changeset.side_text(changeset, file, :new) do
      {:ok, text} when is_binary(text) -> {:ok, text}
      _ -> Changeset.side_text(changeset, file, :old)
    end
  end

  defp resolve_changeset(session, opts) do
    case Keyword.get(opts, :changeset) do
      %Changeset{} = changeset -> {:ok, changeset}
      _ -> Reviewing.changeset(session)
    end
  end

  defp slice_file_pointer(pointer, content, above, below) do
    start_line = pointer["start_line"]
    end_line = pointer["end_line"]
    plain_excerpt = slice_plain_lines(content, start_line, end_line)
    coloured = Highlight.lines(pointer["path"], content)
    total = length(coloured)

    if plain_excerpt != nil and excerpt_matches?(pointer["excerpt"], plain_excerpt) and
         start_line >= 1 and end_line <= total do
      from_line = max(1, start_line - above)
      to_line = min(total, end_line + below)

      lines =
        coloured
        |> Enum.slice((from_line - 1)..(to_line - 1))
        |> Enum.with_index(from_line)
        |> Enum.map(fn {html, number} ->
          %{
            number: number,
            kind: :context,
            old: nil,
            new: number,
            html: html,
            target?: number >= start_line and number <= end_line
          }
        end)

      %{
        pointer: pointer,
        outdated?: false,
        lines: lines,
        from_line: from_line,
        to_line: to_line,
        total_lines: total,
        can_expand_above?: from_line > 1,
        can_expand_below?: to_line < total
      }
    else
      outdated_pointer(pointer)
    end
  end

  defp slice_diff_pointer(pointer, changeset, coloured_file, above, below) do
    side = side_atom(pointer["side"])
    start_line = pointer["start_line"]
    end_line = pointer["end_line"]
    diff_lines = hunk_lines(coloured_file.lines)

    with {first_idx, last_idx} <- find_diff_range(diff_lines, side, start_line, end_line),
         live_excerpt = diff_excerpt(diff_lines, first_idx, last_idx, side),
         true <- excerpt_matches?(pointer["excerpt"], live_excerpt) do
      build_diff_slice(%{
        pointer: pointer,
        changeset: changeset,
        file: coloured_file,
        diff_lines: diff_lines,
        side: side,
        first_idx: first_idx,
        last_idx: last_idx,
        above: above,
        below: below
      })
    else
      _stale -> outdated_pointer(pointer)
    end
  end

  defp build_diff_slice(ctx) do
    total_diff = length(ctx.diff_lines)
    from_idx = max(0, ctx.first_idx - ctx.above)
    to_idx = min(total_diff - 1, ctx.last_idx + ctx.below)

    hunk_slice =
      ctx.diff_lines
      |> Enum.with_index()
      |> Enum.slice(from_idx..to_idx)
      |> Enum.map(fn {line, idx} ->
        %{
          number: Map.get(line, ctx.side) || line.new || line.old,
          old: line.old,
          new: line.new,
          kind: line.kind,
          html: line.html,
          target?: idx >= ctx.first_idx and idx <= ctx.last_idx and Map.get(line, ctx.side) != nil
        }
      end)

    bounds = %{
      from_idx: from_idx,
      to_idx: to_idx,
      total_diff: total_diff,
      extra_above: max(0, ctx.above - ctx.first_idx),
      extra_below: max(0, ctx.last_idx + ctx.below - (total_diff - 1))
    }

    {prefix, suffix, can_above, can_below, total_side} =
      expand_side_context(ctx, hunk_slice, bounds)

    lines = prefix ++ hunk_slice ++ suffix
    first_num = lines |> List.first() |> then(&(&1 && &1.number)) || ctx.pointer["start_line"]
    last_num = lines |> List.last() |> then(&(&1 && &1.number)) || ctx.pointer["end_line"]

    %{
      pointer: ctx.pointer,
      outdated?: false,
      lines: lines,
      from_line: first_num,
      to_line: last_num,
      total_lines: total_side,
      can_expand_above?: can_above,
      can_expand_below?: can_below
    }
  end

  defp expand_side_context(ctx, hunk_slice, bounds) do
    case Changeset.side_text(ctx.changeset, ctx.file, ctx.side) do
      {:ok, text} ->
        side_coloured = Highlight.lines(ctx.file.path, String.replace(text, "\r\n", "\n"))
        total_side = length(side_coloured)
        prefix = prefix_context(side_coloured, hunk_slice, ctx.side, bounds.extra_above)

        suffix =
          suffix_context(side_coloured, hunk_slice, ctx.side, bounds.extra_below, total_side)

        top_shown = first_side_number(prefix ++ hunk_slice, ctx.side)
        bottom_shown = last_side_number(hunk_slice ++ suffix, ctx.side)
        can_above = bounds.from_idx > 0 or (is_integer(top_shown) and top_shown > 1)

        can_below =
          bounds.to_idx < bounds.total_diff - 1 or
            (is_integer(bottom_shown) and bottom_shown < total_side)

        {prefix, suffix, can_above, can_below, total_side}

      {:error, _} ->
        {[], [], bounds.from_idx > 0, bounds.to_idx < bounds.total_diff - 1, bounds.total_diff}
    end
  end

  defp prefix_context(side_coloured, hunk_slice, side, extra_above) when extra_above > 0 do
    case first_side_number(hunk_slice, side) do
      top when is_integer(top) and top > 1 ->
        context_slice(side_coloured, max(1, top - extra_above), top - 1, side)

      _ ->
        []
    end
  end

  defp prefix_context(_side_coloured, _hunk_slice, _side, _extra_above), do: []

  defp suffix_context(side_coloured, hunk_slice, side, extra_below, total_side)
       when extra_below > 0 do
    case last_side_number(hunk_slice, side) do
      bottom when is_integer(bottom) and bottom < total_side ->
        context_slice(side_coloured, bottom + 1, min(total_side, bottom + extra_below), side)

      _ ->
        []
    end
  end

  defp suffix_context(_side_coloured, _hunk_slice, _side, _extra_below, _total_side), do: []

  defp context_slice(coloured, from_line, to_line, side) when from_line <= to_line do
    coloured
    |> Enum.slice((from_line - 1)..(to_line - 1))
    |> Enum.with_index(from_line)
    |> Enum.map(fn {html, number} ->
      %{
        number: number,
        old: if(side == :old, do: number),
        new: if(side == :new, do: number),
        kind: :context,
        html: html,
        target?: false
      }
    end)
  end

  defp context_slice(_coloured, _from_line, _to_line, _side), do: []

  defp first_side_number(lines, side) do
    Enum.find_value(lines, &Map.get(&1, side))
  end

  defp last_side_number(lines, side) do
    lines |> Enum.reverse() |> Enum.find_value(&Map.get(&1, side))
  end

  defp hunk_lines(lines) do
    Enum.filter(lines, &(&1.kind in [:context, :added, :removed]))
  end

  defp find_diff_range(diff_lines, side, start_line, end_line) do
    first_idx = Enum.find_index(diff_lines, &(Map.get(&1, side) == start_line))
    last_idx = Enum.find_index(diff_lines, &(Map.get(&1, side) == end_line))

    if is_integer(first_idx) and is_integer(last_idx) and first_idx <= last_idx do
      {first_idx, last_idx}
    else
      nil
    end
  end

  defp diff_excerpt(diff_lines, first_idx, last_idx, side) do
    diff_lines
    |> Enum.slice(first_idx..last_idx)
    |> Enum.filter(&(Map.get(&1, side) != nil))
    |> Enum.map_join("\n", & &1.text)
  end

  defp excerpt_matches?(nil, _live), do: true
  defp excerpt_matches?("", _live), do: true
  defp excerpt_matches?(captured, live), do: captured == live

  defp outdated_pointer(pointer) do
    %{
      pointer: pointer,
      outdated?: true,
      excerpt: pointer["excerpt"] || "",
      lines: [],
      from_line: pointer["start_line"],
      to_line: pointer["end_line"],
      total_lines: 0,
      can_expand_above?: false,
      can_expand_below?: false
    }
  end

  defp read_file(%Session{source: :pull_request} = session, path) when is_binary(path) do
    with {:ok, host, pr} <- PullRequests.forge_pull_request(session),
         {:ok, content} <- Forge.file(host, pr, path) do
      {:ok, String.replace(content, "\r\n", "\n")}
    else
      _ -> :error
    end
  end

  defp read_file(%Session{repo: repo}, path) when is_binary(repo) and is_binary(path) do
    full = Path.expand(path, repo)

    if safe_subpath?(repo, full) do
      case File.read(full) do
        {:ok, content} -> {:ok, String.replace(content, "\r\n", "\n")}
        {:error, _} -> :error
      end
    else
      :error
    end
  end

  defp read_file(_session, _path), do: :error

  defp safe_subpath?(repo, full) do
    root = Path.expand(repo)
    full == root or String.starts_with?(full, root <> "/")
  end

  defp slice_plain_lines(content, start_line, end_line) do
    lines = split_lines(content)

    if start_line >= 1 and end_line <= length(lines) do
      lines |> Enum.slice((start_line - 1)..(end_line - 1)) |> Enum.join("\n")
    else
      nil
    end
  end

  defp split_lines(""), do: []

  defp split_lines(text) do
    lines = String.split(text, "\n")
    if List.last(lines) == "", do: Enum.drop(lines, -1), else: lines
  end

  defp side_atom("old"), do: :old
  defp side_atom(_new), do: :new
end
