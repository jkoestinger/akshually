defmodule AkshuallyWeb.AlertsTest do
  # An Alert with buttons is laid out by hand: daisyUI's own layout lets the buttons follow the
  # text, so each of them has to ask for its buttons on the right.
  use AkshuallyWeb.ConnCase

  import Phoenix.LiveViewTest

  alias AkshuallyWeb.SessionLive.Confirming
  alias AkshuallyWeb.SessionLive.Reloading
  alias AkshuallyWeb.UpdateNotice

  test "the Update notice, the Confirm and the reload offer have text left and buttons right" do
    notice =
      render_component(&UpdateNotice.update_notice/1,
        notice: %{stage: :available, version: "1.2.3", error: nil, shell?: true, waiting: []}
      )

    confirm =
      render_component(&Confirming.confirm/1, what: :close, session: %{source: :local}, drafts: 0)

    offer =
      render_component(&Reloading.reload_bar/1, offered: true, view: :all, since_available: false)

    for html <- [notice, confirm, offer] do
      assert html =~ ~r/class="alert [^"]*\bjustify-between\b/
    end
  end
end
