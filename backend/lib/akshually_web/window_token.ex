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

  A backend started without a token (`akshually app --headless`) serves no page at all: every
  request and socket connect gets the same 401 as with a wrong token, so a program on the
  machine has no page to reach, and the Window is the only way in. Only the config of tests and
  `mix phx.server` opts out, explicitly, with `config :akshually, window_guard: false`; a
  release has no such setting, so it can never run unguarded.
  """

  @behaviour Plug

  import Plug.Conn

  @key "window_token"

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(conn, _opts) do
    if guarded?(), do: guard(fetch_session(conn), token()), else: conn
  end

  @doc "Whether `session` (the socket's `connect_info`) is the Window's, or nothing is guarded."
  @spec authorized_session?(map() | nil) :: boolean()
  def authorized_session?(session) do
    not guarded?() or
      (match?(%{@key => given} when is_binary(given), session) and
         same?(session[@key], token()))
  end

  @doc "Answers a refused socket connect with a 401, as the pages do."
  @spec refuse(Plug.Conn.t(), term()) :: Plug.Conn.t()
  def refuse(conn, _reason), do: send_resp(conn, 401, "")

  defp guard(conn, token) do
    conn = fetch_query_params(conn)

    cond do
      same?(conn.query_params["token"], token) -> exchange(conn, token)
      same?(get_session(conn, @key), token) -> conn
      true -> conn |> send_resp(401, "open the page from the Akshually Window") |> halt()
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

  # Only the explicit opt-out of the test and dev config unguards the pages, never a missing
  # token.
  defp guarded?, do: Application.get_env(:akshually, :window_guard, true)

  # Without a token nothing is the Window's, so nothing matches.
  defp same?(given, token) when is_binary(given) and is_binary(token),
    do: Plug.Crypto.secure_compare(given, token)

  defp same?(_given, _token), do: false

  defp token, do: Application.get_env(:akshually, :window_token)
end
