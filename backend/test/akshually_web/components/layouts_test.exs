defmodule AkshuallyWeb.LayoutsTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias AkshuallyWeb.Layouts

  describe "flash_group/1" do
    test "stacks an info and an error Flash in the one toast container" do
      html =
        render_component(&Layouts.flash_group/1,
          flash: %{"info" => "Saved.", "error" => "Broke."}
        )

      doc = LazyHTML.from_fragment(html)

      assert 1 == Enum.count(LazyHTML.query(doc, "#flash-group.toast.toast-top.toast-end"))

      assert 2 ==
               Enum.count(
                 LazyHTML.query(doc, "#flash-group > #flash-info, #flash-group > #flash-error")
               )

      assert Enum.empty?(LazyHTML.query(doc, "#flash-info.toast, #flash-error.toast"))
    end

    test "keeps the reconnecting Flashes hidden in the same container" do
      doc = LazyHTML.from_fragment(render_component(&Layouts.flash_group/1, flash: %{}))

      assert 1 == Enum.count(LazyHTML.query(doc, "#flash-group > #client-error[hidden]"))
      assert 1 == Enum.count(LazyHTML.query(doc, "#flash-group > #server-error[hidden]"))
    end

    test "titles each reconnecting Flash, and says it is reconnecting with a spinner" do
      doc = LazyHTML.from_fragment(render_component(&Layouts.flash_group/1, flash: %{}))

      for {id, title} <- [
            {"client-error", "We can't find the internet"},
            {"server-error", "Something went wrong!"}
          ] do
        flash = LazyHTML.query(doc, "##{id}")

        assert 1 == Enum.count(LazyHTML.query(flash, "div.alert.alert-error"))
        assert title == flash |> LazyHTML.query("p.font-semibold") |> LazyHTML.text()

        assert flash |> LazyHTML.query("p:not(.font-semibold)") |> LazyHTML.text() =~
                 "Attempting to reconnect"

        assert 1 ==
                 Enum.count(
                   LazyHTML.query(
                     flash,
                     "span.hero-arrow-path.ml-1.size-3.motion-safe\\:animate-spin"
                   )
                 )
      end
    end

    test "tells LiveView to show each reconnecting Flash when its own connection drops, and to hide it when it is back" do
      doc = LazyHTML.from_fragment(render_component(&Layouts.flash_group/1, flash: %{}))

      for id <- ["client-error", "server-error"] do
        flash = LazyHTML.query(doc, "##{id}")
        [disconnected] = LazyHTML.attribute(flash, "phx-disconnected")
        [connected] = LazyHTML.attribute(flash, "phx-connected")
        own = ".phx-#{id} ##{id}"
        hide_id = "##{id}"

        assert [["show", %{"to" => ^own}], ["remove_attr", %{"to" => ^own, "attr" => "hidden"}]] =
                 JSON.decode!(disconnected)

        assert [["hide", %{"to" => ^hide_id}], ["set_attr", %{"attr" => ["hidden", ""]}]] =
                 JSON.decode!(connected)
      end
    end
  end
end
