defmodule AkshuallyWeb.PageControllerTest do
  use AkshuallyWeb.ConnCase

  test "GET /", %{conn: conn} do
    conn = get(conn, ~p"/")
    assert html_response(conn, 200) =~ "The backend is running"
  end
end
