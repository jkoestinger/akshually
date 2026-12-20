defmodule AkshuallyWeb.CoReviewLiveTest do
  # What the human sees and does with a co-Reviewer's Drafts on a Pull Request's page. The
  # rules are pinned at the domain (`co_review_test.exs`).
  use AkshuallyWeb.ConnCase

  alias Akshually.Forge.Fake
  alias Akshually.Reviewing

  @url "https://github.com/acme/web/pull/482"

  setup %{conn: conn} do
    Fake.reset()
    Fake.login_as("lee")

    changeset = Fake.lib_changeset()

    Fake.put(
      repo: "acme/web",
      number: 482,
      title: "Add retries",
      author: "maria",
      changeset: changeset
    )

    lines = %{kind: :lines, path: "lib.rs", side: :new, start: 2, end: 2}
    {:ok, _} = Reviewing.agent_draft(@url, lines, "Name it.", "fn named() {}\n")
    {:ok, _} = Reviewing.agent_draft(@url, %{kind: :review}, "Small and clear.")
    {:ok, session} = Reviewing.open_co_review(@url)
    Reviewing.agent_asks_for_review(session)

    {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
    render_async(view)
    render_hook(view, "near", %{"path" => "lib.rs"})
    render_async(view)
    {:ok, view: view, session: session}
  end

  test "shows the agent's Draft as the agent's, with its suggestion and what to do with it", %{
    view: view
  } do
    assert has_element?(view, "[data-thread=T1] .badge", "Agent's Draft")
    assert has_element?(view, "[data-thread=T1] pre", "fn named() {}")
    assert has_element?(view, "[data-thread=T1] button", "Keep")
    assert has_element?(view, "[data-thread=T1] button", "Edit")
    assert has_element?(view, "[data-thread=T1] button", "Discard")
  end

  test "keeping it makes it the human's own Draft", %{view: view} do
    view |> element("[data-thread=T1] button", "Keep") |> render_click()

    assert has_element?(view, "[data-thread=T1] .badge", "Draft")
    refute has_element?(view, "[data-thread=T1] .badge", "Agent's Draft")
    refute has_element?(view, "[data-thread=T1] button", "Keep")
  end

  test "editing shows the suggestion as a fence, and can drop it", %{view: view} do
    view |> element("[data-thread=T1] button", "Edit") |> render_click()

    html = view |> element(~s(form[id^="edit-"] textarea)) |> render()
    assert html =~ "```suggestion"
    assert html =~ "fn named() {}"

    view |> element(~s(form[id^="edit-"])) |> render_submit(%{body: "Name it better."})

    assert has_element?(view, "[data-thread=T1]", "Name it better.")
    refute has_element?(view, "[data-thread=T1] pre")
    refute has_element?(view, "[data-thread=T1] .badge", "Agent's Draft")
  end

  test "discarding takes the Thread away", %{view: view} do
    view |> element("[data-thread=T2] button", "Discard") |> render_click()

    refute has_element?(view, "[data-thread=T2]")
  end

  test "a fence in a new Comment is its suggestion", %{view: view} do
    view |> element(~s(button[data-anchor="lib.rs:new:3"])) |> render_click()

    view
    |> element("#composer")
    |> render_submit(%{body: "Use this:\n\n```suggestion\nfn c() { 2 }\n```\n"})

    assert has_element?(view, "[data-thread=T3] pre", "fn c() { 2 }")
    refute has_element?(view, "[data-thread=T3]", "```")
  end

  test "a question goes back to the agent as a Round, and Take the Turn back is offered", %{
    view: view,
    session: session
  } do
    view
    |> element("#reply-T1")
    |> render_submit(%{thread: thread_id("T1", session), body: "Why?"})

    assert has_element?(view, ~s(button[class="btn"]), "Hand over 1 Draft")
    view |> element("button", "Hand over 1 Draft") |> render_click()

    assert has_element?(view, "[data-turn=agent]")
    assert has_element?(view, ~s(button[class="btn"]), "Take the Turn back")
    assert [%{turn: :agent}] = Reviewing.list_sessions!()
  end

  test "says which Comments wait for Publish while a Pull Request's Session waits", %{
    view: view,
    session: session
  } do
    view
    |> element("#reply-T1")
    |> render_submit(%{thread: thread_id("T1", session), body: "Why?"})

    view |> element("button", "Hand over 1 Draft") |> render_click()

    assert has_element?(
             view,
             "p.alert.alert-info.alert-soft[data-waiting]",
             "your questions go with the next Round, the rest waits for Publish."
           )
  end

  test "no Hand over is offered for Drafts of the human's own", %{view: view} do
    view |> element("button", "Comment on the Review") |> render_click()
    view |> element("#composer") |> render_submit(%{body: "Mine."})

    refute has_element?(view, "button", "Hand over")
  end

  test "the Publish dialog lists the Drafts left out apart from the ones sent", %{view: view} do
    view |> element("[data-thread=T1] button", "Keep") |> render_click()
    view |> element("button", "Publish…") |> render_click()
    render_async(view)

    assert has_element?(view, "#publish [data-sent]", "Name it.")

    assert has_element?(
             view,
             "#publish [data-left-out-section] [data-left-out]",
             "Small and clear."
           )
  end

  test "the Publish dialog mutes the text of a Draft left out, the suggestion included, not its card",
       %{view: view} do
    view |> element("button", "Publish…") |> render_click()
    render_async(view)

    left_out = "#publish [data-left-out]"

    assert has_element?(
             view,
             ~s(#{left_out} .markdown[class~="text-base-content/70"]),
             "Name it."
           )

    assert has_element?(view, ~s(#{left_out} pre[class~="text-base-content/70"]), "fn named() {}")
    refute has_element?(view, ~s(#{left_out}[class*="opacity-"]))
    refute has_element?(view, ~s(#{left_out}[class~="text-base-content/70"]))
    refute has_element?(view, ~s([class*="opacity-"] [data-left-out]))
  end

  test "the Publish dialog renders markdown in a Draft left out", %{view: view} do
    {:ok, _} =
      Reviewing.agent_draft(
        @url,
        %{kind: :review},
        "Consider **renaming** `foo` <u>ignored</u>."
      )

    view |> element("button", "Publish…") |> render_click()
    render_async(view)

    assert has_element?(
             view,
             ~s(#publish [data-left-out] .markdown[class~="text-base-content/70"] strong),
             "renaming"
           )

    assert has_element?(
             view,
             ~s(#publish [data-left-out] .markdown[class~="text-base-content/70"] code),
             "foo"
           )

    html = view |> element("#publish [data-left-out-section]") |> render()
    refute html =~ "<u>"
    refute html =~ "&lt;u&gt;"
  end

  test "the Publish dialog shows the text of a Draft sent at its full colour", %{view: view} do
    view |> element("[data-thread=T1] button", "Keep") |> render_click()
    view |> element("button", "Publish…") |> render_click()
    render_async(view)

    sent = "#publish [data-sent]"

    assert has_element?(
             view,
             ~s|#{sent} .markdown:not([class~="text-base-content/70"])|,
             "Name it."
           )

    assert has_element?(
             view,
             ~s|#{sent} pre:not([class~="text-base-content/70"])|,
             "fn named() {}"
           )

    refute has_element?(view, ~s(#{sent}[class*="opacity-"]))
  end

  # The whole class list, so a margin of its own would show.
  @code_excerpt "overflow-x-auto rounded-field bg-base-200 p-2 text-xs"
  @draft_code_excerpt "overflow-x-auto rounded-field bg-base-100 p-2 text-xs"

  test "a suggestion is a Code excerpt with no margin of its own", %{view: view} do
    excerpt = ~s([data-thread=T1] pre[class="#{@code_excerpt}"])

    assert has_element?(view, excerpt, "fn named() {}")
  end

  test "a left-out Draft card's suggestion is a muted bg-base-100 Code excerpt with no margin of its own",
       %{view: view} do
    view |> element("button", "Publish…") |> render_click()
    render_async(view)

    excerpt =
      ~s(#publish [data-left-out] pre[class="#{@draft_code_excerpt} text-base-content/70"])

    assert has_element?(view, excerpt, "fn named() {}")
  end

  test "a sent Draft card's suggestion is a full-colour bg-base-100 Code excerpt with no margin of its own",
       %{view: view} do
    view |> element("[data-thread=T1] button", "Keep") |> render_click()

    view |> element("button", "Publish…") |> render_click()
    render_async(view)

    excerpt = ~s(#publish [data-sent] pre[class="#{@draft_code_excerpt}"])
    assert has_element?(view, excerpt, "fn named() {}")
  end

  test "Draft cards use bg-base-200 while Thread cards keep bg-base-100", %{view: view} do
    view |> element("[data-thread=T1] button", "Keep") |> render_click()
    view |> element("button", "Publish…") |> render_click()
    render_async(view)

    thread_card = ".rounded-box.border.border-base-300.bg-base-100.p-3"
    draft_card = ".rounded-box.border.border-base-300.bg-base-200.p-3"

    assert has_element?(view, "[data-thread=T1]#{thread_card}")
    assert has_element?(view, "#publish [data-sent]#{draft_card}")
    assert has_element?(view, "#publish [data-left-out]#{draft_card}")
    refute has_element?(view, "#publish [data-sent].bg-base-100")
    refute has_element?(view, "#publish [data-left-out].bg-base-100")
  end

  test "the Publish dialog anchors a Draft with a label, sent or left out", %{view: view} do
    view |> element("[data-thread=T1] button", "Keep") |> render_click()
    view |> element("button", "Publish…") |> render_click()
    render_async(view)

    label = ~s(p.text-xs.font-semibold[class~="text-base-content/70"])
    assert has_element?(view, "#publish [data-sent] > #{label}", "lib.rs")
    assert has_element?(view, "#publish [data-left-out] > #{label}", "(not sent)")
  end

  test "the Publish dialog's title is a dialog title", %{view: view} do
    view |> element("button", "Publish…") |> render_click()
    render_async(view)

    assert has_element?(view, "#publish h2.text-lg.font-semibold", "Publish review")
  end

  test "the Publish dialog's headings are section headings", %{view: view} do
    view |> element("button", "Publish…") |> render_click()
    render_async(view)

    heading = ~s|.text-sm.font-semibold[class~="text-base-content/70"]:not(.uppercase)|
    assert has_element?(view, "#publish h3#{heading}", "Left out: not sent")
    assert has_element?(view, "#publish legend#{heading}", "Verdict")
  end

  defp thread_id(name, session) do
    session
    |> Reviewing.threads()
    |> Enum.find(&(Reviewing.thread_id(&1) == name))
    |> Map.fetch!(:id)
  end
end
