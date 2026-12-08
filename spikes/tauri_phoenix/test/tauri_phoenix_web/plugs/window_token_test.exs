defmodule TauriPhoenixWeb.Plugs.WindowTokenTest do
  use TauriPhoenixWeb.ConnCase, async: true

  test "a request without the token is refused" do
    conn = get(build_conn(), ~p"/")

    assert conn.status == 401
  end

  test "a wrong token is refused" do
    conn = get(build_conn(), ~p"/?ex_tauri_token=wrong")

    assert conn.status == 401
  end

  test "the token is traded for a cookie that opens the page" do
    exchange = get(build_conn(), ~p"/?ex_tauri_token=#{ExTauri.Token.get()}")

    assert redirected_to(exchange, 303) == "/"
    assert [cookie] = get_resp_header(exchange, "set-cookie")
    assert cookie =~ "SameSite=Lax"
    assert cookie =~ "HttpOnly"

    page = build_conn() |> recycle_cookies(exchange) |> get(~p"/")

    assert html_response(page, 200)
  end

  test "the token as a bearer header opens the page", %{conn: conn} do
    assert conn |> get(~p"/") |> html_response(200)
  end

  defp recycle_cookies(conn, from) do
    Enum.reduce(from.resp_cookies, conn, fn {name, %{value: value}}, conn ->
      put_req_cookie(conn, name, value)
    end)
  end
end
