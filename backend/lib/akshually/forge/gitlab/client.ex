defmodule Akshually.Forge.GitLab.Client do
  @moduledoc """
  HTTP transport for `Akshually.Forge.GitLab`: builds host-scoped request contexts and REST
  v4 URLs, follows `x-next-page` pagination on the same API host, and decodes GitLab
  responses.
  """

  alias Akshually.Forge
  alias Akshually.Forge.Credentials
  alias Akshually.Forge.Host
  alias Akshually.Forge.Http
  alias Akshually.Forge.PullRequest

  # GitLab's maximum page size.
  @page 100

  @typedoc "Authenticated GitLab REST v4 API endpoint for one `Host`."
  @type context :: %{host: Host.t(), api: String.t(), token: String.t()}

  @doc "Builds an authenticated request context for `host` from the configured credentials."
  @spec context(Host.t()) :: {:ok, context()} | {:error, Forge.reason()}
  def context(%Host{} = host) do
    sources = Credentials.from_env()

    case Credentials.gitlab_token(host, sources) do
      {:ok, token} -> {:ok, %{host: host, api: api_base(host), token: token}}
      {:error, :cli_not_found} -> {:error, {:cli_not_found, host, sources.config}}
      {:error, :none} -> {:error, {:no_credentials, host, sources.config}}
    end
  end

  @doc """
  Builds a project-scoped REST v4 URL (`projects/:id/...`) with the project's path encoded as
  its id and each segment encoded individually.
  """
  @spec project_url(context(), PullRequest.t(), [String.t()]) :: String.t()
  def project_url(ctx, pr, segments) do
    path = Enum.map_join([pr.repo | segments], "/", &encode/1)
    ctx.api <> "/projects/" <> path
  end

  @doc "Builds a merge-request-scoped REST v4 URL for `pr` and `rest` segments."
  @spec pull_request_url(context(), PullRequest.t(), [String.t()]) :: String.t()
  def pull_request_url(ctx, pr, rest),
    do: project_url(ctx, pr, ["merge_requests", to_string(pr.number)] ++ rest)

  @doc "Returns the `{:not_found, name}` error reason for `pr`."
  @spec not_found(PullRequest.t()) :: {:not_found, String.t()}
  def not_found(pr), do: {:not_found, Http.pr_name(pr, "!")}

  @doc "Sends an authenticated GitLab REST v4 request with default headers merged with `headers`."
  @spec send_request(context(), atom(), String.t(), [{String.t(), String.t()}], map() | nil) ::
          {:ok, map()} | {:error, Forge.reason()}
  def send_request(ctx, method, url, headers, json \\ nil) do
    # Every token goes as a Bearer token: glab may hold an OAuth token, which needs one, and
    # personal access tokens work either way.
    headers =
      [{"authorization", "Bearer " <> ctx.token}, {"accept", "application/json"}]
      |> Map.new()
      |> Map.merge(Map.new(headers))
      |> Map.to_list()

    Http.request(ctx.host, method, url, headers, json)
  end

  @doc "Fetches and decodes a JSON response from `url`, attributing 404s to `pr`."
  @spec get_json(context(), String.t(), PullRequest.t()) ::
          {:ok, term()} | {:error, Forge.reason()}
  def get_json(ctx, url, pr) do
    with {:ok, response} <- send_request(ctx, :get, url, []),
         do: decode(ctx, response, not_found(pr))
  end

  @doc "Posts `body` as JSON to `url` and decodes the JSON response."
  @spec post_json(context(), String.t(), map(), PullRequest.t()) ::
          {:ok, term()} | {:error, Forge.reason()}
  def post_json(ctx, url, body, pr) do
    with {:ok, response} <- write(ctx, :post, url, body, pr),
         do: decode(ctx, response, not_found(pr))
  end

  @doc "Sends a mutating request (`:post`, `:put`, `:delete`) and accepts any 2xx status."
  @spec write(context(), atom(), String.t(), map() | nil, PullRequest.t()) ::
          {:ok, map()} | {:error, Forge.reason()}
  def write(ctx, method, url, json, pr) do
    with {:ok, response} <- send_request(ctx, method, url, [], json) do
      if response.status in 200..299,
        do: {:ok, response},
        else: {:error, failure(ctx, response, not_found(pr))}
    end
  end

  @doc """
  Fetches every page of the list at `url`, following GitLab's `x-next-page` header on the
  same API host so the token never leaves it.
  """
  @spec pages(context(), String.t(), PullRequest.t(), String.t(), [term()]) ::
          {:ok, [term()]} | {:error, Forge.reason()}
  def pages(ctx, url, pr, page \\ "1", acc \\ []) do
    separator = if String.contains?(url, "?"), do: "&", else: "?"
    next = url <> separator <> URI.encode_query(per_page: @page, page: page)

    with {:ok, response} <- send_request(ctx, :get, next, []),
         {:ok, items} when is_list(items) <- decode(ctx, response, not_found(pr)) do
      case response.headers["x-next-page"] |> to_string() |> String.trim() do
        following when following not in ["", page] -> pages(ctx, url, pr, following, acc ++ items)
        _last -> {:ok, acc ++ items}
      end
    else
      {:ok, _not_a_list} -> {:error, {:unexpected, ctx.host, "a page that is not a list"}}
      {:error, _reason} = error -> error
    end
  end

  @doc "Fetches GitLab's server version as `{major, minor}`."
  @spec version(context(), PullRequest.t()) ::
          {:ok, {integer(), integer()}} | {:error, Forge.reason()}
  def version(ctx, pr) do
    with {:ok, %{"version" => version}} <- get_json(ctx, ctx.api <> "/version", pr),
         [major, minor | _] <- String.split(version, [".", "-"]),
         {major, ""} <- Integer.parse(major),
         {minor, ""} <- Integer.parse(minor) do
      {:ok, {major, minor}}
    else
      {:error, _reason} = error -> error
      _other -> {:error, {:unexpected, ctx.host, "GitLab answered no version"}}
    end
  end

  @doc "Decodes a GitLab HTTP `response` as JSON, mapping errors with GitLab's error fields."
  @spec decode(context(), map(), Forge.reason()) :: {:ok, term()} | {:error, Forge.reason()}
  def decode(ctx, response, missing),
    do: Http.decode(ctx.host, response, missing, &error_message/1)

  @doc "Maps a failed GitLab HTTP `response` to a `Akshually.Forge` error reason."
  @spec failure(context(), map(), Forge.reason()) :: Forge.reason()
  def failure(ctx, response, missing),
    do: Http.failure(ctx.host, response, missing, &error_message/1)

  defp api_base(%Host{api_base: base}) when is_binary(base), do: String.trim_trailing(base, "/")
  defp api_base(%Host{host: host}), do: "https://#{host}/api/v4"

  defp encode(segment), do: URI.encode(segment, &URI.char_unreserved?/1)

  # GitLab answers `message` or `error`, and a `message` may be an object of field errors.
  defp error_message(body) do
    case Jason.decode(body) do
      {:ok, %{"message" => message}} -> text(message)
      {:ok, %{"error" => message}} -> text(message)
      _other -> body
    end
  end

  defp text(message) when is_binary(message), do: message
  defp text(message), do: Jason.encode!(message)
end
