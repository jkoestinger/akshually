defmodule AkshuallyWeb.SessionLiveTest do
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

  describe "a Session's page" do
    test "has the branch as its page title", %{conn: conn, session: session} do
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")

      assert has_element?(view, "h1.text-xl.font-semibold", session.branch)
    end

    test "names the repository under the title, muted", %{conn: conn, session: session} do
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")

      assert has_element?(view, ~s(h1 + p.text-sm[class~="text-base-content/70"]), session.repo)
    end

    test "lists the files of the Changeset, but renders none until it is near the viewport",
         %{conn: conn, session: session} do
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")

      html = render_async(view)

      assert html =~ "README.md"
      assert html =~ "notes.txt"
      assert has_element?(view, ~s([data-file="README.md"][data-state="waiting"]))
      refute has_element?(view, "[data-kind]")
    end

    test "lays the lines of a file out itself, not as daisyUI's image comparison",
         %{conn: conn, session: session} do
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
      render_async(view)

      render_hook(view, "near", %{"path" => "README.md"})
      render_async(view)

      assert has_element?(view, "#diffs .viewer-line")
      refute has_element?(view, "#diffs .diff")
    end

    test "renders a file once it is near the viewport", %{conn: conn, session: session} do
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
      render_async(view)

      render_hook(view, "near", %{"path" => "README.md"})
      render_async(view)

      assert has_element?(view, ~s([data-file="README.md"][data-state="shown"]))
      assert has_element?(view, ~s([data-kind="removed"]), "hello")
      assert has_element?(view, ~s([data-kind="added"]), "goodbye")
      assert has_element?(view, ~s([data-file="notes.txt"][data-state="waiting"]))
    end

    test "colours the lines by the language of the file", %{conn: conn, repo: repo} do
      TestRepo.write!(repo, "main.rs", "fn main() {}\n")
      {:ok, session} = Reviewing.request_review(repo)
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
      render_async(view)

      render_hook(view, "near", %{"path" => "main.rs"})
      render_async(view)

      assert has_element?(view, ~s([data-kind="added"] .l-keyword-function), "fn")
    end

    test "shows a file of an unknown language plain", %{conn: conn, session: session} do
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
      render_async(view)

      render_hook(view, "near", %{"path" => "notes.txt"})
      render_async(view)

      assert has_element?(view, ~s([data-kind="added"]), "a new file")
      refute has_element?(view, ~s([data-kind="added"] span))
    end

    test "keeps line numbers and +/- out of the text, so a copy has none",
         %{conn: conn, session: session} do
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
      render_async(view)
      render_hook(view, "near", %{"path" => "README.md"})
      render_async(view)

      [line] =
        view
        |> element(~s([data-kind="added"]))
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.text()
        |> List.wrap()

      assert line == "goodbye"
      assert has_element?(view, ~s([data-kind="added"][data-gutter]))
    end

    test "shows a placeholder for a binary file at once", %{conn: conn, repo: repo} do
      File.write!(Path.join(repo, "logo.bin"), <<0, 1, 2, 255, 0, 0>>)
      {:ok, session} = Reviewing.request_review(repo)
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")

      assert render_async(view) =~ "Binary file"
    end

    test "ignores a request to render a file that is not in the Changeset",
         %{conn: conn, session: session} do
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
      render_async(view)

      render_hook(view, "near", %{"path" => "../etc/passwd"})

      refute has_element?(view, "[data-kind]")
    end

    test "says so when the work changed nothing", %{conn: conn} do
      {:ok, session} = Reviewing.request_review(TestRepo.init!())
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")

      assert render_async(view) =~ "no changes"
    end

    test "Approve ends the Session with the Verdict", %{conn: conn, session: session} do
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")

      view |> element("button", "Approve") |> render_click()

      assert Reviewing.outcome(Reviewing.get_session!(session.id)) == :approved
      assert render(view) =~ "Approved"
      refute has_element?(view, "button", "Approve")
    end

    test "Close asks first, and Cancel keeps the Session as it was", %{
      conn: conn,
      session: session
    } do
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")

      view |> element("button", "Close") |> render_click()

      assert has_element?(
               view,
               "[data-confirm-end]",
               "Abandon this Session? The agent is told to stop."
             )

      assert Reviewing.outcome(Reviewing.get_session!(session.id)) == nil

      view |> element("[data-confirm-end] button", "Cancel") |> render_click()

      refute has_element?(view, "[data-confirm-end]")
      assert Reviewing.outcome(Reviewing.get_session!(session.id)) == nil
    end

    test "Approve with Drafts not yet handed over asks first, with their number", %{
      conn: conn,
      session: session
    } do
      {:ok, _} = Reviewing.start_thread(session, %{kind: :review}, "Why?")
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")

      view |> element("button", "Approve") |> render_click()

      assert has_element?(view, "[data-confirm-end]", "1 Draft")
      assert Reviewing.outcome(Reviewing.get_session!(session.id)) == nil

      view |> element("[data-confirm-end] button", "Approve") |> render_click()

      assert Reviewing.outcome(Reviewing.get_session!(session.id)) == :approved
    end

    test "the Approve Confirm banner does not set data-confirm, so phoenix_html raises no browser dialog",
         %{conn: conn, session: session} do
      {:ok, _} = Reviewing.start_thread(session, %{kind: :review}, "Why?")
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")

      view |> element("button", "Approve") |> render_click()

      assert has_element?(view, ~s([data-confirm-end="approve"]))
      refute has_element?(view, "[data-confirm]")
    end

    test "the Close Confirm banner does not set data-confirm, so phoenix_html raises no browser dialog",
         %{conn: conn, session: session} do
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")

      view |> element("button", "Close") |> render_click()

      assert has_element?(view, ~s([data-confirm-end="close"]))
      refute has_element?(view, "[data-confirm]")
    end

    test "an ended Session's Drafts can no longer be edited or discarded", %{
      conn: conn,
      session: session
    } do
      {:ok, _} = Reviewing.start_thread(session, %{kind: :review}, "Why?")
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
      assert has_element?(view, ~s([data-thread="T1"] button), "Edit")

      {:ok, _} = Reviewing.approve(session)

      assert has_element?(view, ~s([data-thread="T1"]), "Why?")
      refute has_element?(view, ~s([data-thread="T1"] button), "Edit")
      refute has_element?(view, ~s([data-thread="T1"] button), "Discard")
    end

    test "Approve is not offered during the agent's Turn", %{conn: conn, session: session} do
      {:ok, _} = Reviewing.start_thread(session, %{kind: :review}, "Why?")
      {:ok, _round} = Reviewing.hand_over_round(session)
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")

      refute has_element?(view, "button", "Approve")
      assert has_element?(view, "button", "Take the Turn back")
    end

    test "Close abandons the Session, telling the agent to stop", %{conn: conn, session: session} do
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")

      view |> element("button", "Close") |> render_click()
      view |> element("[data-confirm-end] button", "Abandon") |> render_click()

      assert Reviewing.outcome(Reviewing.get_session!(session.id)) == :abandoned
      assert render(view) =~ "Abandoned"
      refute has_element?(view, "button", "Approve")
      refute has_element?(view, "button", "Close")
    end

    test "shows an approval given elsewhere without a reload", %{conn: conn, session: session} do
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
      assert has_element?(view, "button", "Approve")

      {:ok, _} = Reviewing.approve(session)

      assert render(view) =~ "Approved"
      refute has_element?(view, "button", "Approve")
    end

    test "an unknown Session sends the human back to the list", %{conn: conn} do
      assert {:error, {:live_redirect, %{to: "/"}}} =
               live(conn, ~p"/sessions/#{Ash.UUID.generate()}")
    end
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

  describe "the Diff layout" do
    defp shown(conn, session, path \\ "README.md") do
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
      render_async(view)
      render_hook(view, "near", %{"path" => path})
      render_async(view)
      view
    end

    test "is stacked at first, each line carrying its side and number", %{
      conn: conn,
      session: session
    } do
      view = shown(conn, session)

      assert has_element?(view, ~s([data-layout="stacked"]))
      assert has_element?(view, ~s([data-kind="removed"][data-side="old"][data-line="1"]))
      assert has_element?(view, ~s([data-kind="added"][data-side="new"][data-line="1"]))
      refute has_element?(view, "[data-row]")
    end

    test "side by side puts the removed line on the left and the added line across from it", %{
      conn: conn,
      session: session
    } do
      view = shown(conn, session)

      view |> element("button", "Side by side") |> render_click()

      assert has_element?(view, ~s([data-layout="side_by_side"]))

      assert has_element?(
               view,
               ~s([data-row] [data-side="old"][data-kind="removed"]),
               "hello"
             )

      assert has_element?(view, ~s([data-row] [data-side="new"][data-kind="added"]), "goodbye")
      refute has_element?(view, ~s([data-side="old"][data-kind="added"]))
      refute has_element?(view, ~s([data-side="new"][data-kind="removed"]))
    end

    test "side by side keeps line numbers and +/- out of the copied text", %{
      conn: conn,
      session: session
    } do
      view = shown(conn, session)
      view |> element("button", "Side by side") |> render_click()

      text =
        view
        |> element(~s([data-side="new"][data-kind="added"]))
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.text()

      assert text == "goodbye"
    end

    test "leaves the old side empty for an added file", %{conn: conn, session: session} do
      view = shown(conn, session, "notes.txt")
      view |> element("button", "Side by side") |> render_click()

      assert has_element?(view, ~s([data-side="new"][data-kind="added"]), "a new file")
      refute has_element?(view, ~s([data-side="old"][data-kind="added"]))
      assert has_element?(view, ~s([data-side="old"][data-kind="empty"]))
    end

    test "is kept across a restart, and every Session follows it", %{
      conn: conn,
      session: session
    } do
      view = shown(conn, session)
      view |> element("button", "Side by side") |> render_click()
      other = TestRepo.init!()
      TestRepo.write!(other, "a.txt", "x\n")
      {:ok, other_session} = Reviewing.request_review(other)

      assert Akshually.Preferences.diff_layout() == :side_by_side

      reopened = shown(conn, session)
      assert has_element?(reopened, ~s([data-layout="side_by_side"]))
      elsewhere = shown(conn, other_session, "a.txt")
      assert has_element?(elsewhere, ~s([data-layout="side_by_side"]))
    end

    test "a Window open on another page follows a change of layout", %{
      conn: conn,
      session: session
    } do
      view = shown(conn, session)
      assert has_element?(view, ~s([data-layout="stacked"]))

      {:ok, _} = Akshually.Preferences.set_diff_layout(:side_by_side)

      assert render(view) =~ ~s(data-layout="side_by_side")
    end

    test "switching back shows the stacked lines again", %{conn: conn, session: session} do
      view = shown(conn, session)
      view |> element("button", "Side by side") |> render_click()

      view |> element("button", "Stacked") |> render_click()

      assert has_element?(view, ~s([data-layout="stacked"]))
      refute has_element?(view, "[data-row]")
    end
  end

  describe "what the Session page's markup holds in place" do
    @choice ~s(#diffs > div.join[role=group][aria-label="Diff layout"]:first-child)

    test "has the Diff layout choice first in the element whose hook hears its buttons", %{
      conn: conn,
      session: session
    } do
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
      render_async(view)

      assert has_element?(view, ~s(div#diffs[phx-hook$=".KeepPlace"]))

      for {layout, label} <- [{"stacked", "Stacked"}, {"side_by_side", "Side by side"}] do
        button =
          ~s(#{@choice} > button.btn.btn-sm.join-item[data-layout-choice="#{layout}"]) <>
            ~s([phx-click=layout][phx-value-layout="#{layout}"])

        assert has_element?(view, button, label)
      end
    end

    test "says which Diff layout is chosen on its button", %{conn: conn, session: session} do
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")

      render_async(view)

      assert has_element?(
               view,
               ~s(#{@choice} > [data-layout-choice=stacked][aria-pressed=true].btn-active)
             )

      assert has_element?(
               view,
               ~s(#{@choice} > [data-layout-choice=side_by_side][aria-pressed=false])
             )

      refute has_element?(view, ~s(#{@choice} > [data-layout-choice=side_by_side].btn-active))
    end

    test "has the pressed button of the Diff layout choice follow the choice", %{
      conn: conn,
      session: session
    } do
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
      render_async(view)

      view |> element(~s(#{@choice} > [data-layout-choice=side_by_side])) |> render_click()

      assert has_element?(
               view,
               ~s(#{@choice} > [data-layout-choice=side_by_side][aria-pressed=true].btn-active)
             )

      assert has_element?(view, ~s(#{@choice} > [data-layout-choice=stacked][aria-pressed=false]))
      refute has_element?(view, ~s(#{@choice} > [data-layout-choice=stacked].btn-active))
    end

    test "says the Changeset is being read until it is, beside the Diff layout choice", %{
      conn: conn,
      session: session
    } do
      {:ok, view, html} = live(conn, ~p"/sessions/#{session.id}")

      assert html =~ "Reading the changes"
      assert html =~ ~r/<span[^>]*class="loading loading-spinner"/

      refute render_async(view) =~ "Reading the changes"
      assert has_element?(view, @choice)
    end

    test "has each file of the Changeset directly in the element the hook reads", %{
      conn: conn,
      session: session
    } do
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
      render_async(view)

      assert has_element?(
               view,
               ~s(#diffs > section[id="section-README.md"][data-file="README.md"])
             )

      assert has_element?(view, ~s(#diffs > section[data-file="notes.txt"]))
    end

    test "says there are no changes directly under the Diff layout choice", %{conn: conn} do
      {:ok, session} = Reviewing.request_review(TestRepo.init!())
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
      render_async(view)

      assert has_element?(view, "#{@choice} + p", "There are no changes to review.")
      refute has_element?(view, "#diffs [data-file]")
    end

    test "has General before the diff, with the button that starts a Comment on the Review", %{
      conn: conn,
      session: session
    } do
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")

      assert has_element?(view, "section#general ~ div#diffs")
      assert has_element?(view, "section#general > h2", "General")

      assert has_element?(
               view,
               "section#general > div > button[phx-click=comment_on_review]",
               "Comment on the Review"
             )

      refute has_element?(view, "#outdated")
    end

    test "has a Thread on the Review directly in General, and its edit form there", %{
      conn: conn,
      session: session
    } do
      {:ok, _} = Reviewing.start_thread(session, %{kind: :review}, "Why?")
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")

      assert has_element?(view, ~s(section#general > article[data-thread="T1"]), "Why?")

      view |> element(~s([data-thread="T1"] button), "Edit") |> render_click()

      assert has_element?(
               view,
               ~s(section#general > [data-thread="T1"] form[id^="edit-"][phx-submit=save_comment])
             )
    end

    test "offers no Comment on the Review once the Session ended", %{conn: conn, session: session} do
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
      {:ok, _} = Reviewing.approve(session)

      assert has_element?(view, "section#general")
      refute has_element?(view, "[phx-click=comment_on_review]")
    end

    test "has the header's buttons send what the page hears on the human's Turn", %{
      conn: conn,
      session: session
    } do
      {:ok, _} = Reviewing.start_thread(session, %{kind: :review}, "Why?")

      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")

      assert has_element?(view, "span.badge.badge-outline[data-turn=human]", "Your Turn")
      assert has_element?(view, "button.btn[phx-click=hand_over_round]", "Hand over 1 Draft")
      assert has_element?(view, "button.btn[phx-click=ask_close]", "Close")
      assert has_element?(view, "button.btn.btn-primary[phx-click=ask_approve]", "Approve")
      refute has_element?(view, "[phx-click=take_turn_back]")
      refute has_element?(view, "[phx-click=open_publish]")
    end

    test "has the header's buttons send what the page hears on the agent's Turn", %{
      conn: conn,
      session: session
    } do
      {:ok, _} = Reviewing.start_thread(session, %{kind: :review}, "Why?")
      {:ok, _round} = Reviewing.hand_over_round(session)

      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")

      assert has_element?(view, "span.badge.badge-outline[data-turn=agent]", "Agent's Turn")
      assert has_element?(view, "button.btn[phx-click=take_turn_back]", "Take the Turn back")
      assert has_element?(view, "button.btn[phx-click=ask_close]", "Close")
      refute has_element?(view, "[phx-click=hand_over_round]")
      refute has_element?(view, "[phx-click=ask_approve]")
    end

    test "says the next Round takes the Comments written while a local Session waits", %{
      conn: conn,
      session: session
    } do
      {:ok, _} = Reviewing.start_thread(session, %{kind: :review}, "Why?")
      {:ok, _round} = Reviewing.hand_over_round(session)

      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")

      assert has_element?(
               view,
               "p.alert.alert-info.alert-soft[data-waiting]",
               "You can go on writing Comments: they go with the next Round."
             )
    end

    test "has the header's buttons gone once the Session ended, its Ending in their place", %{
      conn: conn,
      session: session
    } do
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
      {:ok, _} = Reviewing.approve(session)

      assert has_element?(view, "h1", session.branch)
      refute has_element?(view, "[data-turn]")
      refute has_element?(view, "[phx-click=ask_close]")
      assert has_element?(view, ".badge", "Approved")
    end
  end
end
