defmodule AkshuallyWeb.WalkthroughLiveTest do
  use AkshuallyWeb.ConnCase

  alias Akshually.Reviewing
  alias Akshually.TestRepo

  setup do
    repo = TestRepo.init!()

    lines =
      1..20
      |> Enum.map_join("\n", fn i -> "def step_#{i}, do: #{i}" end)
      |> Kernel.<>("\n")

    TestRepo.write!(repo, "lib/flow.ex", lines)
    TestRepo.write!(repo, "lib/helper.ex", "defmodule Helper do\n  def run, do: :ok\nend\n")

    {:ok, {session, _walkthrough}} =
      Reviewing.open_walkthrough(repo, %{
        "title" => "Request pipeline",
        "steps" => [
          %{
            "id" => "mental-model",
            "title" => "Mental model",
            "body" => "High-level **overview** with <script>alert(1)</script> sanitized."
          },
          %{
            "id" => "entry",
            "title" => "Entry and helper",
            "body" => "Shows two files in order.",
            "pointers" => [
              %{
                "kind" => "file",
                "path" => "lib/flow.ex",
                "start_line" => 10,
                "end_line" => 12,
                "caption" => "Core pipeline stage"
              },
              %{
                "kind" => "file",
                "path" => "lib/helper.ex",
                "start_line" => 1,
                "end_line" => 3
              }
            ]
          },
          %{
            "id" => "finish",
            "title" => "Wrap up",
            "body" => "Final step."
          }
        ]
      })

    {:ok, repo: repo, session: session}
  end

  test "renders the Walkthrough Stepper with sidebar progress, sanitized prose, and no diff", %{
    conn: conn,
    session: session
  } do
    {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")

    assert has_element?(view, "h1.text-xl.font-semibold", "Request pipeline")
    assert has_element?(view, "#walkthrough-threads h2", "Request pipeline")
    assert has_element?(view, "[data-step-progress]", "1 of 3")

    assert has_element?(
             view,
             "#walkthrough-steps [data-step-item='mental-model'][aria-current='step']"
           )

    assert has_element?(view, "#walkthrough-step h2", "Mental model")

    step_html = view |> element("#walkthrough-step") |> render()
    assert step_html =~ "<strong>overview</strong>"
    refute step_html =~ "<script>"
    refute has_element?(view, "#diffs")
  end

  test "navigates between Steps with Previous/Next and sidebar clicks, updating visited progress",
       %{
         conn: conn,
         session: session
       } do
    {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")

    # Step 1 -> Step 2 via Next
    view |> element("[data-step-nav='next']") |> render_click()
    _ = render_async(view)

    assert has_element?(view, "[data-step-progress]", "2 of 3")
    assert has_element?(view, "#walkthrough-step h2", "Entry and helper")
    assert has_element?(view, "[data-pointer='0']", "lib/flow.ex:10-12")
    assert has_element?(view, "[data-pointer='0']", "Core pipeline stage")
    assert has_element?(view, "[data-pointer='1']", "lib/helper.ex:1-3")

    # Target lines 10..12 are highlighted and syntax-coloured
    assert has_element?(view, "[data-pointer='0'] [data-line='10'][data-target='true']")
    assert has_element?(view, "[data-pointer='0'] [data-line='12'][data-target='true']")
    assert has_element?(view, "[data-pointer='0'] .l-keyword-function", "def")

    # Jump directly to Step 3 via sidebar
    view |> element("#walkthrough-steps [data-step-item='finish']") |> render_click()
    assert has_element?(view, "[data-step-progress]", "3 of 3")
    assert has_element?(view, "#walkthrough-step h2", "Wrap up")

    # Step back via Previous
    view |> element("[data-step-nav='previous']") |> render_click()
    assert has_element?(view, "#walkthrough-step h2", "Entry and helper")
  end

  test "expands code pointer context lines above and below on click", %{
    conn: conn,
    session: session
  } do
    {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
    view |> element("[data-step-nav='next']") |> render_click()
    _ = render_async(view)

    # Default context is 5 lines around 10..12 -> lines 5..17
    refute has_element?(view, "[data-pointer='0'] [data-line='1']")
    refute has_element?(view, "[data-pointer='0'] [data-line='20']")

    view |> element("[data-pointer='0'] [data-expand='above']") |> render_click()
    _ = render_async(view)
    assert has_element?(view, "[data-pointer='0'] [data-line='1']")

    view |> element("[data-pointer='0'] [data-expand='below']") |> render_click()
    _ = render_async(view)
    assert has_element?(view, "[data-pointer='0'] [data-line='20']")
  end

  test "closing a standalone Walkthrough ends it as Closed", %{conn: conn, session: session} do
    {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")

    refute has_element?(view, "button", "Approve")

    view |> element("button", "Close") |> render_click()
    assert has_element?(view, "[data-confirm-end='close']", "Close this Walkthrough?")

    view |> element("#confirm-end") |> render_click()

    assert has_element?(view, ".badge", "Closed")
    assert Reviewing.outcome(Reviewing.get_session!(session.id)) == :closed
  end

  test "shows Outdated badge and captured excerpt when a pointed file disappears", %{
    conn: conn,
    repo: repo,
    session: session
  } do
    File.rm!(Path.join(repo, "lib/helper.ex"))

    {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
    view |> element("[data-step-nav='next']") |> render_click()
    _ = render_async(view)

    assert has_element?(view, "[data-pointer='1'] [data-outdated]", "Outdated")
    assert has_element?(view, "[data-pointer='1']", "defmodule Helper do")
  end

  test "assigns step_lines Threads and composer to a single pointer when two pointers share a file",
       %{conn: conn, repo: repo} do
    {:ok, {session, _wt}} =
      Reviewing.open_walkthrough(repo, %{
        "title" => "Same file twice",
        "steps" => [
          %{
            "id" => "dual",
            "title" => "Top and bottom of flow.ex",
            "body" => "Two pointers to the same file.",
            "pointers" => [
              %{"kind" => "file", "path" => "lib/flow.ex", "start_line" => 2, "end_line" => 3},
              %{"kind" => "file", "path" => "lib/flow.ex", "start_line" => 18, "end_line" => 19}
            ]
          }
        ]
      })

    {:ok, thread} =
      Reviewing.start_thread(
        session,
        %{
          kind: :step_lines,
          walkthrough: "W1",
          step: "dual",
          path: "lib/flow.ex",
          start: 2,
          end: 2
        },
        "Only on pointer 0"
      )

    {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
    html = render_async(view)

    # Thread appears only once (inside pointer 0, not duplicated in pointer 1).
    assert length(Regex.scan(~r/id="thread-#{thread.id}"/, html)) == 1
    assert has_element?(view, "[data-pointer='0'] #thread-#{thread.id}")
    refute has_element?(view, "[data-pointer='1'] #thread-#{thread.id}")

    # Clicking a line on pointer 1 renders exactly one #composer inside pointer 1.
    html_after =
      view
      |> element("[data-pointer='1'] [data-step-line='18']")
      |> render_click()

    assert length(Regex.scan(~r/id="composer"/, html_after)) == 1
    assert has_element?(view, "[data-pointer='1'] #composer")
    refute has_element?(view, "[data-pointer='0'] #composer")
  end

  test "renders an 18rem sticky scrolling Steps sidebar that wraps long Step titles without truncation",
       %{conn: conn, repo: repo} do
    long_step_title =
      "Validate authentication tokens, refresh expired sessions, and propagate errors through AkshuallyWeb.SessionLive.WalkthroughView"

    {:ok, {session, _wt}} =
      Reviewing.open_walkthrough(repo, %{
        "title" => "Long titles walkthrough",
        "steps" => [
          %{"id" => "short", "title" => "Start", "body" => "First step."},
          %{"id" => "long", "title" => long_step_title, "body" => "Second step."}
        ]
      })

    {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")

    stepper_html = view |> element("#walkthrough-stepper") |> render()
    steps_html = view |> element("#walkthrough-steps") |> render()

    assert stepper_html =~ "lg:grid-cols-[18rem_minmax(0,1fr)]"
    assert steps_html =~ "lg:sticky"
    assert steps_html =~ "lg:max-h-"
    assert steps_html =~ "lg:overflow-y-auto"

    assert has_element?(
             view,
             "#walkthrough-steps button.w-full.min-w-0[data-step-item='long'] .whitespace-normal.break-words",
             long_step_title
           )

    refute has_element?(view, "#walkthrough-steps [data-step-item] .truncate")
  end

  test "selecting a long-titled Step from the sidebar marks it active and updates progress", %{
    conn: conn,
    repo: repo
  } do
    long_step_title =
      "Validate authentication tokens, refresh expired sessions, and propagate errors through AkshuallyWeb.SessionLive.WalkthroughView"

    {:ok, {session, _wt}} =
      Reviewing.open_walkthrough(repo, %{
        "title" => "Long titles walkthrough",
        "steps" => [
          %{"id" => "short", "title" => "Start", "body" => "First step."},
          %{"id" => "long", "title" => long_step_title, "body" => "Second step."}
        ]
      })

    {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")

    view |> element("#walkthrough-steps [data-step-item='long']") |> render_click()

    assert has_element?(
             view,
             "#walkthrough-steps [data-step-item='long'][aria-current='step'][data-visited='true']"
           )

    assert has_element?(view, "[data-step-progress]", "2 of 2")
  end

  test "renders code pointer lines flush without template whitespace or per-line wrappers",
       %{conn: conn, session: session} do
    {:ok, thread} =
      Reviewing.start_thread(
        session,
        %{
          kind: :step_lines,
          walkthrough: "W1",
          step: "entry",
          path: "lib/flow.ex",
          start: 10,
          end: 10
        },
        "Check line 10"
      )

    {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
    view |> element("[data-step-nav='next']") |> render_click()
    _ = render_async(view)

    view |> element("[data-pointer='0'] [data-step-line='11']") |> render_click()

    doc = view |> element("[data-pointer='0']") |> render() |> LazyHTML.from_fragment()

    lines = LazyHTML.query(doc, ".viewer.viewer-pointer > .viewer-line")
    refute Enum.empty?(lines)
    assert Enum.empty?(LazyHTML.query(doc, ".viewer > div .viewer-line"))

    for {_tag, _attrs, children} <- LazyHTML.to_tree(lines) do
      refute Enum.any?(children, &is_binary/1),
             "expected no template whitespace text nodes directly inside .viewer-line, got: #{inspect(children)}"
    end

    assert has_element?(
             view,
             "[data-pointer='0'] .viewer.viewer-pointer > div #thread-#{thread.id}"
           )

    assert has_element?(view, "[data-pointer='0'] .viewer.viewer-pointer > div #composer")
  end
end
