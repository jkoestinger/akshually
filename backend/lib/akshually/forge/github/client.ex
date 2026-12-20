defmodule Akshually.Forge.GitHub.Client do
  @moduledoc """
  HTTP and GraphQL transport for `Akshually.Forge.GitHub`: builds host-scoped request contexts
  and URLs, follows REST `Link` pagination on the same API host, and decodes GitHub responses.
  """

  alias Akshually.Forge
  alias Akshually.Forge.Credentials
  alias Akshually.Forge.Host
  alias Akshually.Forge.Http
  alias Akshually.Forge.PullRequest

  # The REST API version every request asks for.
  @api_version "2022-11-28"

  @typedoc "Authenticated GitHub API endpoints for one `Host`."
  @type context :: %{host: Host.t(), api: String.t(), graphql: String.t(), token: String.t()}

  @doc "Builds an authenticated request context for `host` from the configured credentials."
  @spec context(Host.t()) :: {:ok, context()} | {:error, Forge.reason()}
  def context(%Host{} = host) do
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

  @doc "Builds a repository-scoped REST URL for `pr` and `segments`."
  @spec url(context(), PullRequest.t(), [String.t()]) :: String.t()
  def url(ctx, pr, segments) do
    path =
      (["repos" | String.split(pr.repo, "/")] ++ segments)
      |> Enum.map_join("/", &URI.encode(&1, fn char -> URI.char_unreserved?(char) end))

    ctx.api <> "/" <> path
  end

  @doc "Sends an authenticated GitHub API request with default headers merged with `headers`."
  @spec send_request(context(), atom(), String.t(), [{String.t(), String.t()}], map() | nil) ::
          {:ok, map()} | {:error, Forge.reason()}
  def send_request(ctx, method, url, headers, json \\ nil) do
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

  @doc "Fetches and decodes a JSON response from `url`, attributing 404s to `pr`."
  @spec get_json(context(), String.t(), PullRequest.t()) ::
          {:ok, term()} | {:error, Forge.reason()}
  def get_json(ctx, url, pr) do
    with {:ok, response} <- send_request(ctx, :get, url, []) do
      decode(ctx, response, not_found_reason(pr))
    end
  end

  @doc "Fetches every page of the list at `url`, following `Link` headers on the same API host."
  @spec pages(context(), String.t(), PullRequest.t(), [term()]) ::
          {:ok, [term()]} | {:error, Forge.reason()}
  def pages(ctx, url, pr, acc \\ []) do
    # The token is only ever sent to this host's API.
    with :ok <- on_api(ctx, url),
         {:ok, response} <- send_request(ctx, :get, url, []),
         {:ok, page} when is_list(page) <- decode(ctx, response, not_found_reason(pr)) do
      case next_page(response.headers["link"]) do
        nil -> {:ok, acc ++ page}
        next -> pages(ctx, next, pr, acc ++ page)
      end
    else
      {:ok, _not_a_list} -> {:error, {:unexpected, ctx.host, "a page that is not a list"}}
      {:error, _reason} = error -> error
    end
  end

  @doc "Runs a GraphQL `query` with `variables` and returns its decoded `data` map."
  @spec graphql(context(), String.t(), map()) :: {:ok, map()} | {:error, Forge.reason()}
  def graphql(ctx, query, variables) do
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

  @doc "Decodes a GitHub HTTP `response` as JSON, mapping errors with GitHub's `message` field."
  @spec decode(context(), map(), Forge.reason()) :: {:ok, term()} | {:error, Forge.reason()}
  def decode(ctx, response, missing),
    do: Http.decode(ctx.host, response, missing, &error_message/1)

  @doc "Maps a failed GitHub HTTP `response` to a `Akshually.Forge` error reason."
  @spec failure(context(), map(), Forge.reason()) :: Forge.reason()
  def failure(ctx, response, missing),
    do: Http.failure(ctx.host, response, missing, &error_message/1)

  @doc "Reads a required string at `path` in a GraphQL `data` map."
  @spec string_at(context(), map(), [String.t()]) :: {:ok, String.t()} | {:error, Forge.reason()}
  def string_at(ctx, data, path) do
    case get_in(data, path) do
      value when is_binary(value) -> {:ok, value}
      _missing -> {:error, {:unexpected, ctx.host, "GraphQL answered no #{Enum.join(path, "/")}"}}
    end
  end

  @doc "Returns the `{:error, {:not_found, ...}}` tuple for `pr`."
  @spec not_found(PullRequest.t()) :: {:error, {:not_found, String.t()}}
  def not_found(pr), do: {:error, not_found_reason(pr)}

  defp not_found_reason(pr), do: {:not_found, "#{pr.host}/#{pr.repo}##{pr.number}"}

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

  defp error_message(body) do
    case Jason.decode(body) do
      {:ok, %{"message" => message}} -> message
      _other -> body
    end
  end
end
