defmodule Akshually.Reviewing.PullRequests do
  @moduledoc """
  Pull Request Session orchestration: opening, reloading, polling, naming, reading remote
  Threads, and mapping a Session to its Forge `PullRequest`. `Akshually.Reviewing` delegates
  here.
  """

  alias Akshually.Forge
  alias Akshually.Forge.PullRequest
  alias Akshually.Reviewing
  alias Akshually.Reviewing.Session

  @doc """
  Opens a Session on the Pull Request at `url`, or returns the one already open on it. Blocks
  on the Forge.
  """
  @spec open_pull_request(String.t(), keyword()) :: {:ok, Session.t()} | {:error, String.t()}
  def open_pull_request(url, opts \\ []) do
    with {:ok, {host, place}} <- Forge.locate(url) do
      case open_on(host, place, opts[:agent]) do
        {:ok, session} -> {:ok, session}
        {:error, reason} -> {:error, forge_message(reason)}
      end
    end
  end

  @doc """
  Opens or returns the Pull Request Session at `url` with the agent joined as co-Reviewer.
  Blocks on the Forge.
  """
  @spec open_co_review(String.t()) :: {:ok, Session.t()} | {:error, String.t() | Exception.t()}
  def open_co_review(url) do
    case open_pull_request(url, agent: :co_reviewer) do
      # An ended one is kept for the agent to be told how: it joins nothing.
      {:ok, %Session{ending: nil} = session} -> Reviewing.join(session, :co_reviewer)
      other -> other
    end
  end

  @doc """
  Repins the Review of a Pull Request `session` to the head the Forge has now and reanchors
  its Threads; restores the previous pin if reanchoring fails. Blocks on the Forge.
  """
  @spec reload_pull_request(Session.t(), :human | :agent) :: :ok | {:error, String.t()}
  def reload_pull_request(%Session{source: :pull_request} = session, by) do
    with {:ok, host, pinned} <- forge_pull_request(session),
         {:ok, now} <- Forge.pull_request(host, pinned),
         :ok <- repin(session, now) do
      with {:error, _reason} = error <- Reviewing.reanchor(session, by) do
        # The Threads couldn't follow: the Session is left as it was, pinned where it was.
        :ok = repin(session, pinned)
        error
      end
    else
      {:error, reason} -> {:error, forge_message(reason)}
    end
  end

  @doc """
  Polls the Forge conditionally with `etag` for whether the Pull Request of `session` was
  pushed to, merged, or closed since it was pinned. Blocks on the Forge.
  """
  @spec check_pull_request(Session.t(), String.t() | nil) ::
          {:ok, :unchanged}
          | {:ok, %{pushed?: boolean(), state: :open | :merged | :closed}, String.t() | nil}
          | {:error, String.t()}
  def check_pull_request(%Session{source: :pull_request} = session, etag) do
    with {:ok, host, pinned} <- forge_pull_request(session),
         {:ok, now, etag} <- Forge.update(host, pinned, etag) do
      {:ok, %{pushed?: now.head_sha != pinned.head_sha, state: now.state}, etag}
    else
      {:ok, :unchanged} -> {:ok, :unchanged}
      {:error, reason} -> {:error, forge_message(reason)}
    end
  end

  @doc """
  Formats the display name of `session`: its branch for local work, or `owner/repo #N` /
  `group/project !N` for a Pull Request.
  """
  @spec name(Session.t()) :: String.t()
  def name(%Session{source: :pull_request, repo: repo, number: number, url: url}) do
    mark = if String.contains?(url || "", "/-/merge_requests/"), do: "!", else: "#"
    "#{repo} #{mark}#{number}"
  end

  def name(%Session{branch: branch}), do: branch

  @doc """
  Fetches the Threads already on the Pull Request of `session` from its Forge, or `{:ok, []}`
  for a local Session. Blocks on the Forge.
  """
  @spec remote_threads(Session.t()) :: {:ok, [Forge.RemoteThread.t()]} | {:error, String.t()}
  def remote_threads(%Session{source: :pull_request} = session) do
    with {:ok, host, pr} <- forge_pull_request(session),
         {:ok, threads} <- Forge.threads(host, pr) do
      {:ok, threads}
    else
      {:error, reason} -> {:error, forge_message(reason)}
    end
  end

  def remote_threads(%Session{}), do: {:ok, []}

  @doc """
  Returns the Verdict and Forge URL a Published `session` was published with, or `nil` when
  it was not Published.
  """
  @spec publication(Session.t()) :: %{verdict: Forge.Review.verdict(), url: String.t()} | nil
  def publication(%Session{ending: :published} = session) do
    [review | _] = Reviewing.reviews(session)
    %{verdict: review.verdict, url: review.published_url}
  end

  def publication(%Session{}), do: nil

  @doc "Resolves the Forge `Host` and pinned `PullRequest` struct for `session`."
  @spec forge_pull_request(Session.t()) ::
          {:ok, Forge.Host.t(), PullRequest.t()} | {:error, term()}
  def forge_pull_request(session) do
    [review | _] = Reviewing.reviews(session)

    with {:ok, host} <- Forge.host(session.forge_host) do
      {:ok, host,
       %PullRequest{
         host: session.forge_host,
         repo: session.repo,
         number: session.number,
         url: session.url,
         title: session.title,
         head_branch: session.branch,
         head_sha: review.head_sha,
         base_sha: review.base_sha
       }}
    end
  end

  @doc "Formats a Forge reason tuple or Ash exception into a user-facing error message."
  @spec forge_message(term()) :: String.t()
  def forge_message(reason) when is_tuple(reason), do: Forge.error_message(reason)
  def forge_message(error), do: Reviewing.message(error)

  # One call at a time per Pull Request: two at once would both find no Session and open two.
  defp open_on(host, place, agent) do
    lock = {{Reviewing, :open, String.downcase(host.host), place.number}, self()}
    :global.trans(lock, fn -> find_or_open(host, place, agent) end, [node()], :infinity)
  end

  defp find_or_open(host, place, agent) do
    hostname = String.downcase(host.host)

    found =
      hostname
      |> Reviewing.pull_request_sessions!(place.number)
      |> Enum.filter(&(String.downcase(&1.repo) == String.downcase(place.repo)))
      |> Enum.reject(&released?(&1, agent))

    case List.first(found) do
      %Session{} = session ->
        {:ok, session}

      nil ->
        # The network comes before the transaction: SQLite has one writer.
        with {:ok, pr} <- Forge.pull_request(host, place) do
          Reviewing.create_pull_request_session(%{
            repo: pr.repo,
            branch: pr.head_branch || "",
            title: pr.title,
            forge_host: hostname,
            number: pr.number,
            url: pr.url,
            head_sha: pr.head_sha,
            base_sha: pr.base_sha,
            agent: agent
          })
        end
    end
  end

  # An agent opening a Session is not told how an ended one nobody was in ended: that one is let go.
  defp released?(%Session{ending: ending, agent: nil} = session, agent)
       when not is_nil(ending) and not is_nil(agent) do
    session |> Ash.Changeset.for_update(:release) |> Ash.update!()
    true
  end

  defp released?(_session, _agent), do: false

  defp repin(session, pr) do
    [review | _] = Reviewing.reviews(session)

    review
    |> Ash.Changeset.for_update(:repin, %{head_sha: pr.head_sha, base_sha: pr.base_sha})
    |> Ash.update!()

    :ok
  end
end
