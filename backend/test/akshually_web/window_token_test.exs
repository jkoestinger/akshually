defmodule AkshuallyWeb.WindowTokenTest do
  # Sets an application environment value, so it can't run beside other tests.
  use AkshuallyWeb.ConnCase, async: false

  @token "a-per-launch-token"

  # The test config leaves the pages open (`window_guard: false`); these tests are about the
  # guard, which is what a release has: no `:window_guard` setting at all.
  setup do
    guard = Application.fetch_env(:akshually, :window_guard)
    Application.delete_env(:akshually, :window_guard)
    Application.put_env(:akshually, :window_token, @token)

    on_exit(fn ->
      Application.delete_env(:akshually, :window_token)

      case guard do
        {:ok, value} -> Application.put_env(:akshually, :window_guard, value)
        :error -> Application.delete_env(:akshually, :window_guard)
      end
    end)

    :ok
  end

  defp upgrade(conn) do
    # `put_req_header` refuses "host"; the handshake wants it as a header.
    %{conn | req_headers: [{"host", "localhost"} | conn.req_headers]}
    |> put_req_header("connection", "upgrade")
    |> put_req_header("upgrade", "websocket")
    |> put_req_header("sec-websocket-version", "13")
    |> put_req_header("sec-websocket-key", "dGhlIHNhbXBsZSBub25jZQ==")
  end

  describe "pages" do
    test "a request without the token gets a 401", %{conn: conn} do
      assert conn |> get("/") |> response(401)
    end

    test "a request with the wrong token gets a 401", %{conn: conn} do
      assert conn |> get("/", token: "guess") |> response(401)
    end

    test "the token is traded for a cookie on a redirect that drops it from the address", %{
      conn: conn
    } do
      conn = get(conn, "/sessions/s1", token: @token, tab: "files")

      assert redirected_to(conn, 302) == "/sessions/s1?tab=files"
    end

    test "after the exchange the cookie is enough, and it is SameSite=Lax", %{conn: conn} do
      conn = get(conn, "/", token: @token)
      assert conn.resp_cookies["_akshually_key"].same_site == "Lax"

      assert conn |> recycle() |> get("/") |> html_response(200)
    end

    test "a cookie from an earlier launch, with another token, gets a 401", %{conn: conn} do
      conn = get(conn, "/", token: @token)
      Application.put_env(:akshually, :window_token, "the-next-launch")

      assert conn |> recycle() |> get("/") |> response(401)
    end

    test "a backend started without a token (headless) serves no page, as for a wrong token", %{
      conn: conn
    } do
      Application.delete_env(:akshually, :window_token)

      assert conn |> get("/") |> response(401)
      assert conn |> get("/", token: "") |> response(401)
    end

    test "a test or dev config opts out of the guard explicitly, and then the pages are open", %{
      conn: conn
    } do
      Application.delete_env(:akshually, :window_token)
      Application.put_env(:akshually, :window_guard, false)

      assert conn |> get("/") |> html_response(200)
    end
  end

  describe "the LiveView socket's connect" do
    test "without the window's cookie it is refused with a 401", %{conn: conn} do
      assert conn |> upgrade() |> get("/live/websocket", vsn: "2.0.0") |> response(401)
    end

    test "with the window's cookie it is not refused", %{conn: conn} do
      # As the webview does: the exchange, then the page, whose meta tag holds the CSRF token
      # the socket sends back with the cookie.
      page = conn |> get("/", token: @token) |> recycle() |> get("/")
      [_, csrf] = Regex.run(~r/name="csrf-token" content="([^"]+)"/, html_response(page, 200))
      cookie = page.resp_cookies["_akshually_key"].value

      conn =
        conn
        |> put_req_header("cookie", "_akshually_key=" <> cookie)
        |> upgrade()
        |> get("/live/websocket", vsn: "2.0.0", _csrf_token: csrf)

      refute conn.status == 401
      refute conn.status == 403
    end

    test "a backend started without a token (headless) refuses it with a 401", %{conn: conn} do
      Application.delete_env(:akshually, :window_token)

      assert conn |> upgrade() |> get("/live/websocket", vsn: "2.0.0") |> response(401)
    end

    test "a test or dev config opts out of the guard explicitly, and then it is not refused", %{
      conn: conn
    } do
      Application.delete_env(:akshually, :window_token)
      Application.put_env(:akshually, :window_guard, false)

      conn = conn |> upgrade() |> get("/live/websocket", vsn: "2.0.0")
      refute conn.status in [401, 403]
    end
  end
end
