defmodule AkshuallyWeb.ConversationLiveTest do
  # Replies, Resolved and the Turn in the Window, with the agent's side through the domain
  # (what the socket calls).
  use AkshuallyWeb.ConnCase

  alias Akshually.Reviewing
  alias Akshually.TestRepo

  setup %{conn: conn} do
    repo = TestRepo.init!()
    TestRepo.write!(repo, "lib.rs", "fn a() {}\nfn b() {}\n")
    {:ok, session} = Reviewing.request_review(repo)
    {:ok, thread} = Reviewing.start_thread(session, %{kind: :review}, "Add a changelog entry.")
    {:ok, round} = Reviewing.hand_over_round(session)
    {:ok, _} = Reviewing.acknowledge_round(round)
    {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
    render_async(view)
    {:ok, repo: repo, session: session, thread: thread, view: view}
  end

  defp agent_turn_over(session),
    do: {:ok, _} = Reviewing.give_turn_to_human(Reviewing.get_session!(session.id))

  @t1 ~s([data-thread="T1"])

  describe "a Comment in a local Thread" do
    test "is drawn as markdown, with raw HTML dropped", %{view: view, session: session} do
      {:ok, _} =
        Reviewing.start_thread(
          session,
          %{kind: :review},
          "Use **bold** here <script>alert(1)</script>, see [docs](https://example.com)."
        )

      render_async(view)

      assert has_element?(view, "#general .markdown strong", "bold")
      assert has_element?(view, ~s(#general .markdown a[href="https://example.com"]), "docs")
      refute render(view) =~ "<script>alert"
    end
  end

  describe "a sent Comment" do
    test "ends at its text, with no row for a badge and links", %{view: view, thread: thread} do
      [comment] = Ash.load!(thread, :comments).comments

      assert has_element?(view, "#comment-#{comment.id} .markdown", "Add a changelog entry.")
      refute has_element?(view, "#comment-#{comment.id} .flex")
    end

    test "leaves the row of a Draft next to it", %{view: view, thread: thread} do
      {:ok, _} = Reviewing.reply_in_thread(thread, "A draft reply.")
      render_async(view)

      assert has_element?(view, "#general .flex .badge", "Draft")
    end
  end

  describe "an id the page no longer has" do
    test "says so instead of crashing, for a Comment and for a Thread", %{view: view} do
      gone = Ash.UUID.generate()

      for {event, params} <- [
            {"discard_comment", %{"id" => gone}},
            {"keep_comment", %{"id" => gone}},
            {"save_comment", %{"_id" => gone, "body" => "x"}},
            {"resolve", %{"id" => gone}},
            {"reopen", %{"id" => gone}},
            {"reply", %{"thread" => gone, "body" => "x"}}
          ] do
        assert render_hook(view, event, params) =~ "is no longer there"
        assert Process.alive?(view.pid)
      end
    end
  end

  describe "the human in a Thread" do
    test "replies, and the reply is a Draft that goes with the next Round", %{
      view: view,
      session: session
    } do
      agent_turn_over(session)

      view |> element("#reply-T1") |> render_submit(%{body: "Where, exactly?"})

      assert has_element?(view, "#{@t1} p", "Where, exactly?")
      assert has_element?(view, "#{@t1} .badge", "Draft")
      assert has_element?(view, "button", "Hand over 1 Draft")
    end

    test "can't reply with nothing to say", %{view: view, session: session} do
      agent_turn_over(session)

      html = view |> element("#reply-T1") |> render_submit(%{body: "  "})

      assert html =~ "can&#39;t be empty"
      refute has_element?(view, "#{@t1} .badge", "Draft")
    end

    test "has no reply or resolve in a Thread that is still all Drafts", %{
      view: view,
      session: session
    } do
      agent_turn_over(session)
      view |> element("button", "Comment on the Review") |> render_click()
      view |> element("#composer") |> render_submit(%{body: "Second"})

      refute has_element?(view, ~s(#reply-T2))
      refute has_element?(view, ~s([data-thread="T2"] button), "Resolve")
    end

    test "resolves a Thread: it collapses, and expands again", %{view: view, session: session} do
      agent_turn_over(session)

      view |> element("#{@t1} button", "Resolve") |> render_click()

      assert has_element?(
               view,
               "details#resolved-T1:not([open]) summary .badge-success",
               "Resolved by you"
             )

      assert has_element?(view, "details#resolved-T1 p", "Add a changelog entry.")
      assert Reviewing.threads(session) |> hd() |> Map.fetch!(:resolved_by) == :human
    end

    test "reopens a Resolved Thread, which then waits to be handed over", %{
      view: view,
      session: session
    } do
      agent_turn_over(session)
      view |> element("#{@t1} button", "Resolve") |> render_click()

      view |> element("#{@t1} button", "Reopen") |> render_click()

      refute has_element?(view, "details#resolved-T1")
      assert has_element?(view, "#{@t1} button", "Resolve")
      assert has_element?(view, "button", "Hand over 1")
    end

    test "sees the Reopened Badge at its full colour in the Thread's muted header", %{
      view: view,
      session: session
    } do
      agent_turn_over(session)
      view |> element("#{@t1} button", "Resolve") |> render_click()

      view |> element("#{@t1} button", "Reopen") |> render_click()

      assert has_element?(view, ~s(#{@t1} header > span[class~="text-base-content/70"]), "T1")
      assert has_element?(view, "#{@t1} header > .badge", "Reopened")
      refute has_element?(view, ~s(.badge[class~="text-base-content/70"]))
      refute has_element?(view, ~s([class~="text-base-content/70"] .badge))
      refute has_element?(view, ~s([class*="opacity-"] .badge))
    end
  end

  describe "the agent in a Thread" do
    test "its reply shows at once, as no Draft", %{view: view, repo: repo, session: session} do
      {:ok, _} = Reviewing.agent_reply(repo, "T1", "Added.")

      assert has_element?(view, "#{@t1} p", "Added.")
      refute has_element?(view, "#{@t1} .badge", "Draft")
      refute has_element?(view, "button", "Hand over")
      assert Reviewing.turn(Reviewing.get_session!(session.id)) == :agent
    end

    test "resolving shows at once, the Thread collapsed", %{view: view, repo: repo} do
      {:ok, _} = Reviewing.agent_resolve(repo, "T1")

      assert has_element?(
               view,
               "details#resolved-T1:not([open]) summary .badge-success",
               "Resolved by the agent"
             )
    end
  end

  describe "the Turn" do
    test "says the Window waits for the agent, who has it", %{view: view} do
      assert has_element?(view, "[data-turn=agent]")
      assert has_element?(view, "[data-waiting]", "Waiting for the agent")
    end

    test "is the human's once the agent asks for review again", %{view: view, session: session} do
      agent_turn_over(session)

      refute has_element?(view, "[data-waiting]")
      refute has_element?(view, "button", "Take the Turn back")
    end

    test "can be taken back while the agent works", %{view: view, session: session} do
      view |> element("button", "Take the Turn back") |> render_click()

      assert Reviewing.turn(Reviewing.get_session!(session.id)) == :human
      assert has_element?(view, "[data-turn=human]")
      refute has_element?(view, "[data-waiting]")
    end

    test "lets the human start Threads and write Comments meanwhile, for the next Round", %{
      view: view,
      session: session
    } do
      view |> element("button", "Comment on the Review") |> render_click()
      view |> element("#composer") |> render_submit(%{body: "Meanwhile…"})

      assert has_element?(view, ~s([data-thread="T2"] .badge), "Draft")
      refute has_element?(view, "button", "Hand over")

      view |> element("button", "Take the Turn back") |> render_click()

      assert has_element?(view, "button", "Hand over 1 Draft")
      assert Reviewing.turn(Reviewing.get_session!(session.id)) == :human
    end

    test "withdraws the changes since a Round the agent never got, back to everything", %{
      conn: conn
    } do
      repo = TestRepo.init!()
      TestRepo.write!(repo, "lib.rs", "fn a() {}\n")
      {:ok, session} = Reviewing.request_review(repo)
      {:ok, _} = Reviewing.start_thread(session, %{kind: :review}, "Why?")
      {:ok, _round} = Reviewing.hand_over_round(session)
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
      render_async(view)
      view |> element(~s(button[phx-value-view="since_last_round"])) |> render_click()
      assert has_element?(view, ~s(button[phx-value-view="full"][aria-pressed="false"]))

      view |> element("button", "Take the Turn back") |> render_click()

      refute has_element?(view, ~s([aria-label="Changes shown"]))
      assert render_async(view) =~ "lib.rs"
      assert Reviewing.last_round_tree(session) == nil
    end

    test "offers neither reply nor taking back once the Session ended", %{
      view: view,
      session: session
    } do
      {:ok, _} = Reviewing.approve(session)

      refute has_element?(view, "#reply-T1")
      refute has_element?(view, "button", "Resolve")
      refute has_element?(view, "button", "Take the Turn back")
    end
  end
end
