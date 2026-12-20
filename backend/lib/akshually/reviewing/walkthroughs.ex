defmodule Akshually.Reviewing.Walkthroughs do
  @moduledoc """
  Walkthrough lifecycle, atomic Step revisions, Anchor resolution, and delegation of live
  code pointer resolution. `Akshually.Reviewing` delegates here.
  """

  require Ash.Query

  alias Akshually.Forge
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
  alias Akshually.Reviewing.WalkthroughRevisions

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
         {:ok, branch} <- Git.branch(repo) do
      # Capture excerpts outside the SQLite write transaction so disk I/O never holds the lock.
      draft_session = %Session{source: :walkthrough, repo: repo, branch: branch}
      prepared = WalkthroughRevisions.prepare_steps(validated.steps, draft_session, nil)
      WalkthroughRevisions.commit_open(repo, branch, validated, prepared)
    end
  end

  def open_walkthrough(_cwd, _doc),
    do: {:error, "Walkthrough document must be a JSON object"}

  @doc """
  Attaches a new Walkthrough (or atomically revises an existing one when `opts[:id]` is
  given, e.g. `"W1"`) on a local Review Session (`cwd`) or a Pull Request Review Session
  (`{:pr, url}`).

  When called on a local branch with no open Review Session yet (and neither `opts[:id]` nor
  `opts[:thread]` is given), opens one in the agent's Turn without setting `agent`, so a
  subsequent `draft` (`:co_reviewer`) or `review` (`:author`) locks the role cleanly. When
  `opts[:id]` or `opts[:thread]` is given, requires an existing open Session. Blocks on
  `git` or the Forge.
  """
  @spec attach_walkthrough(Path.t() | {:pr, String.t()}, map(), keyword()) ::
          {:ok, {Session.t(), Walkthrough.t()}}
          | {:error, :ended | String.t() | Exception.t()}
  def attach_walkthrough(target, doc, opts \\ [])

  def attach_walkthrough(target, doc, opts) when is_map(doc) do
    with {:ok, validated} <- WalkthroughDocument.validate(doc, :review),
         {:ok, walkthrough_number} <- parse_optional_id(opts[:id], "W", "Walkthrough"),
         {:ok, thread_number} <- parse_optional_id(opts[:thread], "T", "Thread"),
         must_exist? = not is_nil(walkthrough_number) or not is_nil(thread_number),
         {:ok, session} <- resolve_review_session(target, must_exist?),
         {:ok, requested_by_thread_id} <- resolve_requested_thread(session, thread_number),
         changeset = maybe_load_changeset(session, validated.steps),
         # Capture excerpts outside the session lock and DB transaction.
         prepared = WalkthroughRevisions.prepare_steps(validated.steps, session, changeset),
         {:ok, walkthrough} <-
           upsert_walkthrough(
             session,
             validated,
             prepared,
             walkthrough_number,
             requested_by_thread_id
           ) do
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
      prepared = WalkthroughRevisions.prepare_steps(validated.steps, session, nil)
      WalkthroughRevisions.commit_revision(session, current, validated, prepared, retitle?: true)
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
        } = anchor
      )
      when is_binary(path) and is_integer(first) and is_integer(last) do
    with {:ok, wt} <- find_walkthrough(session, wt_id),
         {:ok, step} <- find_step(wt, step_id),
         side = anchor[:side] || infer_pointer_side(step, path, first, last),
         {:ok, excerpt} <- step_lines_excerpt(session, step, path, first, last, side) do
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

  defp resolve_review_session(target, false), do: open_review_session(target)
  defp resolve_review_session(target, true), do: find_existing_review_session(target)

  defp find_existing_review_session({:pr, url}) when is_binary(url) do
    with {:ok, {host, place}} <- Forge.locate(url) do
      found =
        host.host
        |> String.downcase()
        |> Reviewing.pull_request_sessions!(place.number)
        |> Enum.find(&(String.downcase(&1.repo) == String.downcase(place.repo)))

      case found do
        nil -> {:error, "no Session on #{url}"}
        %Session{ending: nil} = session -> {:ok, session}
        %Session{} -> {:error, :ended}
      end
    end
  end

  defp find_existing_review_session(cwd) when is_binary(cwd) do
    with {:ok, repo} <- Git.toplevel(cwd),
         {:ok, branch} <- Git.branch(repo) do
      case Reviewing.current_session(repo, branch) do
        {:ok, nil} -> {:error, "no Session for #{repo} on branch #{branch}"}
        {:ok, %Session{ending: nil} = session} -> {:ok, session}
        {:ok, %Session{}} -> {:error, :ended}
        {:error, error} -> {:error, error}
      end
    end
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

  defp parse_optional_id(nil, _prefix, _label), do: {:ok, nil}

  defp parse_optional_id(value, prefix, label) when is_binary(value) do
    case parse_prefixed_id(value, prefix) do
      {:ok, number} -> {:ok, number}
      :error -> {:error, "#{label} ID `#{value}` must look like `#{prefix}1`"}
    end
  end

  defp parse_optional_id(other, prefix, label),
    do: {:error, "#{label} ID `#{inspect(other)}` must look like `#{prefix}1`"}

  defp parse_prefixed_id(value, prefix) when is_binary(value) do
    prefix_len = byte_size(prefix)

    case value do
      <<^prefix::binary-size(^prefix_len), digits::binary>> ->
        case Integer.parse(digits) do
          {number, ""} when number >= 1 -> {:ok, number}
          _ -> :error
        end

      _other ->
        :error
    end
  end

  defp resolve_requested_thread(_session, nil), do: {:ok, nil}

  defp resolve_requested_thread(session, number) when is_integer(number) do
    case Enum.find(Reviewing.threads(session), &(&1.number == number)) do
      %Thread{id: id} -> {:ok, id}
      nil -> {:error, "no Thread T#{number} in this Session"}
    end
  end

  defp with_session_lock(session_id, fun) do
    lock = {{Reviewing, :session_walkthrough, session_id}, self()}
    :global.trans(lock, fun, [node()], :infinity)
  end

  defp upsert_walkthrough(session, validated, prepared, nil, requested_by_thread_id) do
    with_session_lock(session.id, fn ->
      Repo.transaction(fn ->
        insert_next_walkthrough(session, validated, prepared, requested_by_thread_id)
      end)
    end)
  end

  defp upsert_walkthrough(session, validated, prepared, number, _requested_by_thread_id)
       when is_integer(number) do
    with_session_lock(session.id, fn ->
      case Enum.find(walkthroughs(session), &(&1.number == number)) do
        %Walkthrough{} = existing ->
          WalkthroughRevisions.commit_revision(session, existing, validated, prepared,
            retitle?: false
          )

        nil ->
          {:error, "no Walkthrough W#{number} in this Session"}
      end
    end)
  end

  defp insert_next_walkthrough(session, validated, prepared, requested_by_thread_id) do
    next_number =
      session
      |> walkthroughs()
      |> Enum.map(& &1.number)
      |> Enum.max(fn -> 0 end)
      |> Kernel.+(1)

    case WalkthroughRevisions.insert_with_steps(
           session,
           next_number,
           validated,
           prepared,
           requested_by_thread_id
         ) do
      {:ok, walkthrough} -> walkthrough
      {:error, error} -> Repo.rollback(error)
    end
  end

  defp load_open_walkthrough_session(session_id) do
    case Reviewing.get_session(session_id) do
      {:ok, %Session{source: :walkthrough, ending: nil} = session} -> {:ok, session}
      {:ok, %Session{source: :walkthrough}} -> {:error, :ended}
      {:ok, _other} -> {:error, "Session #{session_id} is not a standalone Walkthrough"}
      {:error, _not_found} -> {:error, "no Session #{session_id}"}
    end
  end

  # --- Anchor helpers ---

  defp find_walkthrough(session, wt_id) when is_binary(wt_id) do
    case parse_prefixed_id(wt_id, "W") do
      {:ok, number} ->
        case Enum.find(walkthroughs(session), &(&1.number == number)) do
          nil -> {:error, "no Walkthrough W#{number} in this Session"}
          wt -> {:ok, wt}
        end

      :error ->
        {:error, "invalid Walkthrough ID `#{wt_id}`"}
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

  defp step_lines_excerpt(session, step, path, first, last, side) do
    cond do
      first < 1 or first > last ->
        {:error, "#{path} has no lines #{first}-#{last}"}

      not Enum.any?(step.pointers, &(&1["path"] == path)) ->
        {:error, "#{path} is not pointed to by Step `#{step.step_id}`"}

      true ->
        WalkthroughPointers.read_line_slice(session, path, first, last, side)
    end
  end

  defp infer_pointer_side(step, path, first, last) do
    matching = Enum.filter(step.pointers, &(&1["path"] == path))

    cond do
      Enum.any?(
        matching,
        &(&1["kind"] == "diff" and &1["side"] == "old" and first >= &1["start_line"] and
              last <= &1["end_line"])
      ) ->
        :old

      matching != [] and Enum.all?(matching, &(&1["kind"] == "diff" and &1["side"] == "old")) ->
        :old

      true ->
        :new
    end
  end
end
