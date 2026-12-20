defmodule Akshually.Forge.GitLab.Client do
  @moduledoc """
  GitLab-specific HTTP helpers for `Akshually.Forge.GitLab`: builds host-scoped
  `Akshually.Forge.Http` contexts and REST v4 URLs, follows `x-next-page` pagination with a
  self-loop guard, reads server version, and decodes GitLab error payloads.
  """

  alias Akshually.Forge
  alias Akshually.Forge.Credentials
  alias Akshually.Forge.Host
  alias Akshually.Forge.Http
  alias Akshually.Forge.PullRequest

  # GitLab's maximum page size.
  @page 100

  @doc "Builds an authenticated `Akshually.Forge.Http` context for a GitLab `host`."
  @spec context(Host.t()) :: {:ok, Http.context()} | {:error, Forge.reason()}
  def context(%Host{} = host) do
    Http.context(host,
      token: &Credentials.gitlab_token/2,
      default_api: "https://#{host.host}/api/v4",
      headers: [{"accept", "application/json"}],
      pr_mark: "!",
      error_message: &error_message/1
    )
  end

  @doc """
  Builds a project-scoped REST v4 URL (`projects/:id/...`) with the project's path encoded as
  its id and each segment encoded individually.
  """
  @spec project_url(Http.context(), PullRequest.t(), [String.t()]) :: String.t()
  def project_url(ctx, pr, segments) do
    path = Enum.map_join([pr.repo | segments], "/", &encode/1)
    ctx.api <> "/projects/" <> path
  end

  @doc "Builds a merge-request-scoped REST v4 URL for `pr` and `rest` segments."
  @spec pull_request_url(Http.context(), PullRequest.t(), [String.t()]) :: String.t()
  def pull_request_url(ctx, pr, rest),
    do: project_url(ctx, pr, ["merge_requests", to_string(pr.number)] ++ rest)

  @doc """
  Fetches every page of the list at `url`, following GitLab's `x-next-page` header on the
  same API host so the token never leaves it.
  """
  @spec pages(Http.context(), String.t(), PullRequest.t()) ::
          {:ok, [term()]} | {:error, Forge.reason()}
  def pages(ctx, url, pr) do
    Http.paginate(ctx, page_url(url, "1"), pr, &next_page(url, &1, &2))
  end

  @doc "Fetches GitLab's server version as `{major, minor}`."
  @spec version(Http.context(), PullRequest.t()) ::
          {:ok, {integer(), integer()}} | {:error, Forge.reason()}
  def version(ctx, pr) do
    with {:ok, %{"version" => version}} <- Http.get_json(ctx, ctx.api <> "/version", pr),
         [major, minor | _] <- String.split(version, [".", "-"]),
         {major, ""} <- Integer.parse(major),
         {minor, ""} <- Integer.parse(minor) do
      {:ok, {major, minor}}
    else
      {:error, _reason} = error -> error
      _other -> {:error, {:unexpected, ctx.host, "GitLab answered no version"}}
    end
  end

  defp encode(segment), do: URI.encode(segment, &URI.char_unreserved?/1)

  defp page_url(url, page) do
    separator = if String.contains?(url, "?"), do: "&", else: "?"
    url <> separator <> URI.encode_query(per_page: @page, page: page)
  end

  defp next_page(base_url, response, current_url) do
    current = current_page(current_url)

    case response.headers["x-next-page"] |> to_string() |> String.trim() do
      following when following not in ["", current] -> {:next, page_url(base_url, following)}
      _last -> :done
    end
  end

  defp current_page(url) do
    case URI.parse(url).query do
      nil -> nil
      query -> query |> URI.decode_query() |> Map.get("page")
    end
  end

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
