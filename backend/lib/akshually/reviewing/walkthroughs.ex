defmodule Akshually.Reviewing.Walkthroughs do
  @moduledoc """
  Walkthrough lifecycle, atomic Step revisions, Anchor resolution, excerpt capture, and live
  code pointer resolution. `Akshually.Reviewing` delegates here.
  """

  require Ash.Query

  alias Akshually.Git
  alias Akshually.Highlight
  alias Akshually.Repo
  alias Akshually.Reviewing
  alias Akshually.Reviewing.Session
  alias Akshually.Reviewing.Step
  alias Akshually.Reviewing.Thread
  alias Akshually.Reviewing.Walkthrough
  alias Akshually.Reviewing.WalkthroughDocument

  # Lines of surrounding context shown above and below a pointer's target range by default.
  @default_context 5

  @doc "How the agent and the Window name `walkthrough`: `W1`, `W2`, …"
  @spec walkthrough_id(Walkthrough.t()) :: String.t()
  def walkthrough_id(%Walkthrough{number: number}), do: "W#{number}"

  @doc """
  Opens a standalone Walkthrough Session in the repository containing `cwd`, validating
  `doc` and capturing live file excerpts for every pointer. Blocks on `git` and disk reads.
  """
  @spec open_walkthrough(Path.t(), map()) ::
          {:ok, {Session.t(), Walkthrough.t()}} | {:error, String.t() | Exception.t()}
  def open_walkthrough(cwd, doc) when is_map(doc) do
    with {:ok, validated} <- WalkthroughDocument.validate(doc, :standalone),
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

  @doc """
  Atomically revises the Walkthrough of an open standalone Walkthrough `session` using `doc`.

  Matches Steps by their stable `step_id`: edited or reordered Steps keep their `visited`
  state and attached Threads, new Steps are inserted, and deleted Steps have their Threads
  marked `Outdated` while preserving their captured Step title or code excerpt.
  """
  @spec update_walkthrough(Session.t(), map()) ::
          {:ok, Walkthrough.t()} | {:error, :ended | String.t() | Exception.t()}
  def update_walkthrough(%Session{id: session_id}, doc) when is_map(doc) do
    with {:ok, validated} <- WalkthroughDocument.validate(doc, :standalone),
         {:ok, %Session{} = session} <- load_open_walkthrough_session(session_id),
         %Walkthrough{} = current <- walkthrough(session) do
      # Capture excerpts outside the SQLite write transaction so disk I/O never holds the lock.
      prepared = prepare_steps(validated.steps, session.repo)
      commit_revision(session, current, validated, prepared)
    else
      nil -> {:error, "Session #{session_id} has no Walkthrough"}
      {:error, _} = error -> error
    end
  end

  def update_walkthrough(_session, _doc),
    do: {:error, "Walkthrough document must be a JSON object"}

  defp prepare_steps(steps, repo) do
    Enum.map(steps, fn step ->
      %{step | pointers: Enum.map(step.pointers, &capture_excerpt(&1, repo))}
    end)
  end

  defp commit_revision(session, current, validated, prepared) do
    case Repo.transaction(fn -> apply_revision(session, current, validated, prepared) end) do
      {:ok, {:ok, updated, notifications}} ->
        Ash.Notifier.notify(notifications)
        {:ok, updated}

      {:ok, {:error, error}} ->
        {:error, error}

      {:error, error} ->
        {:error, error}
    end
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
  Validates a Walkthrough Anchor (`:walkthrough`, `:step`, or `:step_lines`) against `session`
  and returns its persisted attributes and captured excerpt.
  """
  @spec resolve_anchor(Session.t(), map()) ::
          {:ok,
           %{
             walkthrough_id: Ecto.UUID.t(),
             walkthrough_number: pos_integer(),
             step_id: String.t() | nil,
             excerpt: String.t()
           }}
          | {:error, String.t()}
  def resolve_anchor(%Session{} = session, %{kind: :walkthrough, walkthrough: wt_id}) do
    with {:ok, wt} <- find_walkthrough(session, wt_id) do
      {:ok,
       %{
         walkthrough_id: wt.id,
         walkthrough_number: wt.number,
         step_id: nil,
         excerpt: ""
       }}
    end
  end

  def resolve_anchor(%Session{} = session, %{kind: :step, walkthrough: wt_id, step: step_id}) do
    with {:ok, wt} <- find_walkthrough(session, wt_id),
         {:ok, step} <- find_step(wt, step_id) do
      {:ok,
       %{
         walkthrough_id: wt.id,
         walkthrough_number: wt.number,
         step_id: step.step_id,
         excerpt: step.title
       }}
    end
  end

  def resolve_anchor(
        %Session{} = session,
        %{
          kind: :step_lines,
          walkthrough: wt_id,
          step: step_id,
          path: path,
          start: first,
          end: last
        }
      )
      when is_binary(path) and is_integer(first) and is_integer(last) do
    with {:ok, wt} <- find_walkthrough(session, wt_id),
         {:ok, step} <- find_step(wt, step_id),
         {:ok, excerpt} <- step_lines_excerpt(session.repo, step, path, first, last) do
      {:ok,
       %{
         walkthrough_id: wt.id,
         walkthrough_number: wt.number,
         step_id: step.step_id,
         excerpt: excerpt
       }}
    end
  end

  def resolve_anchor(_session, anchor),
    do: {:error, "can't read the Anchor #{inspect(anchor)}"}

  @doc """
  Resolves a Step's code `pointer` against `session`'s repository, returning syntax-highlighted
  lines covering the target range plus surrounding context (`:context_above`, `:context_below`).

  When the referenced file is missing, shorter than `end_line`, or the lines at
  `start_line..end_line` no longer match the captured excerpt, returns `outdated?: true` with
  the captured excerpt from when the Step was written.
  """
  @spec resolve_pointer(Session.t(), map(), keyword()) :: map()
  def resolve_pointer(%Session{repo: repo}, pointer, opts \\ []) do
    path = pointer["path"]
    above = Keyword.get(opts, :context_above, @default_context)
    below = Keyword.get(opts, :context_below, @default_context)

    case read_repo_file(repo, path) do
      {:ok, content} ->
        if excerpt_matches?(content, pointer) do
          slice_pointer(pointer, Highlight.lines(path, content), above, below)
        else
          outdated_pointer(pointer)
        end

      :error ->
        outdated_pointer(pointer)
    end
  end

  defp excerpt_matches?(content, pointer) do
    start_line = pointer["start_line"]
    end_line = pointer["end_line"]
    lines = split_lines(content)

    if start_line >= 1 and end_line <= length(lines) do
      captured = pointer["excerpt"]

      if is_binary(captured) and captured != "" do
        live = lines |> Enum.slice((start_line - 1)..(end_line - 1)) |> Enum.join("\n")
        live == captured
      else
        true
      end
    else
      false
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

  # --- Revision internals ---

  defp load_open_walkthrough_session(session_id) do
    case Reviewing.get_session(session_id) do
      {:ok, %Session{source: :walkthrough, ending: nil} = session} -> {:ok, session}
      {:ok, %Session{source: :walkthrough}} -> {:error, :ended}
      {:ok, _other} -> {:error, "Session #{session_id} is not a standalone Walkthrough"}
      {:error, _not_found} -> {:error, "no Session #{session_id}"}
    end
  end

  defp apply_revision(session, current, validated, prepared_steps) do
    existing_by_id = Map.new(current.steps, &{&1.step_id, &1})
    new_ids = MapSet.new(prepared_steps, & &1.step_id)
    removed = Enum.reject(current.steps, &MapSet.member?(new_ids, &1.step_id))

    with {:ok, updated_wt} <-
           current
           |> Ash.Changeset.for_update(:revise, %{
             title: validated.title,
             summary: validated.summary
           })
           |> Ash.update(),
         {:ok, thread_notifications} <- outdate_and_remove_steps(current, removed),
         {:ok, steps} <- upsert_steps(updated_wt, existing_by_id, prepared_steps),
         {:ok, _session, session_notifications} <-
           session
           |> Ash.Changeset.for_update(:retitle, %{title: validated.title})
           |> Ash.update(return_notifications?: true) do
      {:ok, %{updated_wt | steps: steps}, thread_notifications ++ session_notifications}
    else
      {:error, error} -> Repo.rollback(error)
    end
  end

  defp outdate_and_remove_steps(walkthrough, removed) do
    Enum.reduce_while(removed, {:ok, []}, fn step, {:ok, acc} ->
      with {:ok, notifications} <- mark_step_threads_outdated(walkthrough.id, step),
           :ok <- step |> Ash.Changeset.for_destroy(:remove) |> Ash.destroy() do
        {:cont, {:ok, acc ++ notifications}}
      else
        {:error, error} -> {:halt, {:error, error}}
      end
    end)
  end

  defp mark_step_threads_outdated(walkthrough_id, step) do
    threads =
      Thread
      |> Ash.Query.filter(walkthrough_id == ^walkthrough_id and step_id == ^step.step_id)
      |> Ash.read!()

    Enum.reduce_while(threads, {:ok, []}, fn thread, {:ok, acc} ->
      excerpt =
        if thread.kind == :step and thread.excerpt == "", do: step.title, else: thread.excerpt

      case thread
           |> Ash.Changeset.for_update(:mark_step_outdated, %{outdated: true, excerpt: excerpt})
           |> Ash.update(return_notifications?: true) do
        {:ok, _updated, notifications} -> {:cont, {:ok, acc ++ notifications}}
        {:error, error} -> {:halt, {:error, error}}
      end
    end)
  end

  defp upsert_steps(walkthrough, existing_by_id, prepared_steps) do
    prepared_steps
    |> Enum.with_index(1)
    |> Enum.reduce_while({:ok, []}, fn {step_spec, position}, {:ok, acc} ->
      result =
        case Map.get(existing_by_id, step_spec.step_id) do
          nil ->
            Step
            |> Ash.Changeset.for_create(:create, %{
              walkthrough_id: walkthrough.id,
              step_id: step_spec.step_id,
              position: position,
              title: step_spec.title,
              body: step_spec.body,
              pointers: step_spec.pointers,
              visited: false
            })
            |> Ash.create()

          existing ->
            existing
            |> Ash.Changeset.for_update(:revise, %{
              position: position,
              title: step_spec.title,
              body: step_spec.body,
              pointers: step_spec.pointers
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

  # --- Creation & Anchor helpers ---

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

  defp find_walkthrough(session, "W" <> digits) do
    case Integer.parse(digits) do
      {number, ""} when number >= 1 ->
        case Enum.find(walkthroughs(session), &(&1.number == number)) do
          nil -> {:error, "no Walkthrough W#{number} in this Session"}
          wt -> {:ok, wt}
        end

      _other ->
        {:error, "invalid Walkthrough ID `W#{digits}`"}
    end
  end

  defp find_walkthrough(_session, wt_id), do: {:error, "invalid Walkthrough ID `#{wt_id}`"}

  defp find_step(walkthrough, step_id) when is_binary(step_id) do
    case Enum.find(walkthrough.steps, &(&1.step_id == step_id)) do
      nil -> {:error, "no Step `#{step_id}` in Walkthrough W#{walkthrough.number}"}
      step -> {:ok, step}
    end
  end

  defp find_step(_walkthrough, step_id), do: {:error, "invalid Step ID `#{inspect(step_id)}`"}

  defp step_lines_excerpt(repo, step, path, first, last) do
    cond do
      first < 1 or first > last ->
        {:error, "#{path} has no lines #{first}-#{last}"}

      not Enum.any?(step.pointers, &(&1["path"] == path)) ->
        {:error, "#{path} is not pointed to by Step `#{step.step_id}`"}

      true ->
        read_line_slice(repo, path, first, last)
    end
  end

  defp read_line_slice(repo, path, first, last) do
    with {:ok, content} <- read_repo_file(repo, path),
         lines = String.split(content, ~r/(?<=\n)/, trim: true),
         true <- last <= length(lines) do
      {:ok, lines |> Enum.slice(first - 1, last - first + 1) |> Enum.join()}
    else
      :error -> {:error, "can't read #{path}"}
      false -> {:error, "#{path} has no lines #{first}-#{last}"}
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
end
