defmodule Akshually.Reviewing.WalkthroughDocument do
  @moduledoc """
  Validation and normalisation of Walkthrough JSON documents for standalone and Review
  Walkthroughs. Used by `Akshually.Reviewing.Walkthroughs`.
  """

  @typedoc "A validated Walkthrough document ready to persist."
  @type validated :: %{
          title: String.t(),
          summary: String.t() | nil,
          steps: [
            %{
              step_id: String.t(),
              title: String.t(),
              body: String.t(),
              pointers: [map()]
            }
          ]
        }

  @doc """
  Validates a decoded Walkthrough JSON `doc` for `mode` (`:standalone` or `:review`),
  assigning auto-generated `step_id`s where omitted and rejecting invalid titles, empty
  Step lists, duplicate or blank Step IDs, or invalid code pointers.
  """
  @spec validate(map(), :standalone | :review) :: {:ok, validated()} | {:error, String.t()}
  def validate(doc, mode) when is_map(doc) and mode in [:standalone, :review] do
    with {:ok, title} <- require_non_empty_string(doc["title"], "Walkthrough `title`"),
         {:ok, summary} <- optional_string(doc["summary"], "Walkthrough `summary`"),
         {:ok, raw_steps} <- require_non_empty_list(doc["steps"], "Walkthrough `steps`"),
         {:ok, steps} <- validate_steps(raw_steps, mode) do
      {:ok, %{title: title, summary: summary, steps: steps}}
    end
  end

  def validate(_doc, _mode),
    do: {:error, "Walkthrough document must be a JSON object"}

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
