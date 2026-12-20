defmodule Akshually.Reviewing.Walkthroughs do
  @moduledoc """
  Walkthrough lifecycle, atomic Step revisions, Anchor resolution, and delegation of live
  code pointer resolution. `Akshually.Reviewing` delegates here.
  """

  require Ash.Query

  alias Akshually.Git
  alias Akshually.PubSub
  alias Akshually.Repo
  alias Akshually.Reviewing
  alias Akshually.Reviewing.PullRequests
  alias Akshually.Reviewing.Round
  alias Akshually.Reviewing.Session
  alias Akshually.Reviewing.Sessions
  alias Akshually.Reviewing.Step
  alias Akshually.Reviewing.Thread
  alias Akshually.Reviewing.Walkthrough
  alias Akshually.Reviewing.WalkthroughDocument
  alias Akshually.Reviewing.WalkthroughPointers

  @doc "How the agent and the Window name `walkthrough`: `W1`, `W2`, …"
  @spec walkthrough_id(Walkthrough.t()) :: String.t()
  def walkthrough_id(%Walkthrough{number: number}), do: "W#{number}"

  @doc """
  The human asks the agent for a Walkthrough anchored at `anchor` (`:lines`, `:file`, or
  `:review`), with an optional markdown `note`. Creates a Thread flagged
  `walkthrough_requested: true` that flows through the Review's next Round and is never
  Published to a Forge.
  """
  @spec request_walkthrough(Session.t(), Reviewing.Anchor.t(), String.t()) ::
          {:ok, Thread.t()} | {:error, String.t() | Exception.t()}
  def request_walkthrough(session, anchor, note \\ "")

  def request_walkthrough(%Session{id: id}, %{kind: kind} = anchor, note)
      when kind in [:lines, :file, :review] and is_binary(note) do
    Thread
    |> Ash.Changeset.for_create(:start, %{
      session_id: id,
      anchor: anchor,
      body: note,
      suggestion: nil,
      by: :human,
      walkthrough_requested: true
    })
    |> Ash.create()
  end

  def request_walkthrough(_session, _anchor, _note),
    do: {:error, "Walkthrough requests must be anchored to lines, a file, or the Review"}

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
         {:ok, walkthrough} <- create_walkthrough(session, 1, validated, nil) do
      {:ok, {session, walkthrough}}
    end
  end

  def open_walkthrough(_cwd, _doc),
    do: {:error, "Walkthrough document must be a JSON object"}

  @doc """
  Attaches a new Walkthrough (or atomically revises an existing one when `opts[:id]` is
  given, e.g. `"W1"`) on a local Review Session (`cwd`) or a Pull Request Review Session
  (`{:pr, url}`).

  When called on a local branch with no open Review Session yet, opens one in the agent's
  Turn without setting `agent`, so a subsequent `draft` (`:co_reviewer`) or `review`
  (`:author`) locks the role cleanly. Blocks on `git` or the Forge.
  """
  @spec attach_walkthrough(Path.t() | {:pr, String.t()}, map(), keyword()) ::
          {:ok, {Session.t(), Walkthrough.t()}}
          | {:error, :ended | String.t() | Exception.t()}
  def attach_walkthrough(target, doc, opts \\ [])

  def attach_walkthrough(target, doc, opts) when is_map(doc) do
    with {:ok, validated} <- WalkthroughDocument.validate(doc, :review),
         {:ok, session} <- open_review_session(target),
         {:ok, requested_by_thread_id} <- resolve_requested_thread(session, opts[:thread]),
         changeset = maybe_load_changeset(session, validated.steps),
         {:ok, walkthrough} <-
           upsert_walkthrough(session, validated, changeset, opts[:id], requested_by_thread_id) do
      PubSub.broadcast("session:" <> session.id, "walkthrough", %{id: walkthrough.id})
      {:ok, {session, walkthrough}}
    end
  end

  def attach_walkthrough(_target, _doc, _opts),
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
      prepared = prepare_steps(validated.steps, session, nil)
      commit_revision(session, current, validated, prepared, retitle?: true)
    else
      nil -> {:error, "Session #{session_id} has no Walkthrough"}
      {:error, _} = error -> error
    end
  end

  def update_walkthrough(_session, _doc),
    do: {:error, "Walkthrough document must be a JSON object"}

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
         {:ok, excerpt} <- step_lines_excerpt(session, step, path, first, last) do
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
  Resolves a Step's code `pointer` against `session`. See
  `Akshually.Reviewing.WalkthroughPointers.resolve_pointer/3`.
  """
  @spec resolve_pointer(Session.t(), map(), keyword()) :: map()
  def resolve_pointer(%Session{} = session, pointer, opts \\ []) do
    WalkthroughPointers.resolve_pointer(session, pointer, opts)
  end

  # --- Review Session attachment ---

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

  defp resolve_requested_thread(_session, nil), do: {:ok, nil}

  defp resolve_requested_thread(session, thread_ref) when is_binary(thread_ref) do
    with {:ok, number} <- parse_thread_id(thread_ref),
         %Thread{id: id} <- Enum.find(Reviewing.threads(session), &(&1.number == number)) do
      {:ok, id}
    else
      :error -> {:error, "Thread ID `#{thread_ref}` must look like `T1`"}
      nil -> {:error, "no Thread #{thread_ref} in this Session"}
    end
  end

  defp resolve_requested_thread(_session, other),
    do: {:error, "Thread ID `#{inspect(other)}` must look like `T1`"}

  defp parse_thread_id("T" <> digits) do
    case Integer.parse(digits) do
      {number, ""} when number >= 1 -> {:ok, number}
      _ -> :error
    end
  end

  defp parse_thread_id(_other), do: :error

  defp upsert_walkthrough(session, validated, changeset, nil, requested_by_thread_id) do
    next_number =
      session
      |> walkthroughs()
      |> Enum.map(& &1.number)
      |> Enum.max(fn -> 0 end)
      |> Kernel.+(1)

    create_walkthrough(session, next_number, validated, changeset, requested_by_thread_id)
  end

  defp upsert_walkthrough(session, validated, changeset, id, _requested_by_thread_id)
       when is_binary(id) do
    with {:ok, number} <- parse_walkthrough_id(id),
         %Walkthrough{} = existing <- Enum.find(walkthroughs(session), &(&1.number == number)) do
      prepared = prepare_steps(validated.steps, session, changeset)
      commit_revision(session, existing, validated, prepared, retitle?: false)
    else
      :error -> {:error, "Walkthrough ID `#{id}` must look like `W1`"}
      nil -> {:error, "no Walkthrough #{id} in this Session"}
    end
  end

  defp parse_walkthrough_id("W" <> digits) do
    case Integer.parse(digits) do
      {number, ""} when number >= 1 -> {:ok, number}
      _ -> :error
    end
  end

  defp parse_walkthrough_id(_other), do: :error

  # --- Revision internals ---

  defp load_open_walkthrough_session(session_id) do
    case Reviewing.get_session(session_id) do
      {:ok, %Session{source: :walkthrough, ending: nil} = session} -> {:ok, session}
      {:ok, %Session{source: :walkthrough}} -> {:error, :ended}
      {:ok, _other} -> {:error, "Session #{session_id} is not a standalone Walkthrough"}
      {:error, _not_found} -> {:error, "no Session #{session_id}"}
    end
  end

  defp prepare_steps(steps, session, changeset) do
    Enum.map(steps, fn step ->
      pointers =
        Enum.map(step.pointers, &WalkthroughPointers.capture_excerpt(&1, session, changeset))

      %{step | pointers: pointers}
    end)
  end

  defp commit_revision(session, current, validated, prepared, opts) do
    case Repo.transaction(fn -> apply_revision(session, current, validated, prepared, opts) end) do
      {:ok, {:ok, updated, notifications}} ->
        Ash.Notifier.notify(notifications)
        {:ok, updated}

      {:ok, {:error, error}} ->
        {:error, error}

      {:error, error} ->
        {:error, error}
    end
  end

  defp apply_revision(session, current, validated, prepared_steps, opts) do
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
         {:ok, session_notifications} <- maybe_retitle(session, validated.title, opts[:retitle?]) do
      {:ok, %{updated_wt | steps: steps}, thread_notifications ++ session_notifications}
    else
      {:error, error} -> Repo.rollback(error)
    end
  end

  defp maybe_retitle(session, title, true) do
    case session
         |> Ash.Changeset.for_update(:retitle, %{title: title})
         |> Ash.update(return_notifications?: true) do
      {:ok, _session, notifications} -> {:ok, notifications}
      {:error, error} -> {:error, error}
    end
  end

  defp maybe_retitle(_session, _title, _false), do: {:ok, []}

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

  defp create_walkthrough(
         session,
         number,
         validated,
         changeset,
         requested_by_thread_id \\ nil
       ) do
    prepared = prepare_steps(validated.steps, session, changeset)

    with {:ok, walkthrough} <-
           Walkthrough
           |> Ash.Changeset.for_create(:create, %{
             session_id: session.id,
             number: number,
             title: validated.title,
             summary: validated.summary,
             requested_by_thread_id: requested_by_thread_id
           })
           |> Ash.create(),
         {:ok, steps} <- upsert_steps(walkthrough, %{}, prepared) do
      {:ok, %{walkthrough | steps: steps}}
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

  defp step_lines_excerpt(session, step, path, first, last) do
    cond do
      first < 1 or first > last ->
        {:error, "#{path} has no lines #{first}-#{last}"}

      not Enum.any?(step.pointers, &(&1["path"] == path)) ->
        {:error, "#{path} is not pointed to by Step `#{step.step_id}`"}

      true ->
        WalkthroughPointers.read_line_slice(session, path, first, last)
    end
  end
end
