defmodule Akshually.Forge.GitHub do
  @moduledoc """
  The GitHub adapter, for github.com and GitHub Enterprise Server.
  """

  alias Akshually.Forge.Host
  alias Akshually.Forge.PullRequest

  @doc """
  The Pull Request a `https://HOST/OWNER/REPO/pull/N` page URL names, if `host` serves it;
  anything after the number (`/files`, a fragment) is ignored, so every page of one Pull
  Request names it the same.
  """
  @spec recognise(Host.t(), String.t()) :: {:ok, PullRequest.t()} | :error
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
end
