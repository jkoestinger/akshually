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
  alias Akshually.Forge.Credentials
  alias Akshually.Forge.Host
  alias Akshually.Forge.Http
  alias Akshually.Forge.PullRequest
  alias Akshually.Forge.RemoteThread

  # GitHub's maximum page size.
  @page 100

  # How many requests for file contents may a Window ask at once: none here, a file is read
  # when it comes near the viewport. The most of a file read for its contents is GitHub's own
  # limit for raw contents.
  @max_file 100 * 1024 * 1024

  # The REST API version every request asks for.
  @api_version "2022-11-28"

  @typep context :: %{host: Host.t(), api: String.t(), graphql: String.t(), token: String.t()}

  @doc """
  The Pull Request a `https://HOST/OWNER/REPO/pull/N` page URL names, if `host` serves it;
  anything after the number (`/files`, a fragment) is ignored, so every page of one Pull
  Request names it the same.
  """
  @impl Akshually.Forge
  def recognise(%Host{host: host}, url) do
    with %URI{scheme: scheme, host: name, path: path} = uri when scheme in ["http", "https"] <-
           URI.parse(url),
         true <- is_binary(name) and is_binary(path),
         true <- String.downcase(authority(uri)) == String.downcase(host),
         ["", owner, repo, "pull", number | _] when owner != "" and repo != "" <-
           String.split(path, "/"),
         {number, ""} when number > 0 <- Integer.parse(number) do
      {:ok, %PullRequest{host: host, repo: "#{owner}/#{repo}", number: number}}
    else
      _other -> :error
    end
  end

  # `host` or `host:port`, the way a Host is configured.
  defp authority(%URI{host: host, port: port, scheme: scheme}) do
    if port in [nil, URI.default_port(scheme)], do: host, else: "#{host}:#{port}"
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
         {:ok, response} <- send_request(ctx, :get, url, conditional(etag)) do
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

  defp conditional(nil), do: []
  defp conditional(etag), do: [{"if-none-match", etag}]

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
        file -> read_file!(ctx, pr, file, revisions[side])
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

  defp read_file!(ctx, pr, path, sha) do
    url =
      url(ctx, pr, ["contents"] ++ String.split(path, "/")) <> "?" <> URI.encode_query(ref: sha)

    case send_request(ctx, :get, url, [{"accept", "application/vnd.github.raw+json"}]) do
      {:ok, %{status: status, body: body}}
      when status in 200..299 and byte_size(body) <= @max_file ->
        body

      {:ok, %{status: status}} when status in 200..299 ->
        raise "#{path} is larger than akshually reads (#{div(@max_file, 1024 * 1024)} MB)"

      {:ok, response} ->
        raise Akshually.Forge.error_message(
                failure(ctx, response, {:not_found, "#{pr.repo}: #{path}"})
              )

      {:error, reason} ->
        raise Akshually.Forge.error_message(reason)
    end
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

  # --- requests ---

  @spec context(Host.t()) :: {:ok, context()} | {:error, Akshually.Forge.reason()}
  defp context(%Host{} = host) do
    case Credentials.github_token(host, Credentials.from_env()) do
      {:ok, token} ->
        api = api_base(host)
        {:ok, %{host: host, api: api, graphql: graphql_url(api), token: token}}

      {:error, :none} ->
        {:error, {:no_credentials, host, Credentials.from_env().config}}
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

  defp decode(ctx, %{status: status, body: body}, _missing) when status in 200..299 do
    case Jason.decode(body) do
      {:ok, json} -> {:ok, json}
      {:error, error} -> {:error, {:unexpected, ctx.host, Exception.message(error)}}
    end
  end

  defp decode(ctx, response, missing), do: {:error, failure(ctx, response, missing)}

  defp failure(ctx, %{status: 401}, _missing), do: {:unauthorized, ctx.host, 401}
  defp failure(_ctx, %{status: 404}, missing), do: missing

  defp failure(ctx, %{status: status, body: body}, _missing),
    do: {:api, ctx.host, status, error_message(body)}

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
