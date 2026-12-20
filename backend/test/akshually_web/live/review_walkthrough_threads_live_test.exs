defmodule AkshuallyWeb.ReviewWalkthroughThreadsLiveTest do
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

    TestRepo.commit!(repo, "Initial")
    TestRepo.git!(repo, ["checkout", "-q", "-b", "feature"])

    TestRepo.write!(
      repo,
      "lib/auth.ex",
      """
      defmodule Auth do
        def verify(token) do
          is_binary(token) and token != ""
        end
      end
      """
    )

    {:ok, repo: repo}
  end

  defp doc(title) do
    %{
      "title" => title,
      "steps" => [
        %{
          "id" => "guard",
          "title" => "Guard clause",
          "body" => "Explains `is_binary/1`.",
          "pointers" => [
            %{
              "kind" => "diff",
              "path" => "lib/auth.ex",
              "side" => "new",
              "start_line" => 2,
              "end_line" => 4
            }
          ]
        }
      ]
    }
  end

  describe "Ask for walkthrough trigger in Diff view" do
    test "creates a walkthrough_requested Thread from the Review header (with optional note)", %{
      conn: conn,
      repo: repo
    } do
      {:ok, session} = Reviewing.request_review(repo)
      :ok = Reviewing.agent_asks_for_review(session)

      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
      render_async(view)

      view |> element("[data-ask-walkthrough-review]") |> render_click()
      assert has_element?(view, "#composer")

      view
      |> form("#composer", %{body: "Focus on error handling"})
      |> render_submit()

      assert has_element?(view, "[data-thread='T1'] [data-walkthrough-requested]")
      assert render(view) =~ "Focus on error handling"

      [thread] = Reviewing.threads(session)
      assert thread.kind == :review
      assert thread.walkthrough_requested == true
    end

    test "creates a walkthrough_requested Thread on a whole file with an empty note", %{
      conn: conn,
      repo: repo
    } do
      {:ok, session} = Reviewing.request_review(repo)
      :ok = Reviewing.agent_asks_for_review(session)

      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
      render_async(view)

      view |> element("[data-file-walkthrough='lib/auth.ex']") |> render_click()
      assert has_element?(view, "#composer")

      view |> form("#composer", %{body: ""}) |> render_submit()

      assert has_element?(view, "[data-thread='T1'] [data-walkthrough-requested]")

      [thread] = Reviewing.threads(session)
      assert thread.kind == :file
      assert thread.path == "lib/auth.ex"
      assert thread.walkthrough_requested == true
    end

    test "creates a walkthrough_requested Thread on selected lines", %{conn: conn, repo: repo} do
      {:ok, session} = Reviewing.request_review(repo)
      :ok = Reviewing.agent_asks_for_review(session)

      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
      render_async(view)

      # Bring file near viewport so diff lines render.
      render_hook(view, "near", %{"path" => "lib/auth.ex"})
      render_async(view)

      view |> element("[data-anchor='lib/auth.ex:new:3']") |> render_click()
      assert has_element?(view, "#composer [data-ask-walkthrough]")

      view |> element("#composer [data-ask-walkthrough]") |> render_click()
      view |> form("#composer", %{body: "Why this guard?"}) |> render_submit()

      assert has_element?(view, "[data-thread='T1'] [data-walkthrough-requested]")

      [thread] = Reviewing.threads(session)
      assert thread.kind == :lines
      assert thread.path == "lib/auth.ex"
      assert thread.start_line == 3
      assert thread.end_line == 3
      assert thread.walkthrough_requested == true
    end
  end

  describe "Bidirectional Thread <-> Walkthrough links and Round 1 targeting" do
    test "linked Walkthrough does not hijack Round 1 overview landing and links bidirectionally between Thread T# and Walkthrough header",
         %{conn: conn, repo: repo} do
      {:ok, session} = Reviewing.request_review(repo)
      :ok = Reviewing.agent_asks_for_review(session)

      {:ok, t1} =
        Reviewing.request_walkthrough(
          session,
          %{kind: :file, path: "lib/auth.ex"},
          "Explain auth.ex"
        )

      {:ok, {_session, wt}} =
        Reviewing.attach_walkthrough(repo, doc("Auth deep dive"), thread: "T1")

      assert wt.requested_by_thread_id == t1.id

      # Targeted Walkthrough (requested_by_thread_id != nil) is NOT an overview Walkthrough,
      # so Round 1 stays on the Diff view rather than auto-landing on the Walkthrough.
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
      render_async(view)

      assert has_element?(view, "#diffs")
      refute has_element?(view, "#walkthrough-stepper")

      # Thread T1 displays a clickable "Open walkthrough: Auth deep dive" button.
      assert has_element?(view, "[data-thread='T1'] [data-open-walkthrough='W1']")
      assert render(view) =~ "Open walkthrough: Auth deep dive"

      # Clicking it opens the Walkthrough Stepper, whose header links back to T1.
      view |> element("[data-thread='T1'] [data-open-walkthrough='W1']") |> render_click()
      assert has_element?(view, "#walkthrough-stepper")
      assert has_element?(view, "[data-back-to-thread='T1']")

      # Clicking "Back to T1" returns to the Diff view and pushes visit_thread for T1.
      view |> element("[data-back-to-thread='T1']") |> render_click()
      assert has_element?(view, "#diffs")
      assert_push_event(view, "visit_thread", %{id: "thread-" <> thread_id})
      assert thread_id == t1.id
    end
  end
end
