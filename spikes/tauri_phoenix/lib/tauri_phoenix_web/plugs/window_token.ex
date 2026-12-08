defmodule TauriPhoenixWeb.Plugs.WindowToken do
  @moduledoc """
  Lets only the app's own window reach the backend (akshually#120).

  The backend listens on loopback, which every program on the machine can reach.
  The Tauri shell makes a token per launch, gives it to the backend as
  `EX_TAURI_TOKEN`, and opens the window at `/?ex_tauri_token=<token>`. This plug
  trades the token for a cookie and answers 401 to requests that carry neither
  the cookie nor `Authorization: Bearer <token>`.

  It replaces `ExTauri.Token.Plug`, whose cookie is `SameSite=Strict`: WebKitGTK does
  not send such a cookie on the redirect that follows the exchange, so the window
  got a 401. With `Lax` it does.

  Requests that Phoenix serves before the endpoint's plugs are not covered: the
  socket handshakes, and the static files when this plug sits after `Plug.Static`.
  """
  @behaviour Plug

  import Plug.Conn

  @param "ex_tauri_token"

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    conn = conn |> fetch_query_params() |> fetch_cookies()

    cond do
      Map.has_key?(conn.query_params, @param) -> exchange(conn)
      authorized?(conn) -> conn
      true -> deny(conn)
    end
  end

  # One cookie per port: browsers share cookies between ports of one host.
  defp cookie_name(conn), do: "tauri_phoenix_window_#{conn.port}"

  defp exchange(%{method: "GET"} = conn) do
    if ExTauri.Token.valid?(conn.query_params[@param]) do
      query = conn.query_params |> Map.delete(@param) |> URI.encode_query()
      location = if query == "", do: conn.request_path, else: "#{conn.request_path}?#{query}"

      conn
      |> put_resp_cookie(cookie_name(conn), ExTauri.Token.get(),
        http_only: true,
        same_site: "Lax",
        path: "/"
      )
      |> put_resp_header("cache-control", "no-store")
      |> put_resp_header("location", location)
      |> send_resp(303, "")
      |> halt()
    else
      deny(conn)
    end
  end

  defp exchange(conn), do: deny(conn)

  defp authorized?(conn) do
    ExTauri.Token.valid?(conn.cookies[cookie_name(conn)]) or ExTauri.Token.valid?(bearer(conn))
  end

  defp bearer(conn) do
    case get_req_header(conn, "authorization") do
      ["Bearer " <> token] -> token
      _ -> nil
    end
  end

  defp deny(conn), do: conn |> send_resp(401, "") |> halt()
end
