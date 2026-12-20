defmodule AkshuallyWeb.PublishLiveTest do
  # What the human does on a Pull Request's page: Drafts, replies in the Forge's Threads and
  # Publish, with a fake Forge. The rules are pinned at the domain (`publish_test.exs`).
  use AkshuallyWeb.ConnCase

  alias Akshually.Forge.Fake
  alias Akshually.Forge.Host
  alias Akshually.Forge.RemoteThread
  alias Akshually.Reviewing

  @url "https://github.com/acme/web/pull/482"

  setup %{conn: conn} do
    Fake.reset()
    Fake.login_as("lee")

    changeset = Fake.lib_changeset()

    remote = %RemoteThread{
      id: "PRT_1",
      kind: :lines,
      path: "lib.rs",
      side: :new,
      start_line: 2,
      end_line: 2,
      comments: [%RemoteThread.Comment{author: "bob", body: "Why?"}]
    }

    pr =
      Fake.put(
        repo: "acme/web",
        number: 482,
        title: "Add retries",
        author: "maria",
        changeset: changeset,
        threads: [remote]
      )

    {:ok, session} = Reviewing.open_pull_request(@url)
    {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
    render_async(view)
    render_hook(view, "near", %{"path" => "lib.rs"})
    render_async(view)

    {:ok, view: view, session: session, pr: pr}
  end

  defp line(view, side, number),
    do: element(view, ~s(button[data-anchor="lib.rs:#{side}:#{number}"]))

  # The Forge now has PRT_1 as Resolved by carol, and the Window has read it again.
  defp resolved_on_the_forge(view, pr, overrides \\ []) do
    thread =
      struct!(
        %RemoteThread{
          id: "PRT_1",
          kind: :lines,
          path: "lib.rs",
          side: :new,
          start_line: 2,
          end_line: 2,
          resolved_by: "carol",
          comments: [%RemoteThread.Comment{author: "bob", body: "Why?"}]
        },
        overrides
      )

    Fake.push(pr, threads: [thread])

    send(view.pid, %Phoenix.Socket.Broadcast{
      topic: "x",
      event: "changeset",
      payload: %{by: :human}
    })

    render_async(view)
  end

  describe "going from Thread to Thread" do
    test "includes the Threads already on the Forge, with the human's own", %{view: view} do
      render_hook(view, "visit_thread", %{"direction" => "next", "from" => nil})
      assert_push_event(view, "visit_thread", %{id: "remote-thread-PRT_1"})

      line(view, "new", 1) |> render_click()
      view |> element("#composer") |> render_submit(%{body: "Name this."})

      {:ok, ids} =
        {:ok,
         view
         |> render()
         |> LazyHTML.from_fragment()
         |> LazyHTML.query("article[id^=thread-]")
         |> LazyHTML.attribute("id")}

      render_hook(view, "visit_thread", %{"direction" => "next", "from" => "remote-thread-PRT_1"})
      assert_push_event(view, "visit_thread", %{id: id})
      assert id in ids
    end
  end

  describe "Drafts" do
    test "are written on a line range, a file and the Review, and are shown as Drafts", %{
      view: view
    } do
      line(view, "new", 2) |> render_click()
      view |> element("#composer") |> render_submit(%{body: "Name this."})

      view |> element("button", "Comment on the Review") |> render_click()
      view |> element("#composer") |> render_submit(%{body: "Overall: close."})

      assert has_element?(view, "[data-thread=T1]", "Name this.")
      assert has_element?(view, "[data-thread=T2] .badge", "Draft")
    end

    test "are edited by the human who wrote them", %{view: view} do
      line(view, "new", 2) |> render_click()
      view |> element("#composer") |> render_submit(%{body: "Name this."})

      view |> element("[data-thread=T1] button", "Edit") |> render_click()
      view |> element(~s(form[id^="edit-"])) |> render_submit(%{body: "Name that."})

      assert has_element?(view, "[data-thread=T1]", "Name that.")
    end

    test "are discarded by the human who wrote them", %{view: view} do
      line(view, "new", 2) |> render_click()
      view |> element("#composer") |> render_submit(%{body: "Name this."})

      view |> element("[data-thread=T1] button", "Discard") |> render_click()

      refute has_element?(view, "[data-thread=T1]")
    end

    test "are still there when the Window is opened again", %{
      view: view,
      conn: conn,
      session: session
    } do
      line(view, "new", 2) |> render_click()
      view |> element("#composer") |> render_submit(%{body: "Name this."})

      {:ok, reopened, _html} = live(conn, ~p"/sessions/#{session.id}")
      render_async(reopened)

      assert has_element?(reopened, "[data-thread=T1] .badge", "Draft")
    end

    test "answer a Thread already on the Forge, as Drafts under it", %{view: view} do
      view |> element(~s([data-remote-thread="PRT_1"] button), "Reply") |> render_click()
      view |> element(~s(form[id="reply-PRT_1"])) |> render_submit(%{body: "Agreed."})

      assert has_element?(view, ~s([data-remote-thread="PRT_1"] [data-reply-draft]), "Agreed.")

      assert has_element?(
               view,
               ~s([data-remote-thread="PRT_1"] [data-reply-draft] .badge),
               "Draft"
             )
    end

    test "shows a reply Draft's body as markdown", %{view: view} do
      view |> element(~s([data-remote-thread="PRT_1"] button), "Reply") |> render_click()

      view |> element(~s(form[id="reply-PRT_1"])) |> render_submit(%{body: "**Agreed.**"})

      assert has_element?(view, "[data-reply-draft] strong", "Agreed.")
    end

    test "drops the raw HTML of a reply Draft's body", %{view: view} do
      view |> element(~s([data-remote-thread="PRT_1"] button), "Reply") |> render_click()

      view
      |> element(~s(form[id="reply-PRT_1"]))
      |> render_submit(%{body: "Agreed. <u>really</u>"})

      draft = view |> element("[data-reply-draft]") |> render()
      refute draft =~ "<u>"
      refute draft =~ "&lt;u&gt;"
    end

    test "has the human's reply Draft discarded", %{view: view} do
      view |> element(~s([data-remote-thread="PRT_1"] button), "Reply") |> render_click()
      view |> element(~s(form[id="reply-PRT_1"])) |> render_submit(%{body: "Agreed."})

      view |> element(~s([data-remote-thread="PRT_1"] button), "Discard") |> render_click()

      refute has_element?(view, "[data-reply-draft]")
    end
  end

  describe "Resolving a Thread of the Forge" do
    test "is asked of the Forge at Publish, and the dialog says so", %{view: view} do
      view |> element(~s([data-remote-thread="PRT_1"] button), "Resolve") |> render_click()

      assert has_element?(
               view,
               ~s([data-remote-thread="PRT_1"] [data-pending-resolution]),
               "Resolve"
             )

      view |> element("button", "Publish…") |> render_click()
      render_async(view)
      assert has_element?(view, "#publish [data-resolve-thread]", "Resolve on the Forge: T1")
    end

    test "is withdrawn by asking for the Thread as it is", %{view: view} do
      view |> element(~s([data-remote-thread="PRT_1"] button), "Resolve") |> render_click()
      view |> element(~s([data-remote-thread="PRT_1"] button), "Keep open") |> render_click()

      refute has_element?(view, "[data-pending-resolution]")
    end

    test "leaves the Thread open until Publish", %{view: view} do
      view |> element(~s([data-remote-thread="PRT_1"] button), "Resolve") |> render_click()

      refute has_element?(view, ~s([data-remote-thread="PRT_1"] details))
    end

    test "reopens a Resolved Thread, from inside its collapsed part", %{view: view, pr: pr} do
      resolved_on_the_forge(view, pr)

      view |> element(~s([data-remote-thread="PRT_1"] details button), "Reopen") |> render_click()

      assert has_element?(
               view,
               ~s([data-remote-thread="PRT_1"] details [data-pending-resolution]),
               "Reopen"
             )
    end
  end

  describe "a Resolved Thread of the Forge" do
    test "is answered from inside its collapsed part, where the reply Draft is shown", %{
      view: view,
      pr: pr
    } do
      resolved_on_the_forge(view, pr)

      view |> element(~s([data-remote-thread="PRT_1"] details button), "Reply") |> render_click()
      view |> element(~s(details form[id="reply-PRT_1"])) |> render_submit(%{body: "Agreed."})

      assert has_element?(
               view,
               ~s([data-remote-thread="PRT_1"] details [data-reply-draft]),
               "Agreed."
             )
    end

    test "that is Outdated too says so in its header", %{view: view, pr: pr} do
      resolved_on_the_forge(view, pr, outdated: true)

      assert has_element?(view, ~s([data-remote-thread="PRT_1"] header), "Outdated")
    end

    test "that is Outdated too has its code in the collapsed part", %{view: view, pr: pr} do
      resolved_on_the_forge(view, pr,
        outdated: true,
        diff_hunk: "@@ -2 +2 @@\n fn long_gone() {}"
      )

      assert has_element?(view, ~s([data-remote-thread="PRT_1"] details pre), "fn long_gone")
      refute has_element?(view, ~s([data-remote-thread="PRT_1"] > pre))
    end
  end

  describe "what a Forge's Thread's markup holds in place" do
    @remote ~s(article#remote-thread-PRT_1[data-remote-thread="PRT_1"])

    test "is an article with its state, header and Comments as its direct children", %{view: view} do
      assert has_element?(view, ~s(#{@remote}[data-state=open] > header), "lib.rs, new line 2")
      refute has_element?(view, "#{@remote} [data-outdated]")
      refute has_element?(view, "#{@remote} > details")
      refute has_element?(view, "#{@remote} [id^=comment-]")

      comment = "#{@remote} > div.mt-1"
      assert has_element?(view, "#{comment} > p.text-xs.font-semibold", "bob")
      assert has_element?(view, "#{comment} > div.markdown.break-words > p", "Why?")
    end

    test "says resolved or outdated in its state, outdated first", %{view: view, pr: pr} do
      resolved_on_the_forge(view, pr)
      assert has_element?(view, "#{@remote}[data-state=resolved]")

      resolved_on_the_forge(view, pr, outdated: true)
      assert has_element?(view, "#{@remote}[data-state=outdated]")
      assert has_element?(view, "#{@remote} > header .badge-warning", "Outdated")
    end

    test "has a Resolved one's details as a direct child, holding all but the header", %{
      view: view,
      pr: pr
    } do
      resolved_on_the_forge(view, pr)

      details = "#{@remote} > details#remote-resolved-PRT_1[phx-mounted]"

      assert has_element?(
               view,
               "#{details}:not([open]) > summary.cursor-pointer .badge-success",
               "Resolved by carol"
             )

      assert has_element?(view, "#{details} > div.mt-1 .markdown", "Why?")
      assert has_element?(view, "#{details} button[phx-click=reply_in_forge]", "Reply")
      refute has_element?(view, "#{@remote} > div")
    end

    test "has its code, when Outdated, as a Code excerpt before the Comments", %{
      view: view,
      pr: pr
    } do
      resolved_on_the_forge(view, pr, outdated: true, diff_hunk: "fn long_gone() {}")

      excerpt =
        "details#remote-resolved-PRT_1 > pre.overflow-x-auto.rounded-field.bg-base-200.p-2.text-xs.mb-1"

      assert has_element?(view, excerpt, "fn long_gone")
      assert render(view) =~ ~r/<pre[^>]*>fn long_gone\(\) \{\}<\/pre>/
    end

    test "has a Reply button that asks for the Thread by its id, and the resolution button", %{
      view: view
    } do
      row = "#{@remote} > div.mt-1.flex.items-center.gap-2"

      assert has_element?(
               view,
               ~s(#{row} > button.btn-ghost[phx-click=reply_in_forge][phx-value-id="PRT_1"]),
               "Reply"
             )

      assert has_element?(
               view,
               ~s(#{row} > button.btn-ghost[phx-click=ask_resolution][phx-value-id="PRT_1"][phx-value-resolved=true]),
               "Resolve"
             )

      refute has_element?(view, "[data-pending-resolution]")
    end

    test "asks for the other of what the Thread will be, and says so on the row", %{view: view} do
      view |> element(~s(#{@remote} button), "Resolve") |> render_click()

      button = ~s(#{@remote} button[phx-click=ask_resolution][phx-value-resolved=false])
      assert has_element?(view, button, "Keep open")

      assert has_element?(
               view,
               "#{@remote} > div > span.badge-outline[data-pending-resolution]",
               "Resolve on Publish"
             )
    end

    test "asks for a Resolved Thread to be reopened, and offers to keep it resolved", %{
      view: view,
      pr: pr
    } do
      resolved_on_the_forge(view, pr)
      assert has_element?(view, ~s(#{@remote} button[phx-value-resolved=false]), "Reopen")

      view |> element(~s(#{@remote} button), "Reopen") |> render_click()

      assert has_element?(view, ~s(#{@remote} button[phx-value-resolved=true]), "Keep resolved")
      assert has_element?(view, "#{@remote} [data-pending-resolution]", "Reopen on Publish")
    end

    test "has its reply form hold the field the page's keys send, in place of the Reply button",
         %{view: view} do
      view |> element(~s(#{@remote} button), "Reply") |> render_click()

      form = "#{@remote} > form#reply-PRT_1[phx-submit=save_reply].mt-2"
      assert has_element?(view, ~s(#{form} > input[type=hidden][name=_id][value=PRT_1]))

      assert has_element?(
               view,
               ~s|#{form} > textarea[data-enter-sends][name=body][rows="3"][placeholder="Reply (markdown)"][phx-mounted*=focus]|
             )

      assert has_element?(view, "#{form} button[type=submit].btn-primary", "Reply")
      refute has_element?(view, "#{@remote} button[phx-click=reply_in_forge]")
      refute has_element?(view, "#{@remote} button[phx-click=ask_resolution]")

      view |> element("#{form} button[phx-click=cancel_reply]", "Cancel") |> render_click()

      refute has_element?(view, "#reply-PRT_1")
      assert has_element?(view, "#{@remote} button[phx-click=reply_in_forge]")
    end

    test "has a reply Draft in its own wrapper, labelled as the human's", %{view: view} do
      view |> element(~s(#{@remote} button), "Reply") |> render_click()
      view |> element("#reply-PRT_1") |> render_submit(%{body: "Agreed."})

      [id] =
        view
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("#{@remote} > [data-reply-draft]")
        |> LazyHTML.attribute("id")

      draft = "#{@remote} > div##{id}[data-reply-draft].mt-2.border-l-2.border-primary.pl-2"
      assert String.starts_with?(id, "comment-")
      assert has_element?(view, "#{draft} > div > p.text-xs.font-semibold", "You")
      assert has_element?(view, "#{draft} > div > div.markdown.break-words > p", "Agreed.")

      row = "#{draft} div.mt-1.flex.items-center.gap-2.text-xs"
      assert has_element?(view, "#{row} > span.badge-outline", "Draft")

      assert has_element?(
               view,
               ~s(#{row} > button.link[phx-click=edit_comment][phx-value-id]),
               "Edit"
             )

      assert has_element?(
               view,
               ~s(#{row} > button.link[phx-click=discard_comment][phx-value-id]),
               "Discard"
             )

      refute has_element?(view, "#{row} button[phx-click=keep_comment]")
    end

    test "has a reply Draft's edit form hold the field the page's keys send, and Cancel", %{
      view: view
    } do
      view |> element(~s(#{@remote} button), "Reply") |> render_click()
      view |> element("#reply-PRT_1") |> render_submit(%{body: "Agreed."})
      view |> element(~s(#{@remote} [data-reply-draft] button), "Edit") |> render_click()

      form = "#{@remote} [data-reply-draft] > form[id^=edit-][phx-submit=save_comment]"
      assert has_element?(view, ~s(#{form} > input[type=hidden][name=_id]))

      assert has_element?(
               view,
               ~s(#{form} > textarea[data-enter-sends][name=body][rows="3"]),
               "Agreed."
             )

      assert has_element?(view, "#{form} button[type=submit].btn-primary", "Save")

      view |> element("#{form} button[phx-click=cancel_edit]", "Cancel") |> render_click()
      refute has_element?(view, "form[id^=edit-]")
      assert has_element?(view, "#{@remote} [data-reply-draft] p", "Agreed.")

      view |> element(~s(#{@remote} [data-reply-draft] button), "Edit") |> render_click()
      view |> element("form[id^=edit-]") |> render_submit(%{body: "Agreed, then."})

      refute has_element?(view, "form[id^=edit-]")
      assert has_element?(view, "#{@remote} [data-reply-draft] .markdown", "Agreed, then.")
    end
  end

  describe "a reply Draft with a suggestion fence in a Forge's Thread" do
    test "is refused when replying and saves no Draft", %{view: view} do
      view |> element(~s(#{@remote} button), "Reply") |> render_click()

      view
      |> element("#reply-PRT_1")
      |> render_submit(%{body: "Agreed.\n\n```suggestion\nfn c() {}\n```\n"})

      assert has_element?(
               view,
               "#flash-error",
               "only lines of the new side take a suggestion"
             )

      assert has_element?(view, "#reply-PRT_1")
      refute has_element?(view, "#{@remote} [data-reply-draft]")
    end

    test "is refused when editing and keeps the edit form open", %{view: view} do
      view |> element(~s(#{@remote} button), "Reply") |> render_click()
      view |> element("#reply-PRT_1") |> render_submit(%{body: "Agreed."})
      view |> element(~s(#{@remote} [data-reply-draft] button), "Edit") |> render_click()

      view
      |> element("form[id^=edit-]")
      |> render_submit(%{body: "Agreed.\n\n```suggestion\nfn c() {}\n```\n"})

      assert has_element?(
               view,
               "#flash-error",
               "only lines of the new side take a suggestion"
             )

      assert has_element?(view, "#{@remote} form[id^=edit-]")
    end
  end

  describe "Publish" do
    setup %{view: view} do
      line(view, "new", 2) |> render_click()
      view |> element("#composer") |> render_submit(%{body: "Name this."})
      view |> element(~s([data-remote-thread="PRT_1"] button), "Reply") |> render_click()
      view |> element(~s(form[id="reply-PRT_1"])) |> render_submit(%{body: "Agreed."})
      :ok
    end

    defp open_dialog(view) do
      view |> element("button", "Publish…") |> render_click()
      render_async(view)
      view
    end

    test "sets the Forge wait at text-sm", %{view: view} do
      view |> element("button", "Publish…") |> render_click()

      assert has_element?(view, "#publish .text-sm", "Asking the Forge")
    end

    test "sets the Verdict labels at text-sm", %{view: view} do
      open_dialog(view)

      assert has_element?(view, "#publish label.text-sm", "Approve")
    end

    test "opens a dialog saying where the review goes and listing the Drafts sent", %{view: view} do
      open_dialog(view)

      assert has_element?(view, "#publish", "Sent to github.com as one review on acme/web #482")
      assert has_element?(view, "#publish [data-sent]", "Name this.")
      assert has_element?(view, "#publish [data-sent]", "Agreed.")
      assert has_element?(view, ~s(#publish input[name="verdict"][value="approve"]))
      assert has_element?(view, ~s(#publish input[name="verdict"][value="request_changes"]))
      assert has_element?(view, ~s(#publish input[name="verdict"][value="feedback"]))
    end

    test "renders markdown in sent Draft cards", %{view: view} do
      line(view, "new", 3) |> render_click()

      body = """
      Use **explicit** `retry_count` and see [docs](https://example.com):

      - first item
      - second item

      ```elixir
      retry(3)
      ```
      """

      view |> element("#composer") |> render_submit(%{body: body})

      open_dialog(view)

      assert has_element?(view, "#publish [data-sent] .markdown.break-words strong", "explicit")
      assert has_element?(view, "#publish [data-sent] .markdown.break-words code", "retry_count")

      assert has_element?(
               view,
               ~s(#publish [data-sent] .markdown.break-words a[href="https://example.com"]),
               "docs"
             )

      assert has_element?(view, "#publish [data-sent] .markdown.break-words ul li", "first item")
      assert has_element?(view, "#publish [data-sent] .markdown.break-words pre code", "retry(3)")
    end

    test "drops raw HTML from Draft card bodies", %{view: view} do
      line(view, "new", 3) |> render_click()

      view
      |> element("#composer")
      |> render_submit(%{body: "Keep this <u>raw</u> <script>alert(1)</script>."})

      open_dialog(view)

      html = view |> element("#publish") |> render()
      assert html =~ "Keep this"
      refute html =~ "<u>"
      refute html =~ "&lt;u&gt;"
      refute html =~ "<script>"
      refute html =~ "&lt;script&gt;"
    end

    test "spaces multiple Draft Comments in the same Thread inside one Draft card", %{view: view} do
      view |> element(~s([data-remote-thread="PRT_1"] button), "Reply") |> render_click()
      view |> element(~s(form[id="reply-PRT_1"])) |> render_submit(%{body: "Second **note**."})

      open_dialog(view)

      cards =
        view
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("#publish [data-sent]")

      assert Enum.count(cards) == 2

      reply_card = Enum.find(cards, &(LazyHTML.text(&1) =~ "Agreed."))
      assert reply_card
      assert reply_card |> LazyHTML.query("[data-sent] > div.mt-2 .markdown") |> Enum.count() == 2

      assert reply_card
             |> LazyHTML.query("[data-sent] > div.mt-2 .markdown strong")
             |> LazyHTML.text() == "note"
    end

    test "sends the Drafts, the summary and the Verdict as one review and ends the Session as Published",
         %{view: view, session: session} do
      open_dialog(view)

      view
      |> element("#publish form")
      |> render_change(%{verdict: "request_changes", summary: "Two things."})

      view |> element("#publish form") |> render_submit()
      render_async(view)

      assert [{_pr, review}] = Fake.published()
      assert review.verdict == :request_changes
      assert review.body == "Two things."
      assert [%{body: "Name this."}] = review.comments
      assert [%{thread: "PRT_1", body: "Agreed."}] = review.replies

      assert render(view) =~ "Published"
      refute has_element?(view, "#publish")
      refute has_element?(view, "button", "Publish…")
      refute has_element?(view, "[data-file-comment]")
      assert Reviewing.outcome(Reviewing.get_session!(session.id)) == :published
    end

    test "that the Forge refuses says why and keeps the Drafts", %{view: view, pr: pr} do
      Fake.refuse_publish(
        pr,
        {:api, %Host{host: "github.com"}, 422, "Line could not be resolved"}
      )

      open_dialog(view)

      view |> element("#publish form") |> render_change(%{verdict: "feedback", summary: ""})
      view |> element("#publish form") |> render_submit()
      render_async(view)

      assert has_element?(
               view,
               "#publish",
               "github.com answered HTTP 422: Line could not be resolved"
             )

      assert has_element?(view, "[data-thread=T1] .badge", "Draft")
      assert Fake.published() == []
    end

    test "can be cancelled, which sends nothing", %{view: view} do
      open_dialog(view)

      view |> element("#publish button", "Cancel") |> render_click()

      refute has_element?(view, "#publish")
      assert Fake.published() == []
    end
  end

  describe "what the Publish dialog's markup holds in place" do
    test "is a dialog the server draws: open, with its role and modality", %{view: view} do
      open_dialog(view)

      assert has_element?(
               view,
               ~s(div#publish.modal.modal-open[role="dialog"][aria-modal="true"])
             )
    end

    test "has a wide box", %{view: view} do
      open_dialog(view)

      assert has_element?(view, "#publish > .modal-box.max-w-2xl")
    end

    test "has nothing in the dialog but the box", %{view: view} do
      open_dialog(view)

      refute has_element?(view, "#publish > :not(.modal-box)")
    end

    test "has no backdrop, so that a click outside does not lose it", %{view: view} do
      open_dialog(view)

      refute has_element?(view, "#publish .modal-backdrop")
    end

    test "has its title as the first child of the box, before the Forge's answer", %{view: view} do
      open_dialog(view)

      assert has_element?(
               view,
               "#publish > .modal-box > .text-lg.font-semibold:first-child",
               "Publish review"
             )
    end

    test "has a form with the id its tests and styles find it by", %{view: view} do
      open_dialog(view)

      assert has_element?(view, "#publish .modal-box > form#publish-form")
    end

    test "has its form send a change and a publish to the dialog", %{view: view} do
      open_dialog(view)

      assert has_element?(view, ~s(form#publish-form[phx-change="change"][phx-submit="publish"]))
    end

    test "has each Verdict as a radio called verdict, in a label that ticks it", %{view: view} do
      open_dialog(view)

      for verdict <- ~w(approve request_changes feedback) do
        radio = ~s(input.radio.radio-sm[type="radio"][name="verdict"][value="#{verdict}"])
        assert has_element?(view, "fieldset > label.label.cursor-pointer > #{radio}")
      end
    end

    test "ticks the Verdict the human picked", %{view: view} do
      open_dialog(view)

      view |> element("#publish-form") |> render_change(%{verdict: "request_changes"})

      assert has_element?(
               view,
               ~s(#publish input[name="verdict"][value="request_changes"][checked])
             )

      refute has_element?(view, ~s(#publish input[name="verdict"][value="approve"][checked]))
    end

    test "has the summary as a field called summary, which keeps what was typed", %{view: view} do
      open_dialog(view)

      view |> element("#publish-form") |> render_change(%{summary: "Two things."})

      assert has_element?(
               view,
               ~s(#publish-form textarea.textarea.w-full[name="summary"]),
               "Two things."
             )
    end

    test "has its buttons in a row inside the form, Cancel before Publish", %{view: view} do
      open_dialog(view)

      cancel = ~s(button.btn.btn-ghost[type="button"][phx-click="cancel"])

      assert has_element?(
               view,
               ~s(#publish-form > .modal-action > #{cancel} + button.btn.btn-primary[type="submit"])
             )
    end

    test "holds Publish back while no Verdict is picked", %{view: view} do
      open_dialog(view)

      assert has_element?(view, ~s(#publish-form button[type="submit"][disabled]))
    end

    test "lets Publish go once a Verdict is picked", %{view: view} do
      open_dialog(view)

      view |> element("#publish-form") |> render_change(%{verdict: "feedback"})

      refute has_element?(view, ~s(#publish-form button[type="submit"][disabled]))
    end

    test "says in an Alert in the box why the Forge can't be asked", %{view: view, pr: pr} do
      Fake.fail(pr, {:http, %Host{host: "github.com"}, "timeout"})

      open_dialog(view)

      assert has_element?(view, "#publish .modal-box > div[role=alert].alert.alert-error")
    end

    test "draws no form when the Forge can't be asked", %{view: view, pr: pr} do
      Fake.fail(pr, {:http, %Host{host: "github.com"}, "timeout"})

      open_dialog(view)

      refute has_element?(view, "#publish-form")
    end

    test "has a Close button in the box when the Forge can't be asked, which cancels",
         %{view: view, pr: pr} do
      Fake.fail(pr, {:http, %Host{host: "github.com"}, "timeout"})
      open_dialog(view)

      view
      |> element(~s(#publish .modal-box > button.btn[phx-click="cancel"]), "Close")
      |> render_click()

      refute has_element?(view, "#publish")
    end

    @tag :capture_log
    test "stays up and falls back when asking the Forge for the Publish plan crashes",
         %{view: view, pr: pr} do
      Fake.fail(pr, {:unrecognised, "boom"})

      open_dialog(view)

      assert Process.alive?(view.pid)

      assert has_element?(
               view,
               "#publish .modal-box > div[role=alert].alert.alert-error",
               "something went wrong"
             )

      assert has_element?(
               view,
               ~s(#publish .modal-box > button.btn[phx-click="cancel"]),
               "Close"
             )
    end
  end
end
