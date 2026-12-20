defmodule AkshuallyWeb.FileLiveTest do
  # What a file of the Changeset carries that its looks don't show: what its header's controls
  # say and send, and the classes and attributes that `app.css` and the hooks read.
  use AkshuallyWeb.ConnCase

  alias Akshually.Reviewing
  alias Akshually.TestRepo

  setup do
    repo = TestRepo.init!()
    TestRepo.write!(repo, "doc.md", "# Title\n\nOld text\n")
    TestRepo.write!(repo, "gone.txt", "bye\n")
    TestRepo.commit!(repo, "the files")
    TestRepo.write!(repo, "doc.md", "# Title\n\nNew text needle\n")
    File.rm!(Path.join(repo, "gone.txt"))
    TestRepo.write!(repo, "new.txt", "hello\n")
    {:ok, session} = Reviewing.request_review(repo)
    {:ok, session: session}
  end

  defp open(conn, session) do
    {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
    render_async(view)
    view
  end

  defp file(path), do: ~s([data-file="#{path}"])
  defp fold_button(path), do: ~s(h2 button[data-fold-toggle="#{path}"])

  defp rendered_switch(view),
    do: element(view, file("doc.md") <> ~s( h2 [phx-click="toggle_rendered"]))

  describe "a File header" do
    test "names the status of a file that is new or deleted", %{conn: conn, session: session} do
      view = open(conn, session)

      assert has_element?(view, file("new.txt") <> " h2 .badge.badge-sm", "added")
      assert has_element?(view, file("gone.txt") <> " h2 .badge.badge-sm", "deleted")
    end

    test "names no status for a modified file", %{conn: conn, session: session} do
      view = open(conn, session)

      refute has_element?(view, file("doc.md") <> " h2 .badge")
    end

    test "has a fold button that offers to collapse an unfolded file", %{
      conn: conn,
      session: session
    } do
      view = open(conn, session)

      assert has_element?(
               view,
               fold_button("doc.md") <> ~s([aria-expanded="true"][aria-label="Collapse doc.md"])
             )
    end

    test "has a fold button that offers to expand a folded file", %{conn: conn, session: session} do
      view = open(conn, session)

      view |> element(fold_button("doc.md")) |> render_click()

      assert has_element?(
               view,
               fold_button("doc.md") <> ~s([aria-expanded="false"][aria-label="Expand doc.md"])
             )
    end

    test "switches a markdown file to its Rendered view with the button \"Rendered\"", %{
      conn: conn,
      session: session
    } do
      view = open(conn, session)

      view |> element(file("doc.md") <> " h2 button", "Rendered") |> render_click()
      render_async(view)

      assert has_element?(view, file("doc.md") <> " [data-rendered]")
    end

    test "offers the diff again while the Rendered view is shown", %{conn: conn, session: session} do
      view = open(conn, session)
      view |> rendered_switch() |> render_click()
      render_async(view)

      view |> element(file("doc.md") <> " h2 button", "Diff") |> render_click()
      render_async(view)

      refute has_element?(view, file("doc.md") <> " [data-rendered]")
    end

    test "has Viewed as a checkbox inside its label", %{conn: conn, session: session} do
      view = open(conn, session)

      assert has_element?(
               view,
               file("doc.md") <>
                 ~s( h2 label.label.cursor-pointer.gap-1.text-xs > input.checkbox.checkbox-xs[type="checkbox"][data-viewed-toggle="doc.md"])
             )

      assert has_element?(view, file("doc.md") <> " h2 label.label", "Viewed")
    end

    test "gives the Viewed label a tooltip mentioning its keyboard shortcut", %{
      conn: conn,
      session: session
    } do
      view = open(conn, session)

      assert has_element?(
               view,
               file("doc.md") <> ~s{ h2 label.label[title*="(v)"]}
             )
    end
  end

  describe "a file" do
    test "clips its contents to its rounded border", %{conn: conn, session: session} do
      view = open(conn, session)

      assert has_element?(
               view,
               "section.rounded-box.border.border-base-300.overflow-clip" <> file("doc.md")
             )
    end

    test "scrolls wide lines horizontally in stacked layout", %{conn: conn, session: session} do
      view = open(conn, session)

      render_hook(view, "near", %{"path" => "new.txt"})
      render_async(view)

      assert has_element?(view, file("new.txt") <> " .viewer.overflow-x-auto")
    end

    test "is the section the Search scroll hook is on", %{conn: conn, session: session} do
      view = open(conn, session)

      assert has_element?(
               view,
               ~s(section[id="section-doc.md"][phx-hook$="SearchScroll"]) <> file("doc.md")
             )
    end

    test "tells the hook the line of the current Search match", %{conn: conn, session: session} do
      view = open(conn, session)

      render_click(view, "search_open", %{})
      render_change(view, "search", %{"query" => "needle"})
      render_async(view)

      assert has_element?(view, file("doc.md") <> "[data-current]")
      refute has_element?(view, file("new.txt") <> "[data-current]")
    end

    test "has a line's buttons inside the line, with the class and the side app.css places them by",
         %{conn: conn, session: session} do
      view = open(conn, session)

      render_hook(view, "near", %{"path" => "new.txt"})
      render_async(view)

      assert has_element?(
               view,
               file("new.txt") <>
                 ~s( .viewer > .viewer-line > button.line-hit[data-hit="new"][aria-label="Comment on new line 1"])
             )
    end
  end

  describe "a Rendered view" do
    test "has each block as a direct child, with the class app.css tints a changed one by", %{
      conn: conn,
      session: session
    } do
      view = open(conn, session)

      view |> rendered_switch() |> render_click()
      render_async(view)

      assert has_element?(
               view,
               file("doc.md") <>
                 " .rendered[data-rendered] > .rendered-block[data-block][data-changed] p",
               "New text needle"
             )
    end
  end
end
