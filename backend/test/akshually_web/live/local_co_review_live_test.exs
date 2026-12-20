defmodule AkshuallyWeb.LocalCoReviewLiveTest do
  # What the human sees and does in a co-review of local work, and how the sidebar treats a
  # Session that is still the agent's Turn.
  use AkshuallyWeb.ConnCase

  alias Akshually.Poll
  alias Akshually.Reviewing
  alias Akshually.TestRepo

  setup do
    repo = TestRepo.init!()
    TestRepo.write!(repo, "lib.rs", "fn a() {}\nfn b() {}\n")
    {:ok, repo: repo}
  end

  defp co_review!(repo) do
    {:ok, _thread} = Reviewing.agent_draft_local(repo, %{kind: :review}, "Small and clear.")
    session = List.first(Reviewing.list_sessions!())
    Reviewing.agent_asks_for_review(session)
    Reviewing.get_session!(session.id)
  end

  test "offers no Approve and no Publish, only Close", %{conn: conn, repo: repo} do
    session = co_review!(repo)

    {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")

    refute has_element?(view, "button", "Approve")
    refute has_element?(view, "button", "Publish")
    assert has_element?(view, "button", "Close")
  end

  test "Close ends it as Closed, not Abandoned", %{conn: conn, repo: repo} do
    session = co_review!(repo)
    {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")

    view |> element("button", "Close") |> render_click()
    view |> element("[data-confirm-end] button", "Close Session") |> render_click()

    assert Reviewing.outcome(Reviewing.get_session!(session.id)) == :closed
    assert render(view) =~ "Closed"
    refute render(view) =~ "Abandoned"
  end

  describe "the sidebar" do
    test "does not pull an idle Window into a Session that is the agent's Turn", %{
      conn: conn,
      repo: repo
    } do
      {:ok, view, _html} = live(conn, ~p"/")

      {:ok, _thread} = Reviewing.agent_draft_local(repo, %{kind: :review}, "Small and clear.")
      # The page decides whether to move in the same step that lists the Session: once the
      # sidebar lists it, the page has made its decision.
      Poll.until("the sidebar to list the Session", fn ->
        render(view) =~ "Agent&#39;s Turn"
      end)

      refute_redirected(view)
      assert render(view) =~ "There is nothing to review"
    end

    test "opening the Window leaves a Session that is the agent's Turn alone", %{
      conn: conn,
      repo: repo
    } do
      {:ok, _thread} = Reviewing.agent_draft_local(repo, %{kind: :review}, "Small and clear.")

      {:ok, _view, html} = live(conn, ~p"/")

      assert html =~ "There is nothing to review"
    end

    test "shows the Session once the agent asks for review", %{conn: conn, repo: repo} do
      {:ok, view, _html} = live(conn, ~p"/")
      {:ok, _thread} = Reviewing.agent_draft_local(repo, %{kind: :review}, "Small and clear.")
      session = List.first(Reviewing.list_sessions!())

      Reviewing.agent_asks_for_review(session)

      assert_redirect(view, ~p"/sessions/#{session.id}")
    end
  end
end
