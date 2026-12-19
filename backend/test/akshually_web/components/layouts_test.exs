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
  end
end
