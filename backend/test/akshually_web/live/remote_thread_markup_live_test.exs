defmodule AkshuallyWeb.RemoteThreadMarkupLiveTest do
  # Structural markup guarantees for a Forge's Thread on a Pull Request's page.
  use AkshuallyWeb.ConnCase

  import AkshuallyWeb.PublishLiveHelper

  setup %{conn: conn}, do: mount_pull_request(conn)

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
end
