defmodule Akshually.Forge.Http do
  @moduledoc """
  Shared authenticated HTTP client for Forge adapters, built on Erlang's `:httpc` so no
  package is added for a handful of requests. Owns credential-to-context resolution, header
  merging, JSON and mutating requests, conditional 304 ETag fetches, list pagination, and
  raw file downloads.

  Redirects are never followed, so a token is only ever sent to the URL the adapter built;
  HTTPS is verified against the system's certificate store.
  """

  alias Akshually.Forge
  alias Akshually.Forge.Credentials
  alias Akshually.Forge.Host
  alias Akshually.Forge.PullRequest

  @typedoc "An HTTP method supported by Forge adapters."
  @type method :: :get | :post | :put | :delete

  @typedoc "An HTTP header name-value pair."
  @type header :: {String.t(), String.t()}

  @typedoc "An answer: its status, its headers (names in lower case) and its body."
  @type response :: %{status: pos_integer(), headers: %{String.t() => String.t()}, body: binary()}

  @typedoc "Authenticated HTTP request context for one Forge `Host`."
  @type context :: %{
          host: Host.t(),
          api: String.t(),
          default_headers: [header()],
          pr_mark: String.t(),
          error_message: (binary() -> String.t())
        }

  @typedoc "Pagination continuation returned by a Forge's next-page callback."
  @type next_page :: {:next, String.t()} | :done | {:error, Forge.reason()}

  # A request may download a whole file's contents, so the wait is generous, as in the Rust app.
  @timeout 120_000
  @connect_timeout 15_000

  # The most bytes of a file read for its contents.
  @max_file 100 * 1024 * 1024

  @user_agent "akshually/" <> to_string(Mix.Project.config()[:version])

  @doc """
  Builds an authenticated HTTP request context for `host` from `Akshually.Forge.Credentials`.

  Options:
  - `:token` — `(Host.t(), Credentials.sources() -> {:ok, String.t()} | {:error, :none | :cli_not_found})`
  - `:default_api` — fallback API base URL when `host.api_base` is `nil`
  - `:headers` — Forge-specific default headers (combined with Bearer authorization)
  - `:pr_mark` — Pull Request separator for error names (`"#"` or `"!"`)
  - `:error_message` — `(binary() -> String.t())` extracting an error message from a response body
  """
  @spec context(Host.t(), keyword()) :: {:ok, context()} | {:error, Forge.reason()}
  def context(%Host{} = host, opts) do
    sources = Credentials.from_env()
    token_fun = Keyword.fetch!(opts, :token)

    case token_fun.(host, sources) do
      {:ok, token} ->
        # Every token goes as a Bearer token: CLI OAuth tokens need one, and personal access
        # tokens work either way.
        headers = [{"authorization", "Bearer " <> token} | Keyword.get(opts, :headers, [])]

        {:ok,
         %{
           host: host,
           api: api_base(host, Keyword.fetch!(opts, :default_api)),
           default_headers: headers,
           pr_mark: Keyword.fetch!(opts, :pr_mark),
           error_message: Keyword.fetch!(opts, :error_message)
         }}

      {:error, :cli_not_found} ->
        {:error, {:cli_not_found, host, sources.config}}

      {:error, :none} ->
        {:error, {:no_credentials, host, sources.config}}
    end
  end

  @doc """
  Sends an authenticated `method` request to `url` with `ctx.default_headers` merged with
  `headers` (caller headers override defaults), and `json` as its body when given. A request
  that never got an answer is `{:error, {:http, host, message}}`; any status is an answer.

  Blocks on the network.
  """
  @spec request(context(), method(), String.t(), [header()], term()) ::
          {:ok, response()} | {:error, Forge.reason()}
  def request(
        %{host: %Host{} = host, default_headers: defaults},
        method,
        url,
        headers \\ [],
        json \\ nil
      ) do
    merged =
      defaults
      |> Map.new()
      |> Map.merge(Map.new(headers))
      |> Map.to_list()

    headers = [{"user-agent", @user_agent} | merged]
    target = String.to_charlist(url)

    request =
      case json do
        nil -> {target, charlists(headers)}
        body -> {target, charlists(headers), ~c"application/json", Jason.encode!(body)}
      end

    options = [timeout: @timeout, connect_timeout: @connect_timeout, autoredirect: false]

    case :httpc.request(method, request, options ++ tls(url), body_format: :binary) do
      {:ok, {{_version, status, _reason}, response_headers, body}} ->
        {:ok, %{status: status, headers: headers_map(response_headers), body: body}}

      {:error, reason} ->
        {:error, {:http, host, inspect(reason)}}
    end
  end

  @doc """
  Fetches and decodes a JSON response from `url`, attributing 404s to `pr`.

  Blocks on the network.
  """
  @spec get_json(context(), String.t(), PullRequest.t()) ::
          {:ok, term()} | {:error, Forge.reason()}
  def get_json(ctx, url, pr) do
    with {:ok, response} <- request(ctx, :get, url),
         do: decode(ctx, response, not_found(ctx, pr))
  end

  @doc """
  Sends a mutating request (`:post`, `:put`, `:delete`) with optional `json` body and accepts
  any 2xx status.

  Blocks on the network.
  """
  @spec write(context(), method(), String.t(), term(), PullRequest.t()) ::
          {:ok, response()} | {:error, Forge.reason()}
  def write(ctx, method, url, json, pr) do
    with {:ok, response} <- request(ctx, method, url, [], json) do
      if response.status in 200..299,
        do: {:ok, response},
        else: {:error, failure(ctx, response, not_found(ctx, pr))}
    end
  end

  @doc """
  Posts `body` as JSON to `url` and decodes the JSON response, attributing 404s to `pr`.

  Blocks on the network.
  """
  @spec post_json(context(), String.t(), term(), PullRequest.t()) ::
          {:ok, term()} | {:error, Forge.reason()}
  def post_json(ctx, url, body, pr) do
    with {:ok, response} <- write(ctx, :post, url, body, pr),
         do: decode(ctx, response, not_found(ctx, pr))
  end

  @doc """
  Fetches JSON from `url` conditionally with `etag` (`if-none-match`). Returns
  `{:ok, :unchanged}` on HTTP 304, or `{:ok, json, etag}` on 2xx with the response's `etag`
  header (`nil` when absent).

  Blocks on the network.
  """
  @spec conditional_get(context(), String.t(), String.t() | nil, PullRequest.t()) ::
          {:ok, :unchanged} | {:ok, term(), String.t() | nil} | {:error, Forge.reason()}
  def conditional_get(ctx, url, etag, pr) do
    with {:ok, response} <- request(ctx, :get, url, conditional_headers(etag)) do
      decode_conditional(ctx, response, pr)
    end
  end

  @doc """
  Fetches every page of the JSON list starting at `url`, calling `next_page.(response, url)`
  after each page until it returns `:done` (or `{:error, reason}`). Rejects any page whose
  decoded body is not a list.

  Blocks on the network.
  """
  @spec paginate(
          context(),
          String.t(),
          PullRequest.t(),
          (response(), String.t() -> next_page())
        ) :: {:ok, [term()]} | {:error, Forge.reason()}
  def paginate(ctx, url, pr, next_page),
    do: do_paginate(ctx, url, pr, next_page, MapSet.new([url]), [])

  @doc """
  Downloads the raw text of `path` on `pr` from `url` with optional extra `headers`. Returns
  `{:ok, body}` on 2xx (up to 100 MB), or `{:error, reason}` when the Forge refused it,
  couldn't be reached, or the file exceeds the limit.

  Blocks on the network.
  """
  @spec fetch_file(context(), String.t(), PullRequest.t(), String.t(), [header()]) ::
          {:ok, String.t()} | {:error, Forge.reason()}
  def fetch_file(ctx, url, pr, path, headers \\ []) do
    case request(ctx, :get, url, headers) do
      {:ok, %{status: status, body: body}}
      when status in 200..299 and byte_size(body) <= @max_file ->
        {:ok, body}

      {:ok, %{status: status}} when status in 200..299 ->
        {:error,
         {:unexpected, ctx.host,
          "#{path} is larger than akshually reads (#{div(@max_file, 1024 * 1024)} MB)"}}

      {:ok, response} ->
        {:error, failure(ctx, response, {:not_found, "#{pr.repo}: #{path}"})}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Downloads the raw text of `path` on `pr` from `url` with optional extra `headers`. Returns
  the file's body on 2xx (up to 100 MB), or `{:error, message}` when the Forge refused it,
  couldn't be reached, or the file exceeds the limit.

  Blocks on the network.
  """
  @spec read_file(context(), String.t(), PullRequest.t(), String.t(), [header()]) ::
          String.t() | {:error, String.t()}
  def read_file(ctx, url, pr, path, headers \\ []) do
    ctx
    |> request(:get, url, headers)
    |> file_text(path, &failure(ctx, &1, {:not_found, "#{pr.repo}: #{path}"}))
  end

  @doc """
  The JSON of a 2xx `response`, else `{:error, reason}` (see `failure/3`).
  """
  @spec decode(context(), response(), Forge.reason()) :: {:ok, term()} | {:error, Forge.reason()}
  def decode(%{host: %Host{} = host}, %{status: status, body: body}, _missing)
      when status in 200..299 do
    case Jason.decode(body) do
      {:ok, json} -> {:ok, json}
      {:error, error} -> {:error, {:unexpected, host, Exception.message(error)}}
    end
  end

  def decode(ctx, response, missing), do: {:error, failure(ctx, response, missing)}

  @doc """
  The Forge reason of a non-2xx `response`: Unauthorized for a 401, `missing` for a 404, else
  what the Forge said via `ctx.error_message`.
  """
  @spec failure(context(), response(), Forge.reason()) :: Forge.reason()
  def failure(%{host: %Host{} = host}, %{status: 401}, _missing), do: {:unauthorized, host, 401}
  def failure(_ctx, %{status: 404}, missing), do: missing

  def failure(%{host: %Host{} = host, error_message: message}, %{status: status, body: body}, _),
    do: {:api, host, status, message.(body)}

  @doc "Returns the `{:not_found, name}` error reason for `pr` using `ctx.pr_mark`."
  @spec not_found(context(), PullRequest.t()) :: {:not_found, String.t()}
  def not_found(%{pr_mark: mark}, %PullRequest{} = pr), do: {:not_found, pr_name(pr, mark)}

  @doc """
  A Pull Request as the Forge's errors name it: `github.com/acme/web#482`, or with a `mark`
  of `!`, GitLab's `gitlab.com/acme/web!97`.
  """
  @spec pr_name(PullRequest.t(), String.t()) :: String.t()
  def pr_name(pr, mark), do: "#{pr.host}/#{pr.repo}#{mark}#{pr.number}"

  @doc "The stand-in Pull Request a call about no Pull Request (who the viewer is) is asked with."
  @spec host_pr(Host.t()) :: PullRequest.t()
  def host_pr(%Host{} = host),
    do: %PullRequest{host: host.host, repo: "user", number: 0}

  defp do_paginate(ctx, url, pr, next_page, seen, acc) do
    with {:ok, response} <- request(ctx, :get, url),
         {:ok, page} when is_list(page) <- decode(ctx, response, not_found(ctx, pr)) do
      continue_paginate(next_page.(response, url), ctx, pr, next_page, seen, [page | acc])
    else
      {:ok, _not_a_list} -> {:error, {:unexpected, ctx.host, "a page that is not a list"}}
      {:error, _reason} = error -> error
    end
  end

  defp continue_paginate({:next, next_url}, ctx, pr, next_page, seen, acc) do
    if MapSet.member?(seen, next_url) do
      {:error, {:unexpected, ctx.host, "a page link loops"}}
    else
      do_paginate(ctx, next_url, pr, next_page, MapSet.put(seen, next_url), acc)
    end
  end

  defp continue_paginate(:done, _ctx, _pr, _next_page, _seen, acc),
    do: {:ok, acc |> Enum.reverse() |> Enum.concat()}

  defp continue_paginate({:error, _reason} = error, _ctx, _pr, _next_page, _seen, _acc),
    do: error

  defp api_base(%Host{api_base: base}, _default) when is_binary(base),
    do: String.trim_trailing(base, "/")

  defp api_base(%Host{}, default), do: String.trim_trailing(default, "/")

  defp conditional_headers(nil), do: []
  defp conditional_headers(etag), do: [{"if-none-match", etag}]

  defp decode_conditional(_ctx, %{status: 304}, _pr), do: {:ok, :unchanged}

  defp decode_conditional(ctx, response, pr) do
    with {:ok, json} <- decode(ctx, response, not_found(ctx, pr)) do
      {:ok, json, response.headers["etag"]}
    end
  end

  defp file_text({:ok, %{status: status, body: body}}, _path, _refused)
       when status in 200..299 and byte_size(body) <= @max_file,
       do: body

  defp file_text({:ok, %{status: status}}, path, _refused) when status in 200..299,
    do: {:error, "#{path} is larger than akshually reads (#{div(@max_file, 1024 * 1024)} MB)"}

  defp file_text({:ok, response}, _path, refused),
    do: {:error, Forge.error_message(refused.(response))}

  defp file_text({:error, reason}, _path, _refused),
    do: {:error, Forge.error_message(reason)}

  defp charlists(headers) do
    Enum.map(headers, fn {name, value} ->
      {String.to_charlist(name), String.to_charlist(value)}
    end)
  end

  defp headers_map(headers) do
    Map.new(headers, fn {name, value} ->
      {name |> to_string() |> String.downcase(), to_string(value)}
    end)
  end

  defp tls("https://" <> _ = url) do
    host = url |> URI.parse() |> Map.fetch!(:host) |> String.to_charlist()

    [
      ssl: [
        verify: :verify_peer,
        cacerts: :public_key.cacerts_get(),
        server_name_indication: host,
        customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]
      ]
    ]
  end

  defp tls(_plain), do: []
end
