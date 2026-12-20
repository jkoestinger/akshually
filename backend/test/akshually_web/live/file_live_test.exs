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
    {:ok, repo: repo, session: session}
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

  defp assert_line_buttons(doc, selector, expected) do
    buttons = LazyHTML.query(doc, selector)

    assert LazyHTML.attribute(buttons, "data-hit") == Enum.map(expected, &elem(&1, 0))

    assert LazyHTML.attribute(buttons, "data-anchor") ==
             Enum.map(expected, fn {side, path, line} -> "#{path}:#{side}:#{line}" end)

    assert LazyHTML.attribute(buttons, "aria-label") ==
             Enum.map(expected, fn {side, _path, line} -> "Comment on #{side} line #{line}" end)

    assert LazyHTML.attribute(buttons, "phx-click") ==
             List.duplicate("select_line", length(expected))
  end

  defp assert_empty_line_buttons(doc) do
    all_buttons = LazyHTML.query(doc, "button.line-hit")
    refute Enum.empty?(all_buttons)
    assert Enum.all?(all_buttons, &(LazyHTML.text(&1) == ""))
  end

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

    test "sticks below the Search bar and above focused diff lines", %{
      conn: conn,
      session: session
    } do
      view = open(conn, session)

      assert has_element?(
               view,
               file("doc.md") <>
                 ~s{ > h2[data-file-header].sticky.z-10.bg-base-200.border-b.border-base-300[class~="top-[var(--search-bar-height,0px)]"]}
             )
    end

    test "places its interactive controls inside the sticky header element", %{
      conn: conn,
      session: session
    } do
      view = open(conn, session)
      header = file("doc.md") <> " > h2[data-file-header]"

      assert has_element?(view, header <> ~s( [data-fold-toggle="doc.md"][data-snap-header]))
      assert has_element?(view, header <> ~s( [data-viewed-toggle="doc.md"][data-snap-header]))
      assert has_element?(view, header <> ~s( [data-file-comment="doc.md"][data-snap-header]))
      assert has_element?(view, header <> ~s( [phx-click="toggle_rendered"][data-snap-header]))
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
  end

  describe "Line buttons" do
    test "render with attributes and empty text on commentable lines in stacked layout", %{
      conn: conn,
      session: session
    } do
      view = open(conn, session)

      render_hook(view, "near", %{"path" => "doc.md"})
      render_async(view)

      doc = view |> element(file("doc.md")) |> render() |> LazyHTML.from_fragment()

      assert_line_buttons(
        doc,
        ~s(.viewer > .viewer-line[data-kind="context"][data-line="1"] > button.line-hit),
        [{"old", "doc.md", 1}, {"new", "doc.md", 1}]
      )

      assert_line_buttons(
        doc,
        ~s(.viewer-line[data-kind="removed"][data-line="3"] > button.line-hit),
        [{"old", "doc.md", 3}]
      )

      assert_line_buttons(
        doc,
        ~s(.viewer-line[data-kind="added"][data-line="3"] > button.line-hit),
        [{"new", "doc.md", 3}]
      )

      assert Enum.empty?(LazyHTML.query(doc, ~s(.viewer-line[data-kind="hunk"] button.line-hit)))
      assert_empty_line_buttons(doc)
    end

    test "render with attributes and empty text on commentable cells in side-by-side layout", %{
      conn: conn,
      session: session
    } do
      view = open(conn, session)

      render_click(view, "layout", %{"layout" => "side_by_side"})
      render_hook(view, "near", %{"path" => "doc.md"})
      render_hook(view, "near", %{"path" => "new.txt"})
      render_async(view)

      doc = view |> element(file("doc.md")) |> render() |> LazyHTML.from_fragment()
      added = view |> element(file("new.txt")) |> render() |> LazyHTML.from_fragment()

      assert_line_buttons(
        doc,
        ~s(.viewer-sbs .viewer-line[data-kind="removed"][data-side="old"][data-line="3"] > button.line-hit),
        [{"old", "doc.md", 3}]
      )

      assert_line_buttons(
        doc,
        ~s(.viewer-sbs .viewer-line[data-kind="added"][data-side="new"][data-line="3"] > button.line-hit),
        [{"new", "doc.md", 3}]
      )

      assert Enum.empty?(LazyHTML.query(doc, ~s(.viewer-line[data-kind="hunk"] button.line-hit)))

      assert Enum.empty?(
               LazyHTML.query(added, ~s(.viewer-line[data-kind="empty"] button.line-hit))
             )

      assert_empty_line_buttons(doc)
    end

    test "render only on the new side in the since last Round view", %{
      conn: conn,
      repo: repo,
      session: session
    } do
      {:ok, _} = Reviewing.start_thread(session, %{kind: :review}, "Why?")
      {:ok, _} = Reviewing.hand_over_round(session)
      TestRepo.write!(repo, "doc.md", "# Title\n\nUpdated text\n")
      view = open(conn, session)

      view |> element(~s(button[phx-value-view="since_last_round"])) |> render_click()
      render_async(view)
      render_hook(view, "near", %{"path" => "doc.md"})
      render_async(view)

      doc = view |> element(file("doc.md")) |> render() |> LazyHTML.from_fragment()

      assert_line_buttons(
        doc,
        ~s(.viewer > .viewer-line[data-kind="context"][data-line="1"] > button.line-hit),
        [{"new", "doc.md", 1}]
      )

      assert_line_buttons(
        doc,
        ~s(.viewer-line[data-kind="added"][data-line="3"] > button.line-hit),
        [{"new", "doc.md", 3}]
      )

      assert Enum.empty?(
               LazyHTML.query(
                 doc,
                 ~s(.viewer-line[data-kind="removed"][data-line="3"] > button.line-hit)
               )
             )
    end

    test "are absent on note lines", %{conn: conn, repo: repo, session: session} do
      TestRepo.write!(repo, "no_newline.txt", "no trailing newline")
      view = open(conn, session)

      render_hook(view, "near", %{"path" => "no_newline.txt"})
      render_async(view)

      doc = view |> element(file("no_newline.txt")) |> render() |> LazyHTML.from_fragment()
      refute Enum.empty?(LazyHTML.query(doc, ~s(.viewer-line[data-kind="note"])))
      assert Enum.empty?(LazyHTML.query(doc, ~s(.viewer-line[data-kind="note"] button.line-hit)))
    end

    test "are absent when commenting is closed in stacked layout", %{
      conn: conn,
      session: session
    } do
      {:ok, _} = Reviewing.approve(session)
      view = open(conn, session)

      render_hook(view, "near", %{"path" => "doc.md"})
      render_async(view)

      assert has_element?(view, file("doc.md") <> " .viewer-line")
      refute has_element?(view, file("doc.md") <> " button.line-hit")
    end

    test "are absent when commenting is closed in side-by-side layout", %{
      conn: conn,
      session: session
    } do
      {:ok, _} = Reviewing.approve(session)
      view = open(conn, session)

      render_click(view, "layout", %{"layout" => "side_by_side"})
      render_hook(view, "near", %{"path" => "doc.md"})
      render_async(view)

      assert has_element?(view, file("doc.md") <> " .viewer-sbs .viewer-line")
      refute has_element?(view, file("doc.md") <> " button.line-hit")
    end

    test "keeps a folded file folded when Comment on file is clicked, opening the composer under its header",
         %{conn: conn, session: session} do
      view = open(conn, session)
      view |> element(fold_button("doc.md")) |> render_click()

      view |> element(~s(button[data-file-comment="doc.md"])) |> render_click()

      assert has_element?(view, file("doc.md") <> ~s([data-folded="true"]))
      assert has_element?(view, file("doc.md") <> " > h2 + form#composer")
      refute has_element?(view, "#general #composer")
    end

    test "shows a submitted file Thread under a folded file's header while keeping the diff folded",
         %{conn: conn, session: session} do
      view = open(conn, session)
      view |> element(fold_button("doc.md")) |> render_click()
      view |> element(~s(button[data-file-comment="doc.md"])) |> render_click()

      view |> element("#composer") |> render_submit(%{body: "Reviewing whole doc."})

      assert has_element?(view, file("doc.md") <> ~s([data-folded="true"]))

      assert has_element?(
               view,
               file("doc.md") <> ~s( > h2 + article[data-thread="T1"]),
               "Reviewing whole doc."
             )

      refute has_element?(view, file("doc.md") <> " .viewer")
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

    test "keeps Comment on file available and shows file Threads and the composer above the rendered content",
         %{conn: conn, session: session} do
      {:ok, _} =
        Reviewing.start_thread(
          session,
          %{kind: :lines, path: "doc.md", side: :new, start: 3, end: 3},
          "Line note."
        )

      {:ok, _} =
        Reviewing.start_thread(session, %{kind: :file, path: "doc.md"}, "Whole doc note.")

      view = open(conn, session)

      view |> rendered_switch() |> render_click()
      render_async(view)

      assert has_element?(view, file("doc.md") <> ~s( button[data-file-comment="doc.md"]))
      view |> element(~s(button[data-file-comment="doc.md"])) |> render_click()

      assert has_element?(
               view,
               file("doc.md") <> ~s( > h2 + article[data-thread="T2"] + form#composer)
             )

      refute has_element?(view, file("doc.md") <> ~s( [data-thread="T1"]))

      section_html = view |> element(file("doc.md")) |> render()
      {thread_at, _} = :binary.match(section_html, "Whole doc note.")
      {composer_at, _} = :binary.match(section_html, ~s(id="composer"))
      {rendered_at, _} = :binary.match(section_html, "data-rendered")
      assert thread_at < composer_at and composer_at < rendered_at
    end
  end
end
