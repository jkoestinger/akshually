defmodule Akshually.Reviewing.Walkthroughs do
  @moduledoc """
  Walkthrough lifecycle, Step validation, excerpt capture, and live code pointer resolution.
  `Akshually.Reviewing` delegates here.
  """

  require Ash.Query

  alias Akshually.Git
  alias Akshually.PubSub
  alias Akshually.Reviewing
  alias Akshually.Reviewing.PullRequests
  alias Akshually.Reviewing.Round
  alias Akshually.Reviewing.Session
  alias Akshually.Reviewing.Sessions
  alias Akshually.Reviewing.Step
  alias Akshually.Reviewing.Walkthrough
  alias Akshually.Reviewing.WalkthroughPointers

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
         {:ok, walkthrough} <- create_walkthrough(session, 1, validated, nil) do
      {:ok, {session, walkthrough}}
    end
  end

  def open_walkthrough(_cwd, _doc),
    do: {:error, "Walkthrough document must be a JSON object"}

  @doc """
  Attaches a new Walkthrough (or updates an existing one when `opts[:id]` is given, e.g.
  `"W1"`) to a local Review Session (`cwd`) or a Pull Request Review Session (`{:pr, url}`).

  When called on a local branch with no open Review Session yet, opens one in the agent's
  Turn without setting `agent`, so a subsequent `draft` (`:co_reviewer`) or `review`
  (`:author`) locks the role cleanly. Blocks on `git` or the Forge.
  """
  @spec attach_walkthrough(Path.t() | {:pr, String.t()}, map(), keyword()) ::
          {:ok, {Session.t(), Walkthrough.t()}}
          | {:error, :ended | String.t() | Exception.t()}
  def attach_walkthrough(target, doc, opts \\ [])

  def attach_walkthrough(target, doc, opts) when is_map(doc) do
    with {:ok, validated} <- validate_document(doc, :review),
         {:ok, session} <- open_review_session(target),
         changeset = maybe_load_changeset(session, validated.steps),
         {:ok, walkthrough} <- upsert_walkthrough(session, validated, changeset, opts[:id]) do
      PubSub.broadcast("session:" <> session.id, "walkthrough", %{id: walkthrough.id})
      {:ok, {session, walkthrough}}
    end
  end

  def attach_walkthrough(_target, _doc, _opts),
    do: {:error, "Walkthrough document must be a JSON object"}

  @doc "How the agent and the Window name `walkthrough`: `W1`, `W2`, …"
  @spec walkthrough_id(Walkthrough.t()) :: String.t()
  def walkthrough_id(%Walkthrough{number: number}), do: "W#{number}"

  @doc "Whether at least one Round has been handed over on `session`."
  @spec has_rounds?(Session.t()) :: boolean()
  def has_rounds?(%Session{id: id}) do
    Round
    |> Ash.Query.filter(session_id == ^id)
    |> Ash.Query.limit(1)
    |> Ash.read!() != []
  end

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
  Resolves a Step's code `pointer` against `session`. See
  `Akshually.Reviewing.WalkthroughPointers.resolve_pointer/3`.
  """
  @spec resolve_pointer(Session.t(), map(), keyword()) :: map()
  def resolve_pointer(%Session{} = session, pointer, opts \\ []) do
    WalkthroughPointers.resolve_pointer(session, pointer, opts)
  end

  defp open_review_session({:pr, url}) when is_binary(url) do
    case PullRequests.open_co_review(url) do
      {:ok, %Session{ending: nil} = session} -> {:ok, session}
      {:ok, %Session{}} -> {:error, :ended}
      {:error, _} = error -> error
    end
  end

  defp open_review_session(cwd) when is_binary(cwd) do
    with {:ok, repo} <- Git.toplevel(cwd),
         {:ok, branch} <- Git.branch(repo),
         {:ok, _settings} <- Sessions.settings() do
      Sessions.with_branch_lock(repo, branch, fn ->
        find_or_open_local_review(repo, branch)
      end)
    end
  end

  defp find_or_open_local_review(repo, branch) do
    case Reviewing.current_session(repo, branch) do
      {:ok, nil} -> Reviewing.open_session(%{repo: repo, branch: branch, turn: :agent})
      {:ok, %Session{ending: nil} = session} -> {:ok, session}
      {:ok, %Session{}} -> {:error, :ended}
      {:error, error} -> {:error, error}
    end
  end

  defp maybe_load_changeset(session, steps) do
    has_diff? =
      Enum.any?(steps, fn step ->
        Enum.any?(step.pointers, &(&1["kind"] == "diff"))
      end)

    if has_diff? do
      case Reviewing.changeset(session) do
        {:ok, changeset} -> changeset
        {:error, _} -> nil
      end
    else
      nil
    end
  end

  defp upsert_walkthrough(session, validated, changeset, nil) do
    next_number =
      session
      |> walkthroughs()
      |> Enum.map(& &1.number)
      |> Enum.max(fn -> 0 end)
      |> Kernel.+(1)

    create_walkthrough(session, next_number, validated, changeset)
  end

  defp upsert_walkthrough(session, validated, changeset, id) when is_binary(id) do
    with {:ok, number} <- parse_walkthrough_id(id),
         %Walkthrough{} = existing <- Enum.find(walkthroughs(session), &(&1.number == number)),
         {:ok, revised} <-
           existing
           |> Ash.Changeset.for_update(:revise, %{
             title: validated.title,
             summary: validated.summary
           })
           |> Ash.update(),
         {:ok, steps} <- sync_steps(revised, existing.steps, validated.steps, session, changeset) do
      {:ok, %{revised | steps: steps}}
    else
      :error -> {:error, "Walkthrough ID `#{id}` must look like `W1`"}
      nil -> {:error, "no Walkthrough #{id} in this Session"}
      {:error, _} = error -> error
    end
  end

  defp parse_walkthrough_id("W" <> digits) do
    case Integer.parse(digits) do
      {number, ""} when number >= 1 -> {:ok, number}
      _ -> :error
    end
  end

  defp parse_walkthrough_id(_other), do: :error

  defp create_walkthrough(session, number, validated, changeset) do
    with {:ok, walkthrough} <-
           Walkthrough
           |> Ash.Changeset.for_create(:create, %{
             session_id: session.id,
             number: number,
             title: validated.title,
             summary: validated.summary
           })
           |> Ash.create(),
         {:ok, steps} <- create_steps(walkthrough, validated.steps, session, changeset) do
      {:ok, %{walkthrough | steps: steps}}
    end
  end

  defp create_steps(walkthrough, steps, session, changeset) do
    steps
    |> Enum.with_index(1)
    |> Enum.reduce_while({:ok, []}, fn {step, position}, {:ok, acc} ->
      pointers =
        Enum.map(step.pointers, &WalkthroughPointers.capture_excerpt(&1, session, changeset))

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

  defp sync_steps(walkthrough, existing_steps, incoming_steps, session, changeset) do
    existing_by_id = Map.new(existing_steps, &{&1.step_id, &1})
    incoming_ids = MapSet.new(incoming_steps, & &1.step_id)

    for removed <- existing_steps, not MapSet.member?(incoming_ids, removed.step_id) do
      Ash.destroy!(removed)
    end

    incoming_steps
    |> Enum.with_index(1)
    |> Enum.reduce_while({:ok, []}, fn {step, position}, {:ok, acc} ->
      pointers =
        Enum.map(step.pointers, &WalkthroughPointers.capture_excerpt(&1, session, changeset))

      result =
        case Map.get(existing_by_id, step.step_id) do
          nil ->
            Step
            |> Ash.Changeset.for_create(:create, %{
              walkthrough_id: walkthrough.id,
              step_id: step.step_id,
              position: position,
              title: step.title,
              body: step.body,
              pointers: pointers,
              visited: false
            })
            |> Ash.create()

          existing ->
            existing
            |> Ash.Changeset.for_update(:revise, %{
              position: position,
              title: step.title,
              body: step.body,
              pointers: pointers
            })
            |> Ash.update()
        end

      case result do
        {:ok, saved} -> {:cont, {:ok, [saved | acc]}}
        {:error, error} -> {:halt, {:error, error}}
      end
    end)
    |> case do
      {:ok, saved} -> {:ok, Enum.reverse(saved)}
      error -> error
    end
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
