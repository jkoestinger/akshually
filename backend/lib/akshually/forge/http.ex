defmodule Akshually.Forge.Http do
  @moduledoc """
  The HTTP a Forge adapter needs, on Erlang's own client (`:httpc`), so no package is added
  for a handful of requests. Redirects are never followed, so a token is only ever sent to
  the URL the adapter built; https is verified against the system's certificate store.
  """

  alias Akshually.Forge.Host

  @typedoc "An answer: its status, its headers (names in lower case) and its body."
  @type response :: %{status: pos_integer(), headers: %{String.t() => String.t()}, body: binary()}

  # A request may download a whole file's contents, so the wait is generous, as in the Rust app.
  @timeout 120_000
  @connect_timeout 15_000

  @user_agent "akshually/" <> to_string(Mix.Project.config()[:version])

  @doc """
  Sends `method` to `url` with `headers`, and `json` as its body when given. A request that
  never got an answer is `{:error, {:http, host, message}}`; any status is an answer.

  Blocks on the network.
  """
  @spec request(
          Host.t(),
          :get | :post | :put | :delete,
          String.t(),
          [{String.t(), String.t()}],
          term()
        ) ::
          {:ok, response()} | {:error, Akshually.Forge.reason()}
  def request(%Host{} = host, method, url, headers, json \\ nil) do
    headers = [{"user-agent", @user_agent} | headers]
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

  defp charlists(headers),
    do:
      Enum.map(headers, fn {name, value} ->
        {String.to_charlist(name), String.to_charlist(value)}
      end)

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
