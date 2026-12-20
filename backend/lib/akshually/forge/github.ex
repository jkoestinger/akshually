defmodule Akshually.Forge.GitHub do
  @moduledoc """
  The GitHub adapter, for github.com and GitHub Enterprise Server: REST for the Pull Request
  and its files, GraphQL for the review Threads (REST lacks their Resolved state). It maps
  what GitHub answers to the Forge-neutral types of `Akshually.Forge`; nothing of GitHub's
  shapes leaves this module. It is the Rust adapter's reading half, ported.
  """

  @behaviour Akshually.Forge

  alias Akshually.Changeset
  alias Akshually.Changeset.FileDiff
  alias Akshually.Forge.GitHub.Client
  alias Akshually.Forge.GitHub.Publish
  alias Akshually.Forge.Host
  alias Akshually.Forge.Http
  alias Akshually.Forge.PullRequest
  alias Akshually.Forge.RemoteThread
  alias Akshually.Forge.Review

  # GitHub's maximum page size.
  @page 100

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
    with {:ok, ctx} <- Client.context(host),
         {:ok, pull} <-
           Client.get_json(ctx, Client.url(ctx, pr, ["pulls", to_string(pr.number)]), pr) do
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
    with {:ok, ctx} <- Client.context(host),
         url = Client.url(ctx, pr, ["pulls", to_string(pr.number)]),
         {:ok, response} <- Client.send_request(ctx, :get, url, Http.conditional(etag)) do
      updated(ctx, pr, response)
    end
  end

  defp updated(_ctx, _pr, %{status: 304}), do: {:ok, :unchanged}

  defp updated(ctx, pr, response) do
    with {:ok, pull} <-
           Client.decode(ctx, response, {:not_found, "#{pr.host}/#{pr.repo}##{pr.number}"}) do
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
    with {:ok, ctx} <- Client.context(host),
         # `base_sha` is the base branch's tip; GitHub's diff is against the merge-base.
         {:ok, compare} <-
           Client.get_json(
             ctx,
             Client.url(ctx, pr, ["compare", "#{pr.base_sha}...#{pr.head_sha}"]),
             pr
           ),
         {:ok, listed} <- Client.pages(ctx, files_url(ctx, pr), pr) do
      merge_base = get_in(compare, ["merge_base_commit", "sha"])
      {:ok, build_changeset(ctx, pr, listed, merge_base)}
    end
  end

  defp files_url(ctx, pr),
    do: Client.url(ctx, pr, ["pulls", to_string(pr.number), "files"]) <> "?per_page=#{@page}"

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
      Client.url(ctx, pr, ["contents"] ++ String.split(path, "/")) <>
        "?" <> URI.encode_query(ref: sha)

    ctx
    |> Client.send_request(:get, url, [{"accept", "application/vnd.github.raw+json"}])
    |> Http.file_text(path, &Client.failure(ctx, &1, {:not_found, "#{pr.repo}: #{path}"}))
  end

  @impl Akshually.Forge
  def threads(%Host{} = host, %PullRequest{} = pr) do
    with {:ok, ctx} <- Client.context(host) do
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

    with {:ok, data} <- Client.graphql(ctx, threads_query(), variables),
         %{"nodes" => nodes, "pageInfo" => page_info} <-
           get_in(data, ["repository", "pullRequest", "reviewThreads"]) || Client.not_found(pr),
         {:ok, threads} <- complete_comments(ctx, nodes) do
      acc = acc ++ Enum.map(threads, &remote_thread/1)

      case next_cursor(page_info) do
        nil -> {:ok, acc}
        cursor -> thread_pages(ctx, pr, cursor, acc)
      end
    end
  end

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
               Client.graphql(ctx, thread_comments_query(), %{
                 "id" => node["id"],
                 "after" => cursor
               }),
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

  @impl Akshually.Forge
  def viewer(%Host{} = host) do
    with {:ok, ctx} <- Client.context(host),
         {:ok, %{"login" => login}} <-
           Client.get_json(ctx, ctx.api <> "/user", Http.host_pr(host)) do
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
  defdelegate publish(host, pr, review), to: Publish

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
