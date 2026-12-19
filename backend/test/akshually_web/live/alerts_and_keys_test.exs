defmodule AkshuallyWeb.AlertsAndKeysTest do
  # The Alerts with buttons put their text left and their buttons right, and a Kbd is a
  # `<kbd class="kbd kbd-sm">` everywhere.
  use AkshuallyWeb.ConnCase

  import Phoenix.LiveViewTest

  alias AkshuallyWeb.SessionLive.Confirming
  alias AkshuallyWeb.SessionLive.Reloading
  alias AkshuallyWeb.UpdateNotice

  test "the Update notice, the Confirm and the reload offer have text left and buttons right" do
    notice =
      render_component(&UpdateNotice.notice/1,
        notice: %{stage: :available, version: "1.2.3", error: nil, shell?: true, waiting: []}
      )

    confirm =
      render_component(&Confirming.confirm/1, what: :close, session: %{source: :local}, drafts: 0)

    offer =
      render_component(&Reloading.bar/1, offered: true, view: :all, since_available: false)

    for html <- [notice, confirm, offer] do
      assert html =~ ~r/class="alert [^"]*\bjustify-between\b/
    end
  end

  test "the no-Session text names its commands in a Kbd, as a <kbd> kbd-sm", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")

    assert has_element?(view, "kbd.kbd.kbd-sm", "akshually review")
    assert has_element?(view, "kbd.kbd.kbd-sm", "akshually agent-help")
    refute has_element?(view, "code.kbd")
  end
end
