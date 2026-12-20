defmodule Akshually.Reviewing.Walkthroughs do
  @moduledoc """
  Walkthrough lifecycle, Step validation, excerpt capture, and live code pointer resolution.
  `Akshually.Reviewing` delegates here.
  """

  alias Akshually.Git
  alias Akshually.Highlight
  alias Akshually.Reviewing
  alias Akshually.Reviewing.Session
  alias Akshually.Reviewing.Step
  alias Akshually.Reviewing.Walkthrough

  # Lines of surrounding context shown above and below a pointer's target range by default.
  @default_context 5

  @doc """
  Opens a standalone Walkthrough Session in the repository containing `cwd`, validating
  `doc` and capturing live file excerpts for every pointer. Blocks on `git` and disk reads.
  """
  @spec open_walkthrough(Path.t(), map()) ::
          {:ok, {Session.t(), Walkthrough.t()}} | {:error, String.t() | Exception.t()}
  def open_walkthrough(cwd, doc) when is_map(doc) do
    with {:ok, validated} <- validate_document(doc, :standalone),
         {:ok, repo} <- Git.toplevel(cwd),
         {:ok, branch} <- Git.branch(repo),
         {:ok, session} <-
           Reviewing.open_walkthrough_session(%{
             repo: repo,
             branch: branch,
             title: validated.title
           }),
         {:ok, walkthrough} <- create_walkthrough(session, 1, validated, repo) do
      {:ok, {session, walkthrough}}
    end
  end

  def open_walkthrough(_cwd, _doc),
    do: {:error, "Walkthrough document must be a JSON object"}

  @doc "The primary Walkthrough of `session`, with its Steps in order, or `nil` when there is none."
  @spec walkthrough(Session.t()) :: Walkthrough.t() | nil
  def walkthrough(%Session{} = session) do
    session |> walkthroughs() |> List.first()
  end

  @doc "Every Walkthrough of `session`, by number, with its Steps loaded in position order."
  @spec walkthroughs(Session.t()) :: [Walkthrough.t()]
  def walkthroughs(%Session{} = session) do
    session
    |> Ash.load!(walkthroughs: [:steps])
    |> Map.fetch!(:walkthroughs)
  end

  @doc "Marks `step` as visited by the human."
  @spec mark_step_visited(Step.t()) :: {:ok, Step.t()} | {:error, Exception.t()}
  def mark_step_visited(%Step{visited: true} = step), do: {:ok, step}

  def mark_step_visited(%Step{} = step) do
    step |> Ash.Changeset.for_update(:mark_visited) |> Ash.update()
  end

  @doc """
  Resolves a Step's code `pointer` against `session`'s repository, returning syntax-highlighted
  lines covering the target range plus surrounding context (`:context_above`, `:context_below`).

  When the referenced file is missing or shorter than `end_line`, returns `outdated?: true`
  with the captured excerpt from when the Step was written.
  """
  @spec resolve_pointer(Session.t(), map(), keyword()) :: map()
  def resolve_pointer(%Session{repo: repo}, pointer, opts \\ []) do
    path = pointer["path"]
    above = Keyword.get(opts, :context_above, @default_context)
    below = Keyword.get(opts, :context_below, @default_context)

    case read_repo_file(repo, path) do
      {:ok, content} -> slice_pointer(pointer, Highlight.lines(path, content), above, below)
      :error -> outdated_pointer(pointer)
    end
  end

  defp slice_pointer(pointer, coloured, above, below) do
    start_line = pointer["start_line"]
    end_line = pointer["end_line"]
    total = length(coloured)

    if start_line >= 1 and end_line <= total do
      from_line = max(1, start_line - above)
      to_line = min(total, end_line + below)

      lines =
        coloured
        |> Enum.slice((from_line - 1)..(to_line - 1))
        |> Enum.with_index(from_line)
        |> Enum.map(fn {html, number} ->
          %{number: number, html: html, target?: number >= start_line and number <= end_line}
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

  defp create_walkthrough(session, number, validated, repo) do
    with {:ok, walkthrough} <-
           Walkthrough
           |> Ash.Changeset.for_create(:create, %{
             session_id: session.id,
             number: number,
             title: validated.title,
             summary: validated.summary
           })
           |> Ash.create(),
         {:ok, steps} <- create_steps(walkthrough, validated.steps, repo) do
      {:ok, %{walkthrough | steps: steps}}
    end
  end

  defp create_steps(walkthrough, steps, repo) do
    steps
    |> Enum.with_index(1)
    |> Enum.reduce_while({:ok, []}, fn {step, position}, {:ok, acc} ->
      pointers = Enum.map(step.pointers, &capture_excerpt(&1, repo))

      params = %{
        walkthrough_id: walkthrough.id,
        step_id: step.step_id,
        position: position,
        title: step.title,
        body: step.body,
        pointers: pointers,
        visited: false
      }

      case Step |> Ash.Changeset.for_create(:create, params) |> Ash.create() do
        {:ok, created} -> {:cont, {:ok, [created | acc]}}
        {:error, error} -> {:halt, {:error, error}}
      end
    end)
    |> case do
      {:ok, created} -> {:ok, Enum.reverse(created)}
      error -> error
    end
  end

  defp capture_excerpt(pointer, repo) do
    excerpt =
      case read_repo_file(repo, pointer["path"]) do
        {:ok, content} ->
          lines = split_lines(content)
          start_line = pointer["start_line"]
          end_line = pointer["end_line"]

          if start_line >= 1 and end_line <= length(lines) do
            lines |> Enum.slice((start_line - 1)..(end_line - 1)) |> Enum.join("\n")
          else
            ""
          end

        :error ->
          ""
      end

    Map.put(pointer, "excerpt", excerpt)
  end

  defp read_repo_file(repo, path) when is_binary(repo) and is_binary(path) do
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

  defp safe_subpath?(repo, full) do
    root = Path.expand(repo)
    full == root or String.starts_with?(full, root <> "/")
  end

  defp split_lines(""), do: []

  defp split_lines(text) do
    lines = String.split(text, "\n")
    if List.last(lines) == "", do: Enum.drop(lines, -1), else: lines
  end

  # --- Validation ---

  defp validate_document(doc, mode) do
    with {:ok, title} <- require_non_empty_string(doc["title"], "Walkthrough `title`"),
         {:ok, summary} <- optional_string(doc["summary"], "Walkthrough `summary`"),
         {:ok, raw_steps} <- require_non_empty_list(doc["steps"], "Walkthrough `steps`"),
         {:ok, steps} <- validate_steps(raw_steps, mode) do
      {:ok, %{title: title, summary: summary, steps: steps}}
    end
  end

  defp validate_steps(raw_steps, mode) do
    explicit_ids =
      raw_steps
      |> Enum.map(fn
        %{"id" => id} when is_binary(id) -> String.trim(id)
        _ -> nil
      end)
      |> Enum.reject(&is_nil/1)
      |> MapSet.new()

    raw_steps
    |> Enum.with_index(1)
    |> Enum.reduce_while({:ok, [], MapSet.new()}, fn {raw, index}, {:ok, acc, seen} ->
      case validate_step(raw, index, mode, seen, explicit_ids) do
        {:ok, step, seen} -> {:cont, {:ok, [step | acc], seen}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, steps, _seen} -> {:ok, Enum.reverse(steps)}
      error -> error
    end
  end

  defp validate_step(raw, index, mode, seen, explicit_ids) when is_map(raw) do
    with {:ok, step_id} <- resolve_step_id(raw["id"], index, seen, explicit_ids),
         {:ok, title} <- require_non_empty_string(raw["title"], "Step #{index} `title`"),
         {:ok, body} <- optional_string_default(raw["body"], "", "Step #{index} `body`"),
         {:ok, pointers} <- validate_pointers(raw["pointers"] || [], index, mode) do
      {:ok, %{step_id: step_id, title: title, body: body, pointers: pointers},
       MapSet.put(seen, step_id)}
    end
  end

  defp validate_step(_raw, index, _mode, _seen, _explicit_ids),
    do: {:error, "Step #{index} must be a JSON object"}

  defp resolve_step_id(nil, index, seen, explicit_ids) do
    {:ok, next_auto_id(index, MapSet.union(seen, explicit_ids))}
  end

  defp resolve_step_id(id, index, seen, _explicit_ids) when is_binary(id) do
    trimmed = String.trim(id)

    cond do
      trimmed == "" ->
        {:error, "Step #{index} `id` must be a non-empty string"}

      MapSet.member?(seen, trimmed) ->
        {:error, "duplicate Step `id` `#{trimmed}`"}

      true ->
        {:ok, trimmed}
    end
  end

  defp resolve_step_id(_id, index, _seen, _explicit_ids),
    do: {:error, "Step #{index} `id` must be a non-empty string"}

  defp next_auto_id(n, taken) do
    candidate = "step-#{n}"
    if MapSet.member?(taken, candidate), do: next_auto_id(n + 1, taken), else: candidate
  end

  defp validate_pointers(pointers, step_index, mode) when is_list(pointers) do
    pointers
    |> Enum.with_index(1)
    |> Enum.reduce_while({:ok, []}, fn {raw, ptr_index}, {:ok, acc} ->
      case validate_pointer(raw, step_index, ptr_index, mode) do
        {:ok, pointer} -> {:cont, {:ok, [pointer | acc]}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, list} -> {:ok, Enum.reverse(list)}
      error -> error
    end
  end

  defp validate_pointers(_pointers, step_index, _mode),
    do: {:error, "Step #{step_index} `pointers` must be an array"}

  defp validate_pointer(raw, step_index, ptr_index, mode) when is_map(raw) do
    label = "Step #{step_index} pointer #{ptr_index}"

    with {:ok, kind} <- validate_pointer_kind(raw["kind"], label, mode),
         {:ok, path} <- validate_pointer_path(raw["path"], label),
         {:ok, start_line, end_line} <-
           validate_line_range(raw["start_line"], raw["end_line"], label),
         {:ok, side} <- validate_pointer_side(raw["side"], kind, label),
         {:ok, caption} <- optional_string(raw["caption"], "#{label} `caption`") do
      pointer =
        %{
          "kind" => kind,
          "path" => path,
          "start_line" => start_line,
          "end_line" => end_line
        }
        |> maybe_put("side", side)
        |> maybe_put("caption", caption)

      {:ok, pointer}
    end
  end

  defp validate_pointer(_raw, step_index, ptr_index, _mode),
    do: {:error, "Step #{step_index} pointer #{ptr_index} must be a JSON object"}

  defp validate_pointer_kind("file", _label, _mode), do: {:ok, "file"}

  defp validate_pointer_kind("diff", label, :standalone),
    do: {:error, "#{label} `kind` \"diff\" is only allowed in Review Walkthroughs"}

  defp validate_pointer_kind("diff", _label, :review), do: {:ok, "diff"}

  defp validate_pointer_kind(_other, label, _mode),
    do: {:error, "#{label} `kind` must be \"file\" or \"diff\""}

  defp validate_pointer_path(path, label) when is_binary(path) do
    trimmed = String.trim(path)

    cond do
      trimmed == "" ->
        {:error, "#{label} `path` must be a non-empty relative path"}

      Path.type(trimmed) == :absolute ->
        {:error, "#{label} `path` must be relative to the repository"}

      ".." in Path.split(trimmed) ->
        {:error, "#{label} `path` must not contain `..`"}

      true ->
        {:ok, trimmed}
    end
  end

  defp validate_pointer_path(_other, label),
    do: {:error, "#{label} `path` must be a non-empty relative path"}

  defp validate_line_range(start_line, end_line, _label)
       when is_integer(start_line) and is_integer(end_line) and start_line >= 1 and
              end_line >= start_line do
    {:ok, start_line, end_line}
  end

  defp validate_line_range(_start_line, _end_line, label),
    do:
      {:error,
       "#{label} line range must be 1-based inclusive integers with start_line <= end_line"}

  defp validate_pointer_side(nil, "file", _label), do: {:ok, nil}
  defp validate_pointer_side(nil, "diff", _label), do: {:ok, "new"}
  defp validate_pointer_side(side, "diff", _label) when side in ["old", "new"], do: {:ok, side}

  defp validate_pointer_side(_side, "diff", label),
    do: {:error, "#{label} `side` must be \"old\" or \"new\""}

  defp validate_pointer_side(_side, "file", label),
    do: {:error, "#{label} `side` is only valid for \"diff\" pointers"}

  defp require_non_empty_string(value, label) when is_binary(value) do
    trimmed = String.trim(value)
    if trimmed == "", do: {:error, "#{label} must be a non-empty string"}, else: {:ok, trimmed}
  end

  defp require_non_empty_string(_value, label),
    do: {:error, "#{label} must be a non-empty string"}

  defp optional_string(nil, _label), do: {:ok, nil}
  defp optional_string(value, _label) when is_binary(value), do: {:ok, value}
  defp optional_string(_value, label), do: {:error, "#{label} must be a string"}

  defp optional_string_default(nil, default, _label), do: {:ok, default}
  defp optional_string_default(value, _default, _label) when is_binary(value), do: {:ok, value}
  defp optional_string_default(_value, _default, label), do: {:error, "#{label} must be a string"}

  defp require_non_empty_list([_ | _] = list, _label), do: {:ok, list}

  defp require_non_empty_list(_value, label),
    do: {:error, "#{label} must be a non-empty array"}

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)
end
