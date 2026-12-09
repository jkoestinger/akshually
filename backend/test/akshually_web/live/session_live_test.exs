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

  describe "the Window's list of Sessions" do
    test "links to each open Session", %{conn: conn, session: session} do
      {:ok, view, _html} = live(conn, ~p"/")

      assert has_element?(view, ~s(a[href="/sessions/#{session.id}"]), "main")
    end

    test "says how to start a Review when there is none", %{conn: conn} do
      Akshually.DataCase.empty_tables()

      {:ok, _view, html} = live(conn, ~p"/")

      assert html =~ "akshually review"
    end

    test "gains a Session that opens while it is shown, without a reload", %{conn: conn} do
      Akshually.DataCase.empty_tables()
      {:ok, view, _html} = live(conn, ~p"/")
      other = TestRepo.init!()

      {:ok, session} = Reviewing.request_review(other)

      assert render(view) =~ ~s(/sessions/#{session.id})
    end
  end

  describe "a Session's page" do
    test "shows the Changeset as a plain diff", %{conn: conn, session: session} do
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")

      html = render_async(view)

      assert html =~ "README.md"
      assert html =~ "notes.txt"
      assert has_element?(view, ~s([data-kind="removed"]), "hello")
      assert has_element?(view, ~s([data-kind="added"]), "goodbye")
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

    test "Close abandons the Session, telling the agent to stop", %{conn: conn, session: session} do
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")

      view |> element("button", "Close") |> render_click()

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
end
