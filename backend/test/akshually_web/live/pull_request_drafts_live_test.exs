defmodule AkshuallyWeb.PullRequestDraftsLiveTest do
  # Drafts, replies, and resolution actions on a Pull Request's page, with a fake Forge.
  # The rules are pinned at the domain (`publish_test.exs`).
  use AkshuallyWeb.ConnCase

  import AkshuallyWeb.PublishLiveHelper

  @remote ~s(article#remote-thread-PRT_1[data-remote-thread="PRT_1"])

  setup %{conn: conn}, do: mount_pull_request(conn)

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
end
