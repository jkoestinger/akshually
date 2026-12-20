defmodule AkshuallyWeb.SessionThreadsLiveTest do
  use AkshuallyWeb.ConnCase

  alias Akshually.Reviewing
  alias Akshually.TestRepo

  setup do
    repo = TestRepo.init!()
    TestRepo.write!(repo, "README.md", "goodbye\n")
    TestRepo.write!(repo, "notes.txt", "a new file\n")
    {:ok, session} = Reviewing.request_review(repo)
    {:ok, repo: repo, session: session}
  end

  describe "Threads" do
    setup %{conn: conn, repo: repo, session: session} do
      TestRepo.write!(repo, "lib.rs", "fn a() {}\nfn b() {}\nfn c() {}\n")
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
      render_async(view)
      # The files come into view, which is when their lines are drawn.
      for path <- ["lib.rs", "README.md"], do: render_hook(view, "near", %{"path" => path})
      render_async(view)
      {:ok, view: view}
    end

    defp line(view, path, side, number),
      do: element(view, ~s(button[data-anchor="#{path}:#{side}:#{number}"]))

    defp comment(view, body),
      do: view |> element("#composer") |> render_submit(%{body: body})

    test "starts on a line of the new side and shows in the diff at its Anchor", %{view: view} do
      line(view, "lib.rs", "new", 2) |> render_click()
      comment(view, "Why `b`?")

      assert has_element?(view, ~s([data-thread="T1"]), "Why b?")
      assert has_element?(view, ~s([data-thread="T1"]), "lib.rs, new line 2")
      refute has_element?(view, "#composer")
    end

    test "starts on a range of lines, extended with shift", %{view: view} do
      line(view, "lib.rs", "new", 1) |> render_click()
      line(view, "lib.rs", "new", 3) |> render_click(%{"shiftKey" => true})
      comment(view, "Merge these.")

      assert has_element?(view, ~s([data-thread="T1"]), "lib.rs, new lines 1-3")
    end

    test "starts and shows the same side by side", %{view: view} do
      view |> element("button", "Side by side") |> render_click()

      line(view, "README.md", "old", 1) |> render_click()
      comment(view, "Keep it.")
      line(view, "lib.rs", "new", 2) |> render_click()
      comment(view, "Why `b`?")

      assert has_element?(view, ~s([data-layout="side_by_side"] [data-thread="T1"]), "old line 1")
      assert has_element?(view, ~s([data-layout="side_by_side"] [data-thread="T2"]), "new line 2")
    end

    test "side by side puts a Thread under the side it is on", %{view: view} do
      view |> element("button", "Side by side") |> render_click()

      line(view, "README.md", "old", 1) |> render_click()
      comment(view, "Keep it.")
      line(view, "lib.rs", "new", 2) |> render_click()
      comment(view, "Why `b`?")

      assert has_element?(view, ~s(.viewer-row > .annot-old [data-thread="T1"]))
      assert has_element?(view, ~s(.viewer-row > .annot-new [data-thread="T2"]))
    end

    test "starts on a line of the old side", %{view: view} do
      line(view, "README.md", "old", 1) |> render_click()
      comment(view, "Keep it.")

      assert has_element?(view, ~s([data-thread="T1"]), "README.md, old line 1")
    end

    test "on the Review opens its composer in General", %{view: view} do
      view |> element("button", "Comment on the Review") |> render_click()

      assert has_element?(view, "#general #composer")
      refute has_element?(view, "#diffs #composer")
    end

    test "on the Review shows its submitted Thread in General", %{view: view} do
      view |> element("button", "Comment on the Review") |> render_click()

      comment(view, "Add a changelog entry.")

      assert has_element?(view, ~s(#general [data-thread="T1"]), "Add a changelog entry.")
      refute has_element?(view, ~s(#diffs [data-thread="T1"]))
    end

    test "on a file opens its composer directly under that file's header, not in General", %{
      view: view
    } do
      view |> element(~s(button[data-file-comment="lib.rs"])) |> render_click()

      assert has_element?(view, ~s([data-file="lib.rs"] > h2 + form#composer))
      refute has_element?(view, "#general #composer")
    end

    test "on a file shows its submitted Thread directly under that file's header, not in General",
         %{view: view} do
      view |> element(~s(button[data-file-comment="lib.rs"])) |> render_click()

      comment(view, "Split this file.")

      assert has_element?(
               view,
               ~s([data-file="lib.rs"] > h2 + article[data-thread="T1"]),
               "Split this file."
             )

      refute has_element?(view, ~s(#general [data-thread="T1"]))
    end

    test "puts existing file Threads above an open file composer and above the diff body", %{
      view: view
    } do
      view |> element(~s(button[data-file-comment="lib.rs"])) |> render_click()
      comment(view, "First file note.")

      view |> element(~s(button[data-file-comment="lib.rs"])) |> render_click()

      assert has_element?(
               view,
               ~s([data-file="lib.rs"] > h2 + article[data-thread="T1"] + form#composer)
             )

      section_html = view |> element(~s([data-file="lib.rs"])) |> render()
      {thread_at, _} = :binary.match(section_html, "First file note.")
      {composer_at, _} = :binary.match(section_html, ~s(id="composer"))
      {viewer_at, _} = :binary.match(section_html, ~s(class="viewer))
      assert thread_at < composer_at and composer_at < viewer_at
    end

    test "edits a Draft inside a file Thread under its file header", %{view: view} do
      view |> element(~s(button[data-file-comment="lib.rs"])) |> render_click()
      comment(view, "Original note.")

      view
      |> element(~s([data-file="lib.rs"] [data-thread="T1"] button), "Edit")
      |> render_click()

      assert has_element?(
               view,
               ~s([data-file="lib.rs"] [data-thread="T1"] form[id^="edit-"])
             )

      view |> element(~s(form[id^="edit-"])) |> render_submit(%{body: "Updated note."})

      assert has_element?(view, ~s([data-file="lib.rs"] [data-thread="T1"]), "Updated note.")
    end

    test "renders a file Thread and composer above the Binary file notice", %{
      conn: conn,
      repo: repo
    } do
      File.write!(Path.join(repo, "logo.bin"), <<0, 1, 2, 255, 0, 0>>)
      {:ok, session} = Reviewing.request_review(repo)
      {:ok, _} = Reviewing.start_thread(session, %{kind: :file, path: "logo.bin"}, "Too large.")
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
      render_async(view)

      view |> element(~s(button[data-file-comment="logo.bin"])) |> render_click()

      section_html = view |> element(~s([data-file="logo.bin"])) |> render()
      {thread_at, _} = :binary.match(section_html, "Too large.")
      {composer_at, _} = :binary.match(section_html, ~s(id="composer"))
      {binary_at, _} = :binary.match(section_html, "Binary file")
      assert thread_at < composer_at and composer_at < binary_at
    end

    test "an empty Comment is refused and the composer stays", %{view: view} do
      line(view, "lib.rs", "new", 2) |> render_click()

      comment(view, "  ")

      assert has_element?(view, "#flash-group", "can't be empty")
      assert has_element?(view, "#composer")
    end

    test "its Draft can be edited and discarded", %{view: view} do
      line(view, "lib.rs", "new", 2) |> render_click()
      comment(view, "Fisrt")

      view |> element("button", "Edit") |> render_click()
      view |> element(~s(form[id^="edit-"])) |> render_submit(%{body: "First"})
      assert has_element?(view, ~s([data-thread="T1"]), "First")

      view |> element("button", "Discard") |> render_click()
      refute has_element?(view, ~s([data-thread="T1"]))
    end

    test "handing over a Round carries the Drafts, passes the Turn, and locks them", %{
      view: view,
      session: session
    } do
      refute has_element?(view, "button", "Hand over")
      line(view, "lib.rs", "new", 2) |> render_click()
      comment(view, "Why `b`?")

      view |> element("button", "Hand over") |> render_click()

      assert Reviewing.turn(Reviewing.get_session!(session.id)) == :agent
      assert has_element?(view, "[data-turn]", "Agent")
      refute has_element?(view, "button", "Hand over")
      refute has_element?(view, "button", "Edit")
      refute has_element?(view, "button", "Discard")
      refute has_element?(view, ~s([data-thread="T1"] .badge), "Draft")
    end

    test "a Thread started elsewhere shows without a reload", %{view: view, session: session} do
      {:ok, _} = Reviewing.start_thread(session, %{kind: :review}, "From elsewhere.")

      assert render(view) =~ "From elsewhere."
    end

    test "shows the Turn", %{view: view} do
      assert has_element?(view, "[data-turn]", "Your")
    end
  end
end
