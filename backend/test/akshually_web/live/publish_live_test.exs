defmodule AkshuallyWeb.PublishLiveTest do
  # Publishing a Pull Request review from the Window, with a fake Forge.
  # The rules are pinned at the domain (`publish_test.exs`).
  use AkshuallyWeb.ConnCase

  import AkshuallyWeb.PublishLiveHelper

  alias Akshually.Forge.Fake
  alias Akshually.Forge.Host
  alias Akshually.Reviewing

  setup %{conn: conn}, do: mount_pull_request(conn)

  describe "Publish" do
    setup %{view: view} do
      line(view, "new", 2) |> render_click()
      view |> element("#composer") |> render_submit(%{body: "Name this."})
      view |> element(~s([data-remote-thread="PRT_1"] button), "Reply") |> render_click()
      view |> element(~s(form[id="reply-PRT_1"])) |> render_submit(%{body: "Agreed."})
      :ok
    end

    test "sets the Forge wait at text-sm", %{view: view} do
      view |> element("button", "Publish…") |> render_click()

      assert has_element?(view, "#publish .text-sm", "Asking the Forge")
    end

    test "sets the Verdict labels at text-sm", %{view: view} do
      open_publish_dialog(view)

      assert has_element?(view, "#publish label.text-sm", "Approve")
    end

    test "opens a dialog saying where the review goes and listing the Drafts sent", %{view: view} do
      open_publish_dialog(view)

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

      open_publish_dialog(view)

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

      open_publish_dialog(view)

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

      open_publish_dialog(view)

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
      open_publish_dialog(view)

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

      open_publish_dialog(view)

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
      open_publish_dialog(view)

      view |> element("#publish button", "Cancel") |> render_click()

      refute has_element?(view, "#publish")
      assert Fake.published() == []
    end
  end

  describe "what the Publish dialog's markup holds in place" do
    test "is a dialog the server draws: open, with its role and modality", %{view: view} do
      open_publish_dialog(view)

      assert has_element?(
               view,
               ~s(div#publish.modal.modal-open[role="dialog"][aria-modal="true"])
             )
    end

    test "has a wide box", %{view: view} do
      open_publish_dialog(view)

      assert has_element?(view, "#publish > .modal-box.max-w-2xl")
    end

    test "has nothing in the dialog but the box", %{view: view} do
      open_publish_dialog(view)

      refute has_element?(view, "#publish > :not(.modal-box)")
    end

    test "has no backdrop, so that a click outside does not lose it", %{view: view} do
      open_publish_dialog(view)

      refute has_element?(view, "#publish .modal-backdrop")
    end

    test "has its title as the first child of the box, before the Forge's answer", %{view: view} do
      open_publish_dialog(view)

      assert has_element?(
               view,
               "#publish > .modal-box > .text-lg.font-semibold:first-child",
               "Publish review"
             )
    end

    test "has a form with the id its tests and styles find it by", %{view: view} do
      open_publish_dialog(view)

      assert has_element?(view, "#publish .modal-box > form#publish-form")
    end

    test "has its form send a change and a publish to the dialog", %{view: view} do
      open_publish_dialog(view)

      assert has_element?(view, ~s(form#publish-form[phx-change="change"][phx-submit="publish"]))
    end

    test "has each Verdict as a radio called verdict, in a label that ticks it", %{view: view} do
      open_publish_dialog(view)

      for verdict <- ~w(approve request_changes feedback) do
        radio = ~s(input.radio.radio-sm[type="radio"][name="verdict"][value="#{verdict}"])
        assert has_element?(view, "fieldset > label.label.cursor-pointer > #{radio}")
      end
    end

    test "ticks the Verdict the human picked", %{view: view} do
      open_publish_dialog(view)

      view |> element("#publish-form") |> render_change(%{verdict: "request_changes"})

      assert has_element?(
               view,
               ~s(#publish input[name="verdict"][value="request_changes"][checked])
             )

      refute has_element?(view, ~s(#publish input[name="verdict"][value="approve"][checked]))
    end

    test "has the summary as a field called summary, which keeps what was typed", %{view: view} do
      open_publish_dialog(view)

      view |> element("#publish-form") |> render_change(%{summary: "Two things."})

      assert has_element?(
               view,
               ~s(#publish-form textarea.textarea.w-full[name="summary"]),
               "Two things."
             )
    end

    test "has its buttons in a row inside the form, Cancel before Publish", %{view: view} do
      open_publish_dialog(view)

      cancel = ~s(button.btn.btn-ghost[type="button"][phx-click="cancel"])

      assert has_element?(
               view,
               ~s(#publish-form > .modal-action > #{cancel} + button.btn.btn-primary[type="submit"])
             )
    end

    test "holds Publish back while no Verdict is picked", %{view: view} do
      open_publish_dialog(view)

      assert has_element?(view, ~s(#publish-form button[type="submit"][disabled]))
    end

    test "lets Publish go once a Verdict is picked", %{view: view} do
      open_publish_dialog(view)

      view |> element("#publish-form") |> render_change(%{verdict: "feedback"})

      refute has_element?(view, ~s(#publish-form button[type="submit"][disabled]))
    end

    test "says in an Alert in the box why the Forge can't be asked", %{view: view, pr: pr} do
      Fake.fail(pr, {:http, %Host{host: "github.com"}, "timeout"})

      open_publish_dialog(view)

      assert has_element?(view, "#publish .modal-box > div[role=alert].alert.alert-error")
    end

    test "draws no form when the Forge can't be asked", %{view: view, pr: pr} do
      Fake.fail(pr, {:http, %Host{host: "github.com"}, "timeout"})

      open_publish_dialog(view)

      refute has_element?(view, "#publish-form")
    end

    test "has a Close button in the box when the Forge can't be asked, which cancels",
         %{view: view, pr: pr} do
      Fake.fail(pr, {:http, %Host{host: "github.com"}, "timeout"})
      open_publish_dialog(view)

      view
      |> element(~s(#publish .modal-box > button.btn[phx-click="cancel"]), "Close")
      |> render_click()

      refute has_element?(view, "#publish")
    end

    @tag :capture_log
    test "stays up and falls back when asking the Forge for the Publish plan crashes",
         %{view: view, pr: pr} do
      Fake.fail(pr, {:unrecognised, "boom"})

      open_publish_dialog(view)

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
