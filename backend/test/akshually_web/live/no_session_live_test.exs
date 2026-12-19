defmodule AkshuallyWeb.NoSessionLiveTest do
  # The page of a Window with no Session tells the human which commands start one.
  use AkshuallyWeb.ConnCase

  import Phoenix.LiveViewTest

  test "the no-Session text names its commands in a Kbd, as a <kbd> kbd-sm", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")

    assert has_element?(view, "kbd.kbd.kbd-sm", "akshually review")
    assert has_element?(view, "kbd.kbd.kbd-sm", "akshually agent-help")
    refute has_element?(view, "code.kbd")
  end

  test "the no-Session text is a title and what to do, with no Session's markup", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")

    assert has_element?(view, "h1.text-xl.font-semibold + p", "There is nothing to review.")
    assert has_element?(view, "h1 + p + p > kbd", "akshually review")
    refute has_element?(view, "#general")
    refute has_element?(view, "#diffs")
  end
end
