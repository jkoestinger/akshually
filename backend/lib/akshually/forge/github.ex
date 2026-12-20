defmodule Akshually.Forge.GitHub do
  @moduledoc """
  The GitHub adapter, for github.com and GitHub Enterprise Server: REST for the Pull Request
  and its files, GraphQL for the review Threads (REST lacks their Resolved state). It maps
  what GitHub answers to the Forge-neutral types of `Akshually.Forge`; nothing of GitHub's
  shapes leaves this module. It is the Rust adapter's reading half, ported.
  """

  @behaviour Akshually.Forge

  require Logger

  alias Akshually.Changeset
  alias Akshually.Changeset.FileDiff
  alias Akshually.Forge.Credentials
  alias Akshually.Forge.Host
  alias Akshually.Forge.Http
  alias Akshually.Forge.PullRequest
  alias Akshually.Forge.RemoteThread
  alias Akshually.Forge.Review

  # GitHub's maximum page size.
  @page 100

  # The REST API version every request asks for.
  @api_version "2022-11-28"

  @typep context :: %{host: Host.t(), api: String.t(), graphql: String.t(), token: String.t()}

  @doc """
  The Pull Request a `https://HOST/OWNER/REPO/pull/N` page URL names, if `host` serves it;
  anything after the number (`/files`, a fragment) is ignored, so every page of one Pull
  Request names it the same.
  """
  @impl Akshually.Forge
  def recognise(%Host{host: host} = github, url) do
    with %URI{path: path} = uri <- URI.parse(url),
         true <- is_binary(path) and Host.serves?(github, uri),
         ["", owner, repo, "pull", number | _] when owner != "" and repo != "" <-
           String.split(path, "/"),
         {number, ""} when number > 0 <- Integer.parse(number) do
      {:ok, %PullRequest{host: host, repo: "#{owner}/#{repo}", number: number}}
    else
      _other -> :error
    end
  end

  @impl Akshually.Forge
  def pull_request(%Host{} = host, %PullRequest{} = pr) do
    with {:ok, ctx} <- context(host),
         {:ok, pull} <- get_json(ctx, url(ctx, pr, ["pulls", to_string(pr.number)]), pr) do
      {:ok, pull_request_from(pr, pull)}
    end
  end

  @doc """
  The Pull Request as the Forge has it now, asked conditionally: `etag` is the one the last
  answer came with, and GitHub answers a 304, which costs no rate limit, while nothing
  changed. The caller keeps the ETag, so the adapter holds no state.
  """
  @impl Akshually.Forge
  def update(%Host{} = host, %PullRequest{} = pr, etag) do
    with {:ok, ctx} <- context(host),
         url = url(ctx, pr, ["pulls", to_string(pr.number)]),
         {:ok, response} <- send_request(ctx, :get, url, Http.conditional(etag)) do
      updated(ctx, pr, response)
    end
  end

  defp updated(_ctx, _pr, %{status: 304}), do: {:ok, :unchanged}

  defp updated(ctx, pr, response) do
    with {:ok, pull} <-
           decode(ctx, response, {:not_found, "#{pr.host}/#{pr.repo}##{pr.number}"}) do
      {:ok, pull_request_from(pr, pull), response.headers["etag"]}
    end
  end

  defp pull_request_from(pr, pull) do
    %{
      pr
      | url: pull["html_url"],
        title: pull["title"],
        author: get_in(pull, ["user", "login"]),
        head_branch: get_in(pull, ["head", "ref"]),
        head_sha: get_in(pull, ["head", "sha"]),
        base_branch: get_in(pull, ["base", "ref"]),
        base_sha: get_in(pull, ["base", "sha"]),
        state: state(pull)
    }
  end

  defp state(%{"merged" => true}), do: :merged
  defp state(%{"merged_at" => at}) when is_binary(at), do: :merged
  defp state(%{"state" => "closed"}), do: :closed
  defp state(_open), do: :open

  @doc """
  The Changeset: each file with the lines of GitHub's own patch, so a Thread's line is the
  line GitHub shows, against the merge-base. A file's text is read from GitHub when it is
  asked for (`Changeset.read`), not before. A file with no patch is shown as binary, which
  GitHub also says of a diff too large to show.
  """
  @impl Akshually.Forge
  def changeset(%Host{} = host, %PullRequest{} = pr) do
    with {:ok, ctx} <- context(host),
         # `base_sha` is the base branch's tip; GitHub's diff is against the merge-base.
         {:ok, compare} <-
           get_json(ctx, url(ctx, pr, ["compare", "#{pr.base_sha}...#{pr.head_sha}"]), pr),
         {:ok, listed} <- pages(ctx, files_url(ctx, pr), pr) do
      merge_base = get_in(compare, ["merge_base_commit", "sha"])
      {:ok, build_changeset(ctx, pr, listed, merge_base)}
    end
  end

  defp files_url(ctx, pr),
    do: url(ctx, pr, ["pulls", to_string(pr.number), "files"]) <> "?per_page=#{@page}"

  defp build_changeset(ctx, pr, listed, merge_base) do
    files = listed |> Enum.map(&file_diff/1) |> Enum.sort_by(& &1.path)
    # Where a file's text is on each side: a renamed file's old side is at its old path.
    paths = Map.new(listed, &{&1["filename"], sides(&1)})

    revisions = %{old: merge_base, new: pr.head_sha}

    read = fn side, path ->
      case paths[path][side] do
        nil -> ""
        file -> read_file(ctx, pr, file, revisions[side])
      end
    end

    Changeset.mark_generated(%Changeset{files: files, base: merge_base, read: read})
  end

  defp sides(%{"filename" => path, "status" => status} = file) do
    case status do
      status when status in ["added", "copied"] -> %{old: nil, new: path}
      "removed" -> %{old: path, new: nil}
      "renamed" -> %{old: file["previous_filename"] || path, new: path}
      _modified -> %{old: path, new: path}
    end
  end

  defp file_diff(%{"filename" => path, "status" => status} = file) do
    patch = file["patch"]

    %FileDiff{
      path: path,
      status: status(status),
      binary?: is_nil(patch) and not unchanged?(file),
      lines: if(patch, do: Changeset.parse_patch(patch), else: [])
    }
  end

  defp status(status) when status in ["added", "copied"], do: :added
  defp status("removed"), do: :deleted
  defp status(_modified), do: :modified

  # A rename with no edit has no patch, and no lines to show: not a binary file.
  defp unchanged?(file), do: file["status"] == "renamed" and file["changes"] in [0, nil]

  # The text of a file, or `{:error, message}` the reader of a Changeset passes on.
  defp read_file(ctx, pr, path, sha) do
    url =
      url(ctx, pr, ["contents"] ++ String.split(path, "/")) <> "?" <> URI.encode_query(ref: sha)

    ctx
    |> send_request(:get, url, [{"accept", "application/vnd.github.raw+json"}])
    |> Http.file_text(path, &failure(ctx, &1, {:not_found, "#{pr.repo}: #{path}"}))
  end

  @impl Akshually.Forge
  def threads(%Host{} = host, %PullRequest{} = pr) do
    with {:ok, ctx} <- context(host) do
      thread_pages(ctx, pr, nil, [])
    end
  end

  defp thread_pages(ctx, pr, after_cursor, acc) do
    [owner, repo] = String.split(pr.repo, "/", parts: 2)

    variables = %{
      "owner" => owner,
      "repo" => repo,
      "number" => pr.number,
      "after" => after_cursor
    }

    with {:ok, data} <- graphql(ctx, threads_query(), variables),
         %{"nodes" => nodes, "pageInfo" => page_info} <-
           get_in(data, ["repository", "pullRequest", "reviewThreads"]) || not_found(pr),
         {:ok, threads} <- complete_comments(ctx, nodes) do
      acc = acc ++ Enum.map(threads, &remote_thread/1)

      case next_cursor(page_info) do
        nil -> {:ok, acc}
        cursor -> thread_pages(ctx, pr, cursor, acc)
      end
    end
  end

  defp not_found(pr), do: {:error, {:not_found, "#{pr.host}/#{pr.repo}##{pr.number}"}}

  # A Thread with more Comments than the page held has the rest asked for.
  defp complete_comments(ctx, nodes) do
    Enum.reduce_while(nodes, {:ok, []}, fn node, {:ok, done} ->
      case rest_of_comments(ctx, node, node["comments"]) do
        {:ok, comments} -> {:cont, {:ok, done ++ [%{node | "comments" => comments}]}}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
  end

  defp rest_of_comments(ctx, node, %{"nodes" => comments, "pageInfo" => page_info} = page) do
    case next_cursor(page_info) do
      nil ->
        {:ok, page}

      cursor ->
        with {:ok, data} <-
               graphql(ctx, thread_comments_query(), %{"id" => node["id"], "after" => cursor}),
             %{"comments" => more} <-
               data["node"] ||
                 {:error,
                  {:unexpected, ctx.host, "a Thread vanished while its Comments were fetched"}} do
          rest_of_comments(ctx, node, %{
            "nodes" => comments ++ more["nodes"],
            "pageInfo" => more["pageInfo"]
          })
        end
    end
  end

  defp next_cursor(%{"hasNextPage" => true, "endCursor" => cursor}), do: cursor
  defp next_cursor(_last_page), do: nil

  defp remote_thread(node) do
    # `line` is gone once outdated; the original lines are where it was written.
    {first, last} =
      case node["line"] do
        nil -> {node["originalStartLine"], node["originalLine"]}
        line -> {node["startLine"], line}
      end

    comments = node["comments"]["nodes"]

    base = %RemoteThread{
      id: node["id"],
      path: node["path"],
      outdated: node["isOutdated"],
      resolved_by: if(node["isResolved"], do: login(node["resolvedBy"])),
      diff_hunk: comments |> List.first(%{}) |> Map.get("diffHunk", ""),
      comments:
        Enum.map(comments, &%RemoteThread.Comment{author: login(&1["author"]), body: &1["body"]})
    }

    if node["subjectType"] == "FILE" or is_nil(last) do
      %{base | kind: :file}
    else
      side = if node["diffSide"] == "LEFT", do: :old, else: :new
      %{base | kind: :lines, side: side, start_line: first || last, end_line: last}
    end
  end

  # GitHub shows a deleted account as "ghost".
  defp login(%{"login" => login}), do: login
  defp login(_deleted), do: "ghost"

  @pull_request_id_query """
  query($owner: String!, $repo: String!, $number: Int!) {
    repository(owner: $owner, name: $repo) { pullRequest(number: $number) { id headRefOid } }
  }
  """

  @start_review """
  mutation($input: AddPullRequestReviewInput!) {
    addPullRequestReview(input: $input) { pullRequestReview { id } }
  }
  """

  @add_thread """
  mutation($input: AddPullRequestReviewThreadInput!) {
    addPullRequestReviewThread(input: $input) { thread { id } }
  }
  """

  @add_reply """
  mutation($input: AddPullRequestReviewThreadReplyInput!) {
    addPullRequestReviewThreadReply(input: $input) { comment { id } }
  }
  """

  @submit_review """
  mutation($input: SubmitPullRequestReviewInput!) {
    submitPullRequestReview(input: $input) { pullRequestReview { url } }
  }
  """

  @review_state_query """
  query($id: ID!) {
    node(id: $id) { ... on PullRequestReview { state url } }
  }
  """

  @delete_review """
  mutation($input: DeletePullRequestReviewInput!) {
    deletePullRequestReview(input: $input) { pullRequestReview { id } }
  }
  """

  @resolve_thread """
  mutation($input: ResolveReviewThreadInput!) {
    resolveReviewThread(input: $input) { thread { id } }
  }
  """

  @unresolve_thread """
  mutation($input: UnresolveReviewThreadInput!) {
    unresolveReviewThread(input: $input) { thread { id } }
  }
  """

  # --- Publish ---

  @impl Akshually.Forge
  def viewer(%Host{} = host) do
    with {:ok, ctx} <- context(host),
         {:ok, %{"login" => login}} <- get_json(ctx, ctx.api <> "/user", Http.host_pr(host)) do
      {:ok, login}
    else
      {:ok, _other} -> {:error, {:unexpected, host, "GitHub answered no login"}}
      {:error, _reason} = error -> error
    end
  end

  # GitHub refuses authors approving or requesting changes on their own Pull Request.
  @impl Akshually.Forge
  def verdicts(_host, _pr, true), do: {:ok, [:feedback]}
  def verdicts(_host, _pr, false), do: {:ok, Review.verdicts()}

  @doc """
  A pending review with each new Thread and reply in it, which the Verdict then submits. A
  Pull Request pushed to since `pr` was fetched is refused first (`{:moved, name}`), and a
  failure on the way deletes the pending review, so nothing is half-published.
  """
  @impl Akshually.Forge
  def publish(%Host{} = host, %PullRequest{} = pr, %Review{} = review) do
    with {:ok, ctx} <- context(host),
         {:ok, pr_id} <- pull_request_id(ctx, pr),
         {:ok, review_id} <- start_review(ctx, pr_id, pr) do
      case fill_and_submit(ctx, review_id, review) do
        {:ok, url} -> {:ok, url}
        {:error, reason, done} -> undo(ctx, review_id, reason, done)
      end
    end
  end

  # What the Threads and replies and then the Verdict do, with the Resolved changes made on
  # the way (`{thread, resolved?}`) when it fails, to be undone.
  defp fill_and_submit(ctx, review_id, review) do
    with :ok <- fill(ctx, review_id, review) |> no_changes_yet(),
         {:ok, done} <- set_resolved(ctx, review) do
      case submit(ctx, review_id, review) do
        {:ok, url} -> {:ok, url}
        {:error, reason} -> {:error, reason, done}
      end
    end
  end

  defp no_changes_yet(:ok), do: :ok
  defp no_changes_yet({:error, reason}), do: {:error, reason, []}

  # Each Thread to resolve, then each to reopen; stops at the first that fails.
  defp set_resolved(ctx, review) do
    changes = Enum.map(review.resolve, &{&1, true}) ++ Enum.map(review.reopen, &{&1, false})

    Enum.reduce_while(changes, {:ok, []}, fn {thread, resolved?}, {:ok, done} ->
      case set_resolved(ctx, thread, resolved?) do
        :ok -> {:cont, {:ok, [{thread, resolved?} | done]}}
        {:error, reason} -> {:halt, {:error, reason, done}}
      end
    end)
  end

  defp set_resolved(ctx, thread, resolved?) do
    {mutation, field} =
      if resolved?,
        do: {@resolve_thread, "resolveReviewThread"},
        else: {@unresolve_thread, "unresolveReviewThread"}

    with {:ok, data} <- graphql(ctx, mutation, %{"input" => %{"threadId" => thread}}),
         {:ok, _id} <- string_at(ctx, data, [field, "thread", "id"]) do
      :ok
    end
  end

  # The submit may have gone through with its answer lost: deleting would take back a review
  # that went out, and undoing the Resolved changes would undo what it sent. Ask; only a
  # review still pending failed, and is deleted with the Resolved changes made taken back
  # (best effort: the error that stopped Publish is the one to report).
  defp undo(ctx, review_id, reason, done) do
    case Akshually.Forge.may_have_gone_through?(reason) && submitted_url(ctx, review_id) do
      {:ok, url} ->
        {:ok, url}

      _failed ->
        Enum.each(done, &take_back(ctx, &1))

        with {:error, failed} <-
               graphql(ctx, @delete_review, %{"input" => %{"pullRequestReviewId" => review_id}}) do
          Logger.warning(
            "can't delete the pending review #{review_id}: #{Akshually.Forge.error_message(failed)}"
          )
        end

        {:error, reason}
    end
  end

  defp take_back(ctx, {thread, resolved?}) do
    with {:error, failed} <- set_resolved(ctx, thread, not resolved?) do
      Logger.warning(
        "can't take back the Resolved change of #{thread}: #{Akshually.Forge.error_message(failed)}"
      )
    end
  end

  defp pull_request_id(ctx, pr) do
    [owner, repo] = String.split(pr.repo, "/", parts: 2)
    variables = %{"owner" => owner, "repo" => repo, "number" => pr.number}

    with {:ok, data} <- graphql(ctx, @pull_request_id_query, variables),
         %{"id" => id, "headRefOid" => head} <- get_in(data, ["repository", "pullRequest"]) do
      # GitHub would take the review against the old head, its Threads on lines that moved:
      # refuse, so the human reloads first.
      if head == pr.head_sha, do: {:ok, id}, else: {:error, {:moved, Http.pr_name(pr, "#")}}
    else
      {:error, _reason} = error -> error
      _missing -> {:error, {:not_found, Http.pr_name(pr, "#")}}
    end
  end

  defp start_review(ctx, pr_id, pr) do
    input = %{"pullRequestId" => pr_id, "commitOID" => pr.head_sha}

    with {:ok, data} <- graphql(ctx, @start_review, %{"input" => input}) do
      string_at(ctx, data, ["addPullRequestReview", "pullRequestReview", "id"])
    end
  end

  # Each new Thread, then each reply, into the pending review.
  defp fill(ctx, review_id, review) do
    threads = Enum.map(review.comments, &{@add_thread, &1})
    replies = Enum.map(review.replies, &{@add_reply, &1})

    Enum.reduce_while(threads ++ replies, :ok, fn {mutation, item}, :ok ->
      {input, path} = fill_input(mutation, review_id, item)

      with {:ok, data} <- graphql(ctx, mutation, %{"input" => input}),
           {:ok, _id} <- string_at(ctx, data, path) do
        {:cont, :ok}
      else
        {:error, _reason} = error -> {:halt, error}
      end
    end)
  end

  defp fill_input(@add_thread, review_id, %Review.Comment{} = comment) do
    base =
      case comment.anchor do
        %{kind: :lines, path: path, side: side, start: first, end: last} ->
          side = if side == :old, do: "LEFT", else: "RIGHT"
          lines = %{"path" => path, "subjectType" => "LINE", "line" => last, "side" => side}

          if first < last,
            do: Map.merge(lines, %{"startLine" => first, "startSide" => side}),
            else: lines

        %{kind: :file, path: path} ->
          %{"path" => path, "subjectType" => "FILE"}
      end

    body =
      case comment.suggestion do
        nil -> comment.body
        code -> Review.with_suggestion(comment.body, "suggestion", code)
      end

    input = Map.merge(base, %{"pullRequestReviewId" => review_id, "body" => body})
    {input, ["addPullRequestReviewThread", "thread", "id"]}
  end

  defp fill_input(@add_reply, review_id, %Review.Reply{} = reply) do
    input = %{
      "pullRequestReviewId" => review_id,
      "pullRequestReviewThreadId" => reply.thread,
      "body" => reply.body
    }

    {input, ["addPullRequestReviewThreadReply", "comment", "id"]}
  end

  defp submit(ctx, review_id, review) do
    # akshually's feedback is GitHub's "Comment".
    event =
      case review.verdict do
        :approve -> "APPROVE"
        :request_changes -> "REQUEST_CHANGES"
        :feedback -> "COMMENT"
      end

    input = %{"pullRequestReviewId" => review_id, "event" => event, "body" => review.body}

    with {:ok, data} <- graphql(ctx, @submit_review, %{"input" => input}) do
      string_at(ctx, data, ["submitPullRequestReview", "pullRequestReview", "url"])
    end
  end

  # The web page of the review if it was submitted; `nil` while it is pending or unknown.
  defp submitted_url(ctx, review_id) do
    with {:ok, data} <- graphql(ctx, @review_state_query, %{"id" => review_id}),
         %{"state" => state, "url" => url} when state != "PENDING" and is_binary(url) <-
           data["node"] do
      {:ok, url}
    else
      _pending_or_unknown -> nil
    end
  end

  defp string_at(ctx, data, path) do
    case get_in(data, path) do
      value when is_binary(value) -> {:ok, value}
      _missing -> {:error, {:unexpected, ctx.host, "GraphQL answered no #{Enum.join(path, "/")}"}}
    end
  end

  # --- requests ---

  @spec context(Host.t()) :: {:ok, context()} | {:error, Akshually.Forge.reason()}
  defp context(%Host{} = host) do
    sources = Credentials.from_env()

    case Credentials.github_token(host, sources) do
      {:ok, token} ->
        api = api_base(host)
        {:ok, %{host: host, api: api, graphql: graphql_url(api), token: token}}

      {:error, :cli_not_found} ->
        {:error, {:cli_not_found, host, sources.config}}

      {:error, :none} ->
        {:error, {:no_credentials, host, sources.config}}
    end
  end

  # github.com's API is `https://api.github.com`, an Enterprise host's `https://HOST/api/v3`.
  defp api_base(%Host{api_base: base}) when is_binary(base), do: String.trim_trailing(base, "/")

  defp api_base(%Host{host: host}) do
    if String.downcase(host) == "github.com",
      do: "https://api.github.com",
      else: "https://#{host}/api/v3"
  end

  defp graphql_url(api) do
    case String.replace_suffix(api, "/api/v3", "") do
      ^api -> api <> "/graphql"
      root -> root <> "/api/graphql"
    end
  end

  defp url(ctx, pr, segments) do
    path =
      (["repos" | String.split(pr.repo, "/")] ++ segments)
      |> Enum.map_join("/", &URI.encode(&1, fn char -> URI.char_unreserved?(char) end))

    ctx.api <> "/" <> path
  end

  defp send_request(ctx, method, url, headers, json \\ nil) do
    headers =
      [
        {"authorization", "Bearer " <> ctx.token},
        {"accept", "application/vnd.github+json"},
        {"x-github-api-version", @api_version}
      ]
      |> Map.new()
      |> Map.merge(Map.new(headers))
      |> Map.to_list()

    Http.request(ctx.host, method, url, headers, json)
  end

  defp get_json(ctx, url, pr) do
    with {:ok, response} <- send_request(ctx, :get, url, []) do
      decode(ctx, response, {:not_found, "#{pr.host}/#{pr.repo}##{pr.number}"})
    end
  end

  # Every page of the list at `url`, following its `Link` headers.
  defp pages(ctx, url, pr, acc \\ []) do
    # The token is only ever sent to this host's API.
    with :ok <- on_api(ctx, url),
         {:ok, response} <- send_request(ctx, :get, url, []),
         {:ok, page} when is_list(page) <-
           decode(ctx, response, {:not_found, "#{pr.host}/#{pr.repo}##{pr.number}"}) do
      case next_page(response.headers["link"]) do
        nil -> {:ok, acc ++ page}
        next -> pages(ctx, next, pr, acc ++ page)
      end
    else
      {:ok, _not_a_list} -> {:error, {:unexpected, ctx.host, "a page that is not a list"}}
      {:error, _reason} = error -> error
    end
  end

  defp on_api(ctx, url) do
    if String.starts_with?(url, ctx.api <> "/"),
      do: :ok,
      else: {:error, {:unexpected, ctx.host, "a page link leads off the API: #{url}"}}
  end

  defp next_page(nil), do: nil

  defp next_page(link) do
    link
    |> String.split(",")
    |> Enum.find_value(fn part ->
      with [target, params] <- String.split(part, ";", parts: 2),
           true <- params |> String.split(";") |> Enum.any?(&(String.trim(&1) == ~s(rel="next"))) do
        target |> String.trim() |> String.trim("<") |> String.trim(">")
      else
        _other -> nil
      end
    end)
  end

  defp graphql(ctx, query, variables) do
    with {:ok, response} <-
           send_request(ctx, :post, ctx.graphql, [], %{"query" => query, "variables" => variables}),
         {:ok, answer} <- decode(ctx, response, {:not_found, ctx.host.host}) do
      case answer do
        %{"errors" => [%{"message" => message} | _]} -> {:error, {:api, ctx.host, 200, message}}
        %{"data" => data} when is_map(data) -> {:ok, data}
        _other -> {:error, {:unexpected, ctx.host, "GraphQL answered no data"}}
      end
    end
  end

  defp decode(ctx, response, missing),
    do: Http.decode(ctx.host, response, missing, &error_message/1)

  defp failure(ctx, response, missing),
    do: Http.failure(ctx.host, response, missing, &error_message/1)

  defp error_message(body) do
    case Jason.decode(body) do
      {:ok, %{"message" => message}} -> message
      _other -> body
    end
  end

  # What a Thread's Comments page holds, in the selection of both queries.
  @comments_page "pageInfo { hasNextPage endCursor } nodes { body author { login } diffHunk }"

  @threads_query """
  query($owner: String!, $repo: String!, $number: Int!, $after: String) {
    repository(owner: $owner, name: $repo) {
      pullRequest(number: $number) {
        reviewThreads(first: 100, after: $after) {
          pageInfo { hasNextPage endCursor }
          nodes {
            id isResolved resolvedBy { login } isOutdated path subjectType
            line originalLine startLine originalStartLine diffSide
            comments(first: 100) { #{@comments_page} }
          }
        }
      }
    }
  }
  """

  # The rest of a Thread's Comments, for a Thread with more than the Threads' page loads.
  @thread_comments_query """
  query($id: ID!, $after: String) {
    node(id: $id) {
      ... on PullRequestReviewThread {
        comments(first: 100, after: $after) { #{@comments_page} }
      }
    }
  }
  """

  defp threads_query, do: @threads_query
  defp thread_comments_query, do: @thread_comments_query
end
