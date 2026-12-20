defmodule AkshuallyWeb.SearchLiveTest do
  use AkshuallyWeb.ConnCase

  alias Akshually.Reviewing
  alias Akshually.TestRepo

  setup do
    repo = TestRepo.init!()
    TestRepo.write!(repo, "doc.md", "# Title\n\nKept needle.\n\nOld text\n\n- one\n- two\n")
    TestRepo.write!(repo, "src/a.rs", "fn a() {}\n")
    TestRepo.commit!(repo, "the files")

    TestRepo.write!(
      repo,
      "doc.md",
      "# Title\n\nKept needle.\n\nNew text needle\n\n- one\n- two\n- three\n"
    )

    TestRepo.write!(repo, "src/a.rs", "fn a() {}\nlet needle = 1;\n")
    {:ok, session} = Reviewing.request_review(repo)
    {:ok, session: session}
  end

  defp open(conn, session) do
    {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
    render_async(view)
    view
  end

  defp search(view, query) do
    render_click(view, "search_open", %{})
    render_change(view, "search", %{"query" => query})
    render_async(view)
  end

  defp count(view), do: view |> element("#search-count") |> render() |> text()

  defp text(html), do: html |> LazyHTML.from_fragment() |> LazyHTML.text() |> String.trim()

  describe "Search" do
    test "keeps its hook element out of the column, so it takes no gap", %{
      conn: conn,
      session: session
    } do
      view = open(conn, session)

      assert has_element?(view, "#search-keys.hidden[phx-hook]")
    end

    test "runs its keys through the hook of its own module", %{conn: conn, session: session} do
      view = open(conn, session)

      assert has_element?(
               view,
               ~s(#search-keys[phx-hook="AkshuallyWeb.SessionLive.SearchBar.SearchKeys"])
             )
    end

    test "sticks above file headers and measures its height for them", %{
      conn: conn,
      session: session
    } do
      view = open(conn, session)

      render_click(view, "search_open", %{})

      assert has_element?(
               view,
               ~s(#search-bar.sticky.top-0.z-20[phx-hook="AkshuallyWeb.SessionLive.SearchBar.SearchBarHeight"])
             )
    end

    test "has a search field that waits a moment after a keystroke", %{
      conn: conn,
      session: session
    } do
      view = open(conn, session)

      render_click(view, "search_open", %{})

      assert has_element?(
               view,
               ~s(#search-bar #search-input[type=search][name=query][autocomplete=off][phx-debounce="150"])
             )
    end

    test "searches what is typed in its field", %{conn: conn, session: session} do
      view = open(conn, session)
      render_click(view, "search_open", %{})

      view |> form("#search-bar") |> render_change(%{query: "needle"})
      render_async(view)

      assert count(view) == "1 of 3"
    end

    test "steps to the next match when its field is submitted", %{conn: conn, session: session} do
      view = open(conn, session)
      search(view, "needle")

      view |> form("#search-bar") |> render_submit()
      render_async(view)

      assert count(view) == "2 of 3"
    end

    test "steps to the next match with its Next button", %{conn: conn, session: session} do
      view = open(conn, session)
      search(view, "needle")

      view |> element(~s(#search-bar button[aria-label="Next match"]), "Next") |> render_click()
      render_async(view)

      assert count(view) == "2 of 3"
    end

    test "steps back to the last match with its Previous button", %{conn: conn, session: session} do
      view = open(conn, session)
      search(view, "needle")

      view
      |> element(~s(#search-bar button[aria-label="Previous match"]), "Previous")
      |> render_click()

      render_async(view)

      assert count(view) == "3 of 3"
    end

    test "closes with its Close button", %{conn: conn, session: session} do
      view = open(conn, session)
      search(view, "needle")

      view
      |> element(~s(#search-bar button[aria-label="Close search"]), "Close")
      |> render_click()

      refute has_element?(view, "#search-bar")
    end

    test "counts the matches in the code and goes to the first", %{conn: conn, session: session} do
      view = open(conn, session)
      search(view, "needle")

      assert count(view) == "1 of 3"
      assert has_element?(view, ~s([data-file="doc.md"] [data-search="current"]))
      render_hook(view, "near", %{"path" => "src/a.rs"})
      render_async(view)
      assert has_element?(view, ~s([data-file="src/a.rs"] [data-search="match"]))
    end

    test "says when nothing matches", %{conn: conn, session: session} do
      view = open(conn, session)
      search(view, "zebra")

      assert count(view) == "No matches"
      refute has_element?(view, ~s([data-search]))
    end

    test "moves to the next and previous match, wrapping round", %{conn: conn, session: session} do
      view = open(conn, session)
      search(view, "needle")

      render_click(view, "search_step", %{"direction" => "next"})
      assert count(view) == "2 of 3"

      render_click(view, "search_step", %{"direction" => "previous"})
      render_async(view)
      render_click(view, "search_step", %{"direction" => "previous"})
      render_async(view)
      assert count(view) == "3 of 3"
      assert has_element?(view, ~s([data-file="src/a.rs"] [data-search="current"]))
      refute has_element?(view, ~s([data-file="doc.md"] [data-search="current"]))
    end

    test "reveals a file that is not rendered yet when the match is moved to", %{
      conn: conn,
      session: session
    } do
      view = open(conn, session)
      assert has_element?(view, ~s([data-file="src/a.rs"][data-state="waiting"]))

      search(view, "needle")
      render_click(view, "search_step", %{"direction" => "previous"})
      render_async(view)
      render_async(view)

      assert has_element?(view, ~s([data-file="src/a.rs"][data-state="shown"]))
      assert has_element?(view, ~s([data-file="src/a.rs"] [data-search="current"]))
    end

    test "marks the match in the side-by-side layout too", %{conn: conn, session: session} do
      view = open(conn, session)
      render_click(view, "layout", %{"layout" => "side_by_side"})
      search(view, "needle")

      assert has_element?(view, ~s([data-file="doc.md"] [data-row] [data-search="current"]))
    end

    test "closing it clears the matches", %{conn: conn, session: session} do
      view = open(conn, session)
      search(view, "needle")

      render_click(view, "search_close", %{})

      refute has_element?(view, ~s([data-search]))
      refute has_element?(view, "#search-count")
    end
  end

  describe "the Rendered view" do
    defp render_md(view) do
      render_click(view, "toggle_rendered", %{"path" => "doc.md"})
      render_async(view)
    end

    test "shows the markdown rendered, tinting the blocks with added lines", %{
      conn: conn,
      session: session
    } do
      view = open(conn, session)
      render_md(view)

      assert has_element?(view, ~s([data-file="doc.md"] [data-rendered] h1), "Title")
      assert has_element?(view, ~s([data-block][data-changed] p), "New text needle")
      assert has_element?(view, ~s([data-block][data-changed] li), "three")
      refute has_element?(view, ~s([data-block][data-changed] p), "Kept needle")
      refute has_element?(view, ~s([data-block][data-changed] li), "two")
      refute has_element?(view, ~s([data-file="doc.md"] .viewer-line))
    end

    test "goes back to the diff", %{conn: conn, session: session} do
      view = open(conn, session)
      render_md(view)

      render_click(view, "toggle_rendered", %{"path" => "doc.md"})

      refute has_element?(view, "[data-rendered]")
    end

    test "has no switch for a file that isn't markdown", %{conn: conn, session: session} do
      view = open(conn, session)

      refute has_element?(view, ~s([data-file="src/a.rs"] [phx-click="toggle_rendered"]))
      assert has_element?(view, ~s([data-file="doc.md"] [phx-click="toggle_rendered"]))
    end

    test "is searched in its text, and the files still drawn as diffs in theirs", %{
      conn: conn,
      session: session
    } do
      view = open(conn, session)
      render_md(view)
      search(view, "needle")

      assert count(view) == "1 of 3"
      assert has_element?(view, ~s([data-block][data-search="current"]), "Kept needle")

      render_click(view, "search_step", %{"direction" => "next"})
      assert has_element?(view, ~s([data-block][data-search="current"]), "New text needle")

      render_click(view, "search_step", %{"direction" => "next"})
      render_async(view)
      assert has_element?(view, ~s([data-file="src/a.rs"] [data-search="current"]))
    end

    test "has no Threads drawn in it", %{conn: conn, session: session} do
      anchor = %{kind: :lines, path: "doc.md", side: :new, start: 3, end: 3}
      {:ok, _thread} = Reviewing.start_thread(session, anchor, "Is it kept?")
      view = open(conn, session)
      assert has_element?(view, ~s([data-file="doc.md"] [data-thread="T1"]))

      render_md(view)

      refute has_element?(view, ~s([data-file="doc.md"] [data-thread]))
    end
  end
end
