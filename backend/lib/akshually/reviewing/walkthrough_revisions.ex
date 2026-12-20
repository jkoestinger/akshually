defmodule Akshually.Reviewing.WalkthroughRevisions do
  @moduledoc """
  Transactional creation and atomic Step revision of Walkthroughs, including excerpt
  preparation and Outdated marking of open Threads on removed Steps.
  """

  require Ash.Query

  alias Akshually.Changeset
  alias Akshually.Repo
  alias Akshually.Reviewing.Session
  alias Akshually.Reviewing.Step
  alias Akshually.Reviewing.Thread
  alias Akshually.Reviewing.Walkthrough
  alias Akshually.Reviewing.WalkthroughDocument
  alias Akshually.Reviewing.WalkthroughPointers

  @doc """
  Captures live excerpts for every pointer in `steps` against `session` and optional
  `changeset`, outside any database transaction.
  """
  @spec prepare_steps([map()], Session.t(), Changeset.t() | nil) :: [map()]
  def prepare_steps(steps, %Session{} = session, changeset) do
    Enum.map(steps, fn step ->
      pointers =
        Enum.map(step.pointers, &WalkthroughPointers.capture_excerpt(&1, session, changeset))

      %{step | pointers: pointers}
    end)
  end

  @doc """
  Inserts a standalone Walkthrough `Session`, its `Walkthrough`, and all `Step` rows inside
  one transaction, notifying Ash listeners only after commit.
  """
  @spec commit_open(Path.t(), String.t(), WalkthroughDocument.validated(), [map()]) ::
          {:ok, {Session.t(), Walkthrough.t()}} | {:error, Exception.t() | term()}
  def commit_open(repo, branch, validated, prepared) do
    case Repo.transaction(fn -> insert_open(repo, branch, validated, prepared) end) do
      {:ok, {:ok, {session, walkthrough}, notifications}} ->
        Ash.Notifier.notify(notifications)
        {:ok, {session, walkthrough}}

      {:error, error} ->
        {:error, error}
    end
  end

  defp insert_open(repo, branch, validated, prepared) do
    with {:ok, session, notifications} <-
           Session
           |> Ash.Changeset.for_create(:open_walkthrough, %{
             repo: repo,
             branch: branch,
             title: validated.title
           })
           |> Ash.create(return_notifications?: true),
         {:ok, walkthrough} <- insert_with_steps(session, 1, validated, prepared, nil) do
      {:ok, {session, walkthrough}, notifications}
    else
      {:error, error} -> Repo.rollback(error)
    end
  end

  @doc """
  Inserts a `Walkthrough` with `number` and all `prepared` `Step` rows on `session`. Intended
  to run inside a `Repo.transaction/1`.
  """
  @spec insert_with_steps(
          Session.t(),
          pos_integer(),
          WalkthroughDocument.validated(),
          [map()],
          Ecto.UUID.t() | nil
        ) :: {:ok, Walkthrough.t()} | {:error, Exception.t()}
  def insert_with_steps(session, number, validated, prepared, requested_by_thread_id) do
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

  @doc """
  Atomically revises `current` Walkthrough on `session` with `validated` metadata and
  `prepared` Steps inside one transaction, marking open Threads on removed Steps Outdated
  and notifying Ash listeners only after commit.
  """
  @spec commit_revision(
          Session.t(),
          Walkthrough.t(),
          WalkthroughDocument.validated(),
          [map()],
          keyword()
        ) :: {:ok, Walkthrough.t()} | {:error, Exception.t() | term()}
  def commit_revision(session, current, validated, prepared, opts) do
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
      |> Ash.Query.filter(
        walkthrough_id == ^walkthrough_id and step_id == ^step.step_id and is_nil(resolved_by)
      )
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
end
