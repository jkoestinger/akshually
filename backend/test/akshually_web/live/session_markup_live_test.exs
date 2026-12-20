defmodule AkshuallyWeb.SessionMarkupLiveTest do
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
