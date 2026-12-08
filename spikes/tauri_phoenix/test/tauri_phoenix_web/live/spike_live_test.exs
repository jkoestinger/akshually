defmodule TauriPhoenixWeb.SpikeLiveTest do
  use TauriPhoenixWeb.ConnCase

  import Phoenix.LiveViewTest

  test "the counter follows its buttons", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")

    view |> element("#increment") |> render_click()
    view |> element("#increment") |> render_click()
    view |> element("#decrement") |> render_click()

    assert view |> element("#count") |> render() =~ ~r/>\s*1\s*</
  end

  test "the live value follows updates", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")

    TauriPhoenix.LiveValue.put("forty-two")

    assert view |> element("#live-value") |> render() =~ "forty-two"
  end

  test "the page says how the backend is running", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")

    assert has_element?(view, "#backend")
    assert has_element?(view, "#notify")
  end
end
