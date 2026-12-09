defmodule Akshually.Reviewing.Publish do
  @moduledoc """
  The human's Publish of a Pull Request Session: what it would do (the plan the Publish
  dialog shows) and doing it, as one review sent to the Forge and recorded on the Session.

  `Akshually.Reviewing` delegates here. The rules about which Drafts go out are the pure ones
  of `Akshually.Reviewing.Publishing`.
  """

  require Logger

  alias Akshually.Forge
  alias Akshually.Reviewing
  alias Akshually.Reviewing.Publishing
  alias Akshually.Reviewing.Session

  @doc """
  What Publish would do on the Pull Request of `session` now, for the Publish dialog: where
  the review goes, the Verdicts the Forge takes, and the Drafts sent and left out. Blocks on
  the Forge, which says who the human is and who wrote the Pull Request.
  """
  @spec plan(Session.t()) :: {:ok, Publishing.Plan.t()} | {:error, String.t()}
  def plan(%Session{id: id}) do
    session = Ash.get!(Session, id)

    with :ok <- publishable(session),
         {:ok, host, pr, own?} <- context(session),
         {:ok, verdicts} <- forge_call(Forge.verdicts(host, pr, own?)) do
      plan(session, host, pr, own?, verdicts)
    end
  end

  defp plan(session, host, pr, own?, verdicts) do
    threads = Reviewing.threads(session)

    with {:ok, on_forge} <- forge_thread_ids(threads, host, pr) do
      %{kept: kept, discarded: discarded} = Publishing.sort(threads, on_forge)
      %{resolve: resolve, reopen: reopen} = Publishing.resolutions(threads, on_forge)

      {:ok,
       %Publishing.Plan{
         host: host.host,
         reference: Reviewing.name(session),
         own?: own?,
         verdicts: verdicts,
         kept: kept,
         discarded: discarded,
         resolve: resolve,
         reopen: reopen
       }}
    end
  end

  # The Forge's Threads the human replied in may be gone since (deleted, or a force-push):
  # asked only when there are replies, so a review of new Threads asks nothing more.
  defp forge_thread_ids(threads, host, pr) do
    if Enum.any?(threads, &is_binary(&1.forge_id)) do
      with {:ok, remote} <- forge_call(Forge.threads(host, pr)),
           do: {:ok, Map.new(remote, &{&1.id, &1.resolved_by != nil})}
    else
      {:ok, :all}
    end
  end

  @doc """
  The human Publishes the Drafts that are kept (`plan/1`) and the `summary` (markdown, may be
  empty) with `verdict` to the Pull Request of `session`, as one review. The Session then
  ends as Published, its Review has the Verdict, and the Drafts sent are Published Comments
  that take no more edits.

  Errors, saying why and changing nothing, when the Session is local work or has ended, a
  Publish of it is under way, the Forge doesn't take the Verdict (your own Pull Request takes
  feedback only), the review is empty and not an approval, or the Forge refuses it: new
  commits on the Pull Request, say. Blocks on the Forge, outside any transaction.
  """
  @spec run(Session.t(), Forge.Review.verdict(), String.t()) ::
          {:ok, Session.t()} | {:error, String.t()}
  def run(%Session{id: id}, verdict, summary) do
    # Held for the Forge's whole answer: the Window's double click, or two Windows.
    result =
      :global.trans(
        {{Reviewing, id}, self()},
        fn -> do_publish(id, verdict, summary) end,
        [node()],
        0
      )

    if result == :aborted, do: {:error, "this Session is being published"}, else: result
  end

  defp do_publish(id, verdict, summary) do
    session = Ash.get!(Session, id)

    with :ok <- publishable(session),
         {:ok, host, pr, own?} <- context(session),
         {:ok, offered} <- forge_call(Forge.verdicts(host, pr, own?)),
         :ok <- offered?(offered, verdict),
         {:ok, %{kept: kept} = plan} <- plan(session, host, pr, own?, offered),
         review = Publishing.review(verdict, summary, plan.kept, plan),
         :ok <- not_empty(review),
         {:ok, url} <- forge_call(Forge.publish(host, pr, review)) do
      record(session, verdict, url, kept)
    end
  end

  defp record(session, verdict, url, kept) do
    ids = for {_thread, comments} <- kept, comment <- comments, do: comment.id
    clear_resolutions(session)

    session
    |> Ash.Changeset.for_update(:publish, %{verdict: verdict, url: url, comment_ids: ids})
    |> Ash.update()
    |> case do
      {:ok, session} ->
        {:ok, session}

      # The Forge has the review: failing here would make a retry send it twice, so the
      # failure is logged with the review's page and the Publish counts as done.
      {:error, error} ->
        Logger.error("published to #{url} but can't record it: #{Reviewing.message(error)}")
        {:ok, session}
    end
  end

  # What the human asked of the Forge's Threads is sent, or moot by now: not asked again.
  defp clear_resolutions(session) do
    for %{forge_resolution: asked} = thread when asked != nil <- Reviewing.threads(session) do
      thread
      |> Ash.Changeset.for_update(:ask_forge_resolution, %{resolution: nil})
      |> Ash.update!()
    end
  end

  # The Session's own `publish` action decides, and words why not: asked before the Forge is,
  # with placeholders for what only the Forge's answer can fill in.
  defp publishable(session) do
    changeset = Ash.Changeset.for_update(session, :publish, %{verdict: :approve, url: "-"})

    case changeset.errors do
      [] -> :ok
      [first | _] -> {:error, first.message}
    end
  end

  defp offered?(offered, verdict) do
    if verdict in offered,
      do: :ok,
      else: {:error, "the Forge doesn't accept the Verdict #{verdict_name(verdict)} here"}
  end

  defp verdict_name(verdict), do: verdict |> Atom.to_string() |> String.replace("_", " ")

  defp not_empty(%Forge.Review{verdict: :approve}), do: :ok

  defp not_empty(review) do
    if Publishing.empty?(review),
      do: {:error, "only an approval can be published without a summary or a Comment"},
      else: :ok
  end

  # The host, the Pull Request as the Session pinned it (with its author, as the Forge has it
  # now) and whether the human wrote it.
  defp context(session) do
    with {:ok, host, pinned} <- Reviewing.forge_pull_request(session),
         {:ok, now} <- forge_call(Forge.pull_request(host, pinned)),
         {:ok, viewer} <- forge_call(Forge.viewer(host)) do
      own? = String.downcase(viewer) == String.downcase(now.author || "")
      {:ok, host, %{pinned | author: now.author}, own?}
    end
  end

  defp forge_call({:error, reason}) when is_tuple(reason),
    do: {:error, Reviewing.forge_message(reason)}

  defp forge_call({:error, message}) when is_binary(message), do: {:error, message}
  defp forge_call(ok), do: ok
end
