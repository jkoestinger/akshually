defmodule AkshuallyWeb.WalkthroughRoundsLiveTest do
  use AkshuallyWeb.ConnCase

  alias Akshually.Reviewing
  alias Akshually.TestRepo

  setup do
    repo = TestRepo.init!()

    TestRepo.write!(
      repo,
      "lib/auth.ex",
      """
      defmodule Auth do
        def verify(token) do
          token != ""
        end
      end
      """
    )

    {:ok, {session, _walkthrough}} =
      Reviewing.open_walkthrough(repo, %{
        "title" => "Auth flow",
        "steps" => [
          %{
            "id" => "intro",
            "title" => "Overview",
            "body" => "High-level flow."
          },
          %{
            "id" => "verify",
            "title" => "Token check",
            "body" => "Checks the token.",
            "pointers" => [
              %{
                "kind" => "file",
                "path" => "lib/auth.ex",
                "start_line" => 2,
                "end_line" => 4
              }
            ]
          }
        ]
      })

    {:ok, repo: repo, session: session}
  end

  test "creates Walkthrough, Step, and Step-line Threads, hands over a Round, takes Turn back, and replies/resolves/reopens",
       %{conn: conn, session: session} do
    {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")

    # 1. Walkthrough-level Thread
    view |> element("button", "Comment on Walkthrough") |> render_click()
    assert has_element?(view, "#composer", "New Thread on Walkthrough W1")

    view
    |> form("#composer", %{body: "Could we add a diagram?"})
    |> render_submit()

    assert has_element?(view, "[data-thread='T1'][data-anchor-kind='walkthrough']")
    assert has_element?(view, "[data-thread='T1']", "Could we add a diagram?")

    # 2. Step-level Thread on intro
    view |> element("button", "Comment on Step") |> render_click()
    assert has_element?(view, "#composer", "New Thread on Walkthrough W1, Step intro")

    view
    |> form("#composer", %{body: "What triggers this flow?"})
    |> render_submit()

    assert has_element?(view, "[data-thread='T2'][data-anchor-kind='step']")
    assert has_element?(view, "[data-thread='T2']", "What triggers this flow?")

    # 3. Step-code-line Thread on verify step
    view |> element("[data-step-nav='next']") |> render_click()
    _ = render_async(view)
    view |> element("[data-pointer='0'] [data-step-line='2']") |> render_click()

    assert has_element?(
             view,
             "#composer",
             "New Thread on Walkthrough W1, Step verify, lib/auth.ex line 2"
           )

    view
    |> form("#composer", %{body: "Is empty string enough?"})
    |> render_submit()

    assert has_element?(view, "[data-thread='T3'][data-anchor-kind='step_lines']")
    assert has_element?(view, "[data-thread='T3']", "Is empty string enough?")

    # 4. Hand over Round
    view |> element("button", "Hand over 3 Drafts") |> render_click()
    assert has_element?(view, "[data-turn='agent']", "Agent's Turn")
    assert has_element?(view, "[data-waiting]", "they go with the next Round.")

    # 5. Take the Turn back
    view |> element("button", "Take the Turn back") |> render_click()
    assert has_element?(view, "[data-turn='human']", "Your Turn")
    assert has_element?(view, "button", "Hand over 3 Drafts")

    # 6. Hand over again, agent replies & gives turn back, human replies, resolves, reopens
    view |> element("button", "Hand over 3 Drafts") |> render_click()
    round = Reviewing.pending_round(session)
    {:ok, _} = Reviewing.acknowledge_round(round)
    {:ok, _} = Reviewing.agent_reply_in_session(session.id, "T3", "We also check length.")
    {:ok, _} = Reviewing.give_turn_to_human(session)

    assert has_element?(view, "[data-thread='T3']", "We also check length.")

    view
    |> form("#reply-T3", %{body: "Makes sense, thanks!"})
    |> render_submit()

    assert has_element?(view, "[data-thread='T3']", "Makes sense, thanks!")

    view |> element("[data-thread='T3'] button", "Resolve") |> render_click()
    assert has_element?(view, "[data-thread='T3']", "Resolved")

    view |> element("[data-thread='T3'] button", "Reopen") |> render_click()
    assert has_element?(view, "[data-thread='T3']", "Reopened")
  end

  test "updates Steps live on revision, keeping surviving Step Threads attached and showing deleted Step Threads in Outdated",
       %{conn: conn, session: session} do
    {:ok, _} =
      Reviewing.start_thread(
        session,
        %{kind: :step, walkthrough: "W1", step: "intro"},
        "Question on deleted step"
      )

    {:ok, _} =
      Reviewing.start_thread(
        session,
        %{kind: :step, walkthrough: "W1", step: "verify"},
        "Question on kept step"
      )

    {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")

    assert {:ok, _} =
             Reviewing.update_walkthrough(session, %{
               "title" => "Auth flow (revised)",
               "steps" => [
                 %{
                   "id" => "verify",
                   "title" => "Token check (v2)",
                   "body" => "Updated body.",
                   "pointers" => [
                     %{
                       "kind" => "file",
                       "path" => "lib/auth.ex",
                       "start_line" => 2,
                       "end_line" => 4
                     }
                   ]
                 }
               ]
             })

    assert has_element?(view, "h1", "Auth flow (revised)")
    assert has_element?(view, "#walkthrough-step h2", "Token check (v2)")
    assert has_element?(view, "#walkthrough-step [data-thread='T2']", "Question on kept step")
    assert has_element?(view, "#outdated [data-thread='T1'] [data-outdated]", "Outdated")
    assert has_element?(view, "#outdated [data-thread='T1']", "Overview")
  end

  test "shows Outdated badge and captured excerpt when referenced lines move", %{
    conn: conn,
    repo: repo,
    session: session
  } do
    TestRepo.write!(
      repo,
      "lib/auth.ex",
      """
      # Inserted header
      # Another header
      defmodule Auth do
        def verify(token) do
          token != ""
        end
      end
      """
    )

    {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
    view |> element("[data-step-nav='next']") |> render_click()
    _ = render_async(view)

    assert has_element?(view, "[data-pointer='0'] [data-outdated]", "Outdated")
    assert has_element?(view, "[data-pointer='0']", "def verify(token) do")
  end
end
