defmodule AkshuallyWeb.SidebarTest do
  use AkshuallyWeb.ConnCase

  alias Akshually.Poll
  alias Akshually.Reviewing
  alias Akshually.TestRepo

  defp open_session! do
    {:ok, session} = Reviewing.request_review(TestRepo.init!())
    session
  end

  # The agent's Turn: the human handed a Round over.
  defp agent_turn!(session) do
    {:ok, _thread} = Reviewing.start_thread(session, %{kind: :review}, "Why?")
    {:ok, _round} = Reviewing.hand_over_round(session)
    session
  end

  defp row(session), do: ~s(#sidebar a[data-session="#{session.id}"])
  defp marked(session), do: row(session) <> ~s([data-attention="true"])

  # The pages hear of a change a moment after it is made.
  defp eventually(view, what, fun), do: Poll.until(what, fn -> fun.(render(view)) end)

  describe "the rows" do
    test "name the repository, the branch and whose Turn it is, and picking one shows it",
         %{conn: conn} do
      one = open_session!()
      two = open_session!()
      {:ok, view, _html} = live(conn, ~p"/sessions/#{one.id}")

      assert has_element?(view, row(one), one.branch)
      assert has_element?(view, row(one), one.repo)
      assert has_element?(view, row(two), "Your Turn")

      view |> element(row(two)) |> render_click()
      assert_redirect(view, ~p"/sessions/#{two.id}")
    end

    test "lay out the name, the detail line and the badges in the link", %{conn: conn} do
      one = open_session!()
      {:ok, view, _html} = live(conn, ~p"/sessions/#{one.id}")

      assert has_element?(
               view,
               ~s(#sidebar li > a[data-session="#{one.id}"][data-attention=false] > span.flex.flex-col > span.truncate.font-medium)
             )

      assert has_element?(view, ~s(#{row(one)} > span.flex-col > span.truncate.text-xs), one.repo)
      assert has_element?(view, ~s(#{row(one)} > span.badge.badge-outline.badge-sm), "Your Turn")
    end

    test "say when it is the agent's Turn", %{conn: conn} do
      one = agent_turn!(open_session!())
      {:ok, view, _html} = live(conn, ~p"/sessions/#{one.id}")

      assert has_element?(view, row(one), "Agent's Turn")
    end

    test "mute the detail line of a Session that is not shown", %{conn: conn} do
      one = open_session!()
      two = open_session!()

      {:ok, view, _html} = live(conn, ~p"/sessions/#{one.id}")

      assert has_element?(view, ~s(#{row(two)} span[class~="text-base-content/70"]), two.repo)
      refute has_element?(view, ~s(#{row(two)} [class*="opacity-"]))
    end

    test "dim the detail line of the shown Session, whose fill the muted colour does not read on",
         %{conn: conn} do
      one = open_session!()

      {:ok, view, _html} = live(conn, ~p"/sessions/#{one.id}")

      assert has_element?(view, ~s(#{row(one)}.menu-active span.opacity-70), one.repo)
      refute has_element?(view, ~s(#{row(one)} [class~="text-base-content/70"]))
    end
  end

  describe "attention" do
    test "marks a Session that becomes the human's Turn while another is shown, until it is opened",
         %{conn: conn} do
      one = open_session!()
      two = agent_turn!(open_session!())
      {:ok, view, _html} = live(conn, ~p"/sessions/#{one.id}")
      refute has_element?(view, marked(two))

      {:ok, _} = Reviewing.give_turn_to_human(two)
      eventually(view, "the mark", &(&1 =~ ~s(data-attention="true")))
      assert has_element?(view, marked(two), "Needs you")

      {:ok, opened, _html} = live(conn, ~p"/sessions/#{two.id}")
      refute has_element?(opened, marked(two))
      {:ok, again, _html} = live(conn, ~p"/sessions/#{one.id}")
      refute has_element?(again, marked(two))
    end

    test "is not given to the Session that is shown", %{conn: conn} do
      one = agent_turn!(open_session!())
      {:ok, view, _html} = live(conn, ~p"/sessions/#{one.id}")

      {:ok, _} = Reviewing.give_turn_to_human(one)
      eventually(view, "the Turn", &(&1 =~ "Your Turn"))

      refute has_element?(view, marked(one))
    end
  end

  describe "Sessions coming and going" do
    test "a new Session appears without a reload", %{conn: conn} do
      one = open_session!()
      {:ok, view, _html} = live(conn, ~p"/sessions/#{one.id}")

      two = open_session!()

      eventually(view, "the new row", &(&1 =~ two.id))
      assert has_element?(view, row(two))
    end

    test "a Session whose end the agent got leaves the sidebar", %{conn: conn} do
      one = open_session!()
      two = open_session!()
      {:ok, view, _html} = live(conn, ~p"/sessions/#{one.id}")
      {:ok, ended} = Reviewing.approve(two)
      assert has_element?(view, row(two)) or render(view) =~ two.id

      {:ok, _} = Reviewing.acknowledge(ended)

      eventually(view, "the row to go", &(not (&1 =~ two.id)))
    end

    test "the Session shown going gives way to another", %{conn: conn} do
      one = open_session!()
      two = open_session!()
      {:ok, view, _html} = live(conn, ~p"/sessions/#{one.id}")
      {:ok, ended} = Reviewing.approve(one)

      {:ok, _} = Reviewing.acknowledge(ended)

      assert_redirect(view, ~p"/sessions/#{two.id}")
    end

    test "the last Session shown going gives way to the empty Window", %{conn: conn} do
      one = open_session!()
      {:ok, view, _html} = live(conn, ~p"/sessions/#{one.id}")
      {:ok, ended} = Reviewing.approve(one)

      {:ok, _} = Reviewing.acknowledge(ended)

      assert_redirect(view, "/")
    end
  end

  describe "the empty Window" do
    test "says how to start a Review", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/")

      assert html =~ "akshually review"
      assert html =~ "akshually agent-help"
    end

    test "has the page title of a Session's page", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")

      assert has_element?(view, "h1.text-xl.font-semibold", "Akshually")
      refute has_element?(view, ".text-2xl")
    end

    test "shows the Session that opens", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")

      session = open_session!()

      assert_redirect(view, ~p"/sessions/#{session.id}")
    end

    test "shows a Session at once when there is one", %{conn: conn} do
      session = open_session!()

      assert {:error, {:live_redirect, %{to: to}}} = live(conn, ~p"/")
      assert to == ~p"/sessions/#{session.id}"
    end
  end

  describe "collapsing" do
    test "says that the sidebar is open and that its button collapses it", %{conn: conn} do
      one = open_session!()

      {:ok, view, _html} = live(conn, ~p"/sessions/#{one.id}")

      assert has_element?(
               view,
               ".drawer.drawer-open > input#sidebar-toggle.drawer-toggle[type=checkbox]"
             )

      assert has_element?(
               view,
               ~s(button#sidebar-collapse[phx-click=toggle_sidebar][aria-label="Collapse the sidebar"][aria-expanded=true])
             )

      assert has_element?(
               view,
               ~s(.drawer-side > aside#sidebar[aria-label=Sessions] li.menu-title),
               "Sessions"
             )
    end

    test "says that the sidebar is collapsed and that its button shows it", %{conn: conn} do
      one = open_session!()
      {:ok, view, _html} = live(conn, ~p"/sessions/#{one.id}")

      view |> element("#sidebar-collapse") |> render_click()

      assert has_element?(view, ".drawer:not(.drawer-open)")

      assert has_element?(
               view,
               ~s(#sidebar-collapse[aria-label="Show the sidebar"][aria-expanded=false])
             )

      # The Window remembers that it is collapsed beyond this test: open it again for the next one.
      view |> element("#sidebar-collapse") |> render_click()
    end

    test "hides the rows, and stays collapsed on the next page", %{conn: conn} do
      one = open_session!()
      {:ok, view, _html} = live(conn, ~p"/sessions/#{one.id}")
      assert has_element?(view, "#sidebar")

      view |> element("#sidebar-collapse") |> render_click()
      refute has_element?(view, "#sidebar")

      {:ok, next, _html} = live(conn, ~p"/sessions/#{one.id}")
      refute has_element?(next, "#sidebar")

      next |> element("#sidebar-collapse") |> render_click()
      assert has_element?(next, "#sidebar")
    end
  end
end
