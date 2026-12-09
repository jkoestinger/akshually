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

  @doc """
  The JSON of a 2xx `response`, else the Forge reason it stands for (see `failure/4`).
  `message` reads the text of an error body, which each Forge words its own way.
  """
  @spec decode(Host.t(), response(), Akshually.Forge.reason(), (binary() -> String.t())) ::
          {:ok, term()} | {:error, Akshually.Forge.reason()}
  def decode(%Host{} = host, %{status: status, body: body}, _missing, _message)
      when status in 200..299 do
    case Jason.decode(body) do
      {:ok, json} -> {:ok, json}
      {:error, error} -> {:error, {:unexpected, host, Exception.message(error)}}
    end
  end

  def decode(%Host{} = host, response, missing, message),
    do: {:error, failure(host, response, missing, message)}

  @doc """
  The Forge reason of a non-2xx `response`: Unauthorized for a 401, `missing` for a 404, else
  what the Forge said.
  """
  @spec failure(Host.t(), response(), Akshually.Forge.reason(), (binary() -> String.t())) ::
          Akshually.Forge.reason()
  def failure(%Host{} = host, %{status: 401}, _missing, _message), do: {:unauthorized, host, 401}
  def failure(%Host{}, %{status: 404}, missing, _message), do: missing

  def failure(%Host{} = host, %{status: status, body: body}, _missing, message),
    do: {:api, host, status, message.(body)}

  @doc """
  A Pull Request as the Forge's errors name it: `github.com/acme/web#482`, or with a `mark`
  of `!`, GitLab's `gitlab.com/acme/web!97`.
  """
  @spec pr_name(Akshually.Forge.PullRequest.t(), String.t()) :: String.t()
  def pr_name(pr, mark), do: "#{pr.host}/#{pr.repo}#{mark}#{pr.number}"

  @doc "The headers of a conditional request: it is answered 304 while `etag` is still current."
  @spec conditional(String.t() | nil) :: [{String.t(), String.t()}]
  def conditional(nil), do: []
  def conditional(etag), do: [{"if-none-match", etag}]

  @doc "The stand-in Pull Request a call about no Pull Request (who the viewer is) is asked with."
  @spec host_pr(Host.t()) :: Akshually.Forge.PullRequest.t()
  def host_pr(%Host{} = host),
    do: %Akshually.Forge.PullRequest{host: host.host, repo: "user", number: 0}

  # The most bytes of a file read for its contents.
  @max_file 100 * 1024 * 1024

  @doc """
  The text of a file download's `result`, or `{:error, message}` when the Forge refused it,
  couldn't be reached or has a file over the limit. `refused` is the reason an answer that is
  not 2xx stands for, given the response.
  """
  @spec file_text(
          {:ok, response()} | {:error, Akshually.Forge.reason()},
          String.t(),
          (response() -> Akshually.Forge.reason())
        ) :: String.t() | {:error, String.t()}
  def file_text({:ok, %{status: status, body: body}}, _path, _refused)
      when status in 200..299 and byte_size(body) <= @max_file,
      do: body

  def file_text({:ok, %{status: status}}, path, _refused) when status in 200..299,
    do: {:error, "#{path} is larger than akshually reads (#{div(@max_file, 1024 * 1024)} MB)"}

  def file_text({:ok, response}, _path, refused),
    do: {:error, Akshually.Forge.error_message(refused.(response))}

  def file_text({:error, reason}, _path, _refused),
    do: {:error, Akshually.Forge.error_message(reason)}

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
