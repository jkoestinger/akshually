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

  describe "what a Thread's markup holds in place" do
    test "is an article named by its id, with its header before its Comments", %{
      view: view,
      thread: thread
    } do
      [comment] = comments(thread)

      assert has_element?(view, ~s(article#thread-#{thread.id}[data-thread="T1"]))
      assert has_element?(view, ~s(#{@t1} > header), "T1")
      assert has_element?(view, ~s(#{@t1} > [data-author="human"]#comment-#{comment.id}))
      refute has_element?(view, ~s(#{@t1} > details))
    end

    test "has a Comment in a wrapper of its own, whose text is a Markdown body", %{
      view: view,
      thread: thread
    } do
      [comment] = comments(thread)
      box = ~s(#{@t1} > div#comment-#{comment.id}[data-author="human"].mt-1)

      assert has_element?(view, "#{box} > div > div.markdown.break-words > p", "Add a changelog")
      refute has_element?(view, "#{box} p.font-semibold")
    end

    test "labels the agent's Comment, and only that", %{view: view, repo: repo} do
      {:ok, _} = Reviewing.agent_reply(repo, "T1", "Added.")

      agent = ~s(#{@t1} [data-author="agent"])
      assert has_element?(view, "#{agent} p.text-xs.font-semibold", "Agent")
      assert has_element?(view, "#{agent} .markdown", "Added.")
      refute has_element?(view, ~s(#{@t1} [data-author="human"] p.font-semibold))
    end

    test "has its reply form hold the field the page's keys send, and the buttons", %{
      view: view,
      session: session,
      thread: thread
    } do
      agent_turn_over(session)

      form = "#{@t1} form#reply-T1[phx-submit=reply]"

      assert has_element?(
               view,
               ~s(#{form} > input[type=hidden][name=thread][value="#{thread.id}"])
             )

      assert has_element?(
               view,
               ~s|#{form} > textarea[data-enter-sends][name=body][rows="2"][placeholder="Reply (markdown)"]|
             )

      assert has_element?(view, ~s(#{form} button[type=submit].btn-primary), "Reply")

      assert has_element?(
               view,
               ~s(#{form} button[phx-click=resolve][phx-value-id="#{thread.id}"]),
               "Resolve"
             )

      refute has_element?(view, "#{form} button[phx-click=reopen]")
    end

    test "has the reply form of a Resolved Thread offer Reopen, inside the details", %{
      view: view,
      session: session,
      thread: thread
    } do
      agent_turn_over(session)
      view |> element("#{@t1} button", "Resolve") |> render_click()

      form = "#{@t1} > details#resolved-T1 form#reply-T1"

      assert has_element?(
               view,
               ~s(#{form} button[phx-click=reopen][phx-value-id="#{thread.id}"]),
               "Reopen"
             )

      refute has_element?(view, "#{form} button[phx-click=resolve]")
      assert has_element?(view, "#{@t1} > details#resolved-T1[phx-mounted]")
      assert has_element?(view, "#{@t1} > details > summary.cursor-pointer .badge-success")
      refute has_element?(view, "#{@t1} > form")
    end

    test "has the Comment on the Review's composer hold the field the page's keys send", %{
      view: view
    } do
      view |> element("button", "Comment on the Review") |> render_click()

      form = "section#general > form#composer[phx-submit=start_thread]"
      assert has_element?(view, "#{form} > p", "New Thread on whole Review")

      assert has_element?(
               view,
               ~s|#{form} > textarea[data-enter-sends][name=body][rows="3"][placeholder="Write a Comment (markdown)"][phx-mounted*=focus]|
             )

      assert has_element?(view, "#{form} button[type=submit].btn-primary", "Comment")

      assert has_element?(
               view,
               "#{form} button[type=button][phx-click=cancel_composer]",
               "Cancel"
             )

      assert has_element?(view, "#{form}.my-1.rounded-box.border-primary.p-3.font-sans.text-sm")

      view |> element("#composer button", "Cancel") |> render_click()
      refute has_element?(view, "#composer")
    end

    test "has a Draft's edit form hold the field the page's keys send, and Cancel", %{
      view: view,
      session: session,
      thread: thread
    } do
      agent_turn_over(session)
      {:ok, _} = Reviewing.reply_in_thread(thread, "A draft reply.")
      render_async(view)

      view |> element("#{@t1} button", "Edit") |> render_click()

      [_sent, draft] = comments(thread)
      form = "#{@t1} form#edit-#{draft.id}[phx-submit=save_comment]"
      assert has_element?(view, ~s(#{form} > input[type=hidden][name=_id][value="#{draft.id}"]))

      assert has_element?(
               view,
               ~s(#{form} > textarea[data-enter-sends][name=body][rows="3"]),
               "A draft reply."
             )

      assert has_element?(view, "#{form} button[type=submit].btn-primary", "Save")
      refute has_element?(view, "#{@t1} #comment-#{draft.id} button", "Edit")

      view |> element("#{form} button[phx-click=cancel_edit]", "Cancel") |> render_click()

      refute has_element?(view, "form[id^=edit-]")
      assert has_element?(view, "#{@t1} #comment-#{draft.id} p", "A draft reply.")
    end

    test "has a Draft's edit form save what was written", %{
      view: view,
      session: session,
      thread: thread
    } do
      agent_turn_over(session)
      {:ok, _} = Reviewing.reply_in_thread(thread, "A draft reply.")
      render_async(view)
      view |> element("#{@t1} button", "Edit") |> render_click()

      view |> element("form[id^=edit-]") |> render_submit(%{body: "A better reply."})

      refute has_element?(view, "form[id^=edit-]")
      assert has_element?(view, "#{@t1} p", "A better reply.")
    end

    test "has a Draft's buttons ask for the Comment by its id", %{
      view: view,
      session: session,
      thread: thread
    } do
      agent_turn_over(session)
      {:ok, _} = Reviewing.reply_in_thread(thread, "A draft reply.")
      render_async(view)
      [_sent, draft] = comments(thread)

      row = "#{@t1} #comment-#{draft.id} div.mt-1.flex.items-center.gap-2.text-xs"
      edit = ~s(button.link[phx-click=edit_comment][phx-value-id="#{draft.id}"])
      discard = ~s(button.link[phx-click=discard_comment][phx-value-id="#{draft.id}"])

      assert has_element?(view, "#{row} #{edit}", "Edit")
      assert has_element?(view, "#{row} #{discard}", "Discard")
      refute has_element?(view, "#{row} button[phx-click=keep_comment]")
    end

    test "offers no Edit or Discard of a Draft once the Session ended", %{
      view: view,
      session: session,
      thread: thread
    } do
      agent_turn_over(session)
      {:ok, _} = Reviewing.reply_in_thread(thread, "A draft reply.")
      render_async(view)
      assert has_element?(view, "#{@t1} button", "Edit")

      {:ok, _} = Reviewing.approve(session)

      assert has_element?(view, "#{@t1} .badge", "Draft")
      refute has_element?(view, "#{@t1} button", "Edit")
      refute has_element?(view, "#{@t1} button", "Discard")
    end
  end

  # Sorted as times: without `DateTime` a sort compares the structs field by field, and puts a
  # Comment written just after a second began before one written just before.
  defp comments(thread),
    do: Enum.sort_by(Ash.load!(thread, :comments).comments, & &1.inserted_at, DateTime)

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

    test "can't reply with a suggestion", %{view: view, session: session} do
      agent_turn_over(session)

      view
      |> element("#reply-T1")
      |> render_submit(%{body: "Try this.\n\n```suggestion\nfn c() {}\n```\n"})

      assert has_element?(
               view,
               "#flash-error",
               "only lines of the new side take a suggestion"
             )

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
