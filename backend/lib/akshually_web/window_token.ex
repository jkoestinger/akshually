defmodule AkshuallyWeb.WindowToken do
  @moduledoc """
  Keeps every program but the Window out of the pages.

  The pages are served over HTTP on loopback, which any program on the machine can reach. The
  shell that starts the backend (`AKSHUALLY_TOKEN`, a random value for this launch only) opens
  the Window at `/?token=<token>`; this plug trades the token for the session cookie and
  redirects to the same address without it. Every later request, and the LiveView socket's
  connect, has to carry that cookie, or gets a 401.

  The cookie is `SameSite=Lax` (see the endpoint): WebKitGTK doesn't send a `Strict` one on the
  redirect. The session holds the token itself, so a cookie the webview kept from an earlier
  launch, whose token was another, is refused.

  Without a token (`akshually app --headless`, tests) nothing is guarded.
  """

  @behaviour Plug

  import Plug.Conn

  @key "window_token"

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(conn, _opts) do
    case token() do
      nil -> conn
      token -> guard(fetch_session(conn), token)
    end
  end

  @doc "Whether `session` (the socket's `connect_info`) is the Window's, or nothing is guarded."
  @spec authorized_session?(map() | nil) :: boolean()
  def authorized_session?(session) do
    case token() do
      nil ->
        true

      token ->
        match?(%{@key => given} when is_binary(given), session) and same?(session[@key], token)
    end
  end

  @doc "Answers a refused socket connect with a 401, as the pages do."
  @spec refuse(Plug.Conn.t(), term()) :: Plug.Conn.t()
  def refuse(conn, _reason), do: send_resp(conn, 401, "")

  defp guard(conn, token) do
    conn = fetch_query_params(conn)

    cond do
      same?(conn.query_params["token"], token) -> exchange(conn, token)
      same?(get_session(conn, @key), token) -> conn
      true -> conn |> send_resp(401, "Open akshually's pages from its Window.") |> halt()
    end
  end

  defp exchange(conn, token) do
    query = conn.query_params |> Map.delete("token") |> URI.encode_query()
    target = if query == "", do: conn.request_path, else: conn.request_path <> "?" <> query

    conn
    |> put_session(@key, token)
    |> put_resp_header("location", target)
    |> send_resp(302, "")
    |> halt()
  end

  defp same?(given, token) when is_binary(given), do: Plug.Crypto.secure_compare(given, token)
  defp same?(_given, _token), do: false

  defp token, do: Application.get_env(:akshually, :window_token)
end
