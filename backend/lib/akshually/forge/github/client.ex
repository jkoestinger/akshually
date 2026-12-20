defmodule Akshually.Forge.GitHub.Client do
  @moduledoc """
  GitHub-specific HTTP and GraphQL helpers for `Akshually.Forge.GitHub`: builds host-scoped
  `Akshually.Forge.Http` contexts and REST/GraphQL URLs, follows `Link` pagination on the
  same API host, and executes GraphQL queries.
  """

  alias Akshually.Forge
  alias Akshually.Forge.Credentials
  alias Akshually.Forge.Host
  alias Akshually.Forge.Http
  alias Akshually.Forge.PullRequest

  # The REST API version every request asks for.
  @api_version "2022-11-28"

  @doc "Builds an authenticated `Akshually.Forge.Http` context for a GitHub `host`."
  @spec context(Host.t()) :: {:ok, Http.context()} | {:error, Forge.reason()}
  def context(%Host{} = host) do
    Http.context(host,
      token: &Credentials.github_token/2,
      default_api: default_api(host),
      headers: [
        {"accept", "application/vnd.github+json"},
        {"x-github-api-version", @api_version}
      ],
      pr_mark: "#",
      error_message: &error_message/1
    )
  end

  @doc "Builds a repository-scoped REST URL for `pr` and `segments`."
  @spec url(Http.context(), PullRequest.t(), [String.t()]) :: String.t()
  def url(ctx, pr, segments) do
    path =
      (["repos" | String.split(pr.repo, "/")] ++ segments)
      |> Enum.map_join("/", &URI.encode(&1, fn char -> URI.char_unreserved?(char) end))

    ctx.api <> "/" <> path
  end

  @doc "Fetches every page of the list at `url`, following `Link` headers on the same API host."
  @spec pages(Http.context(), String.t(), PullRequest.t()) ::
          {:ok, [term()]} | {:error, Forge.reason()}
  def pages(ctx, url, pr) do
    # The token is only ever sent to this host's API.
    with :ok <- on_api(ctx, url) do
      Http.paginate(ctx, url, pr, fn response, _url -> next_page(ctx, response) end)
    end
  end

  @doc "Runs a GraphQL `query` with `variables` and returns its decoded `data` map."
  @spec graphql(Http.context(), String.t(), map()) :: {:ok, map()} | {:error, Forge.reason()}
  def graphql(ctx, query, variables) do
    with {:ok, response} <-
           Http.request(ctx, :post, graphql_url(ctx.api), [], %{
             "query" => query,
             "variables" => variables
           }),
         {:ok, answer} <- Http.decode(ctx, response, {:not_found, ctx.host.host}) do
      case answer do
        %{"errors" => [%{"message" => message} | _]} -> {:error, {:api, ctx.host, 200, message}}
        %{"data" => data} when is_map(data) -> {:ok, data}
        _other -> {:error, {:unexpected, ctx.host, "GraphQL answered no data"}}
      end
    end
  end

  @doc "Reads a required string at `path` in a GraphQL `data` map."
  @spec string_at(Http.context(), map(), [String.t()]) ::
          {:ok, String.t()} | {:error, Forge.reason()}
  def string_at(ctx, data, path) do
    case get_in(data, path) do
      value when is_binary(value) -> {:ok, value}
      _missing -> {:error, {:unexpected, ctx.host, "GraphQL answered no #{Enum.join(path, "/")}"}}
    end
  end

  # github.com's API is `https://api.github.com`, an Enterprise host's `https://HOST/api/v3`.
  defp default_api(%Host{host: host}) do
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

  defp next_page(ctx, response) do
    case next_link(response.headers["link"]) do
      nil ->
        :done

      next ->
        case on_api(ctx, next) do
          :ok -> {:next, next}
          {:error, _reason} = error -> error
        end
    end
  end

  defp on_api(ctx, url) do
    if String.starts_with?(url, ctx.api <> "/"),
      do: :ok,
      else: {:error, {:unexpected, ctx.host, "a page link leads off the API: #{url}"}}
  end

  defp next_link(nil), do: nil

  defp next_link(link) do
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
