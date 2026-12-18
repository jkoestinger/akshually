defmodule AkshuallyWeb.FirstRenderTest do
  use AkshuallyWeb.ConnCase

  test "the Window answers a plain request at /, before LiveView connects, titled Akshually", %{
    conn: conn
  } do
    conn = get(conn, ~p"/")

    assert html_response(conn, 200) =~ ~r"<title[^>]*>\s*Akshually\s*</title>"
  end
end
