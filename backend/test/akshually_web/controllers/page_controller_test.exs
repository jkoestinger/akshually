defmodule AkshuallyWeb.PageControllerTest do
  use AkshuallyWeb.ConnCase

  test "the Window answers a plain request at /, before LiveView connects", %{conn: conn} do
    conn = get(conn, ~p"/")

    assert html_response(conn, 200) =~ "Akshually"
  end
end
