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
end
