defmodule AkshuallyWeb.ReviewWalkthroughLiveTest do
  use AkshuallyWeb.ConnCase

  alias Akshually.Changeset
  alias Akshually.Changeset.FileDiff
  alias Akshually.Forge.Fake
  alias Akshually.Reviewing
  alias Akshually.TestRepo

  @pr_url "https://github.com/acme/web/pull/55"

  setup do
    Fake.reset()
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

    TestRepo.write!(
      repo,
      "lib/caller.ex",
      """
      defmodule Caller do
        def run(token), do: Auth.verify(token)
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

  defp overview_doc do
    %{
      "title" => "Changeset overview",
      "steps" => [
        %{
          "id" => "intro",
          "title" => "Mental model",
          "body" => "Why we guard `token`."
        },
        %{
          "id" => "diff-step",
          "title" => "Guard in Auth.verify",
          "body" => "Adds `is_binary/1`.",
          "pointers" => [
            %{
              "kind" => "diff",
              "path" => "lib/auth.ex",
              "side" => "new",
              "start_line" => 3,
              "end_line" => 3,
              "caption" => "New type guard"
            },
            %{
              "kind" => "file",
              "path" => "lib/caller.ex",
              "start_line" => 2,
              "end_line" => 2,
              "caption" => "Unchanged caller"
            }
          ]
        }
      ]
    }
  end

  defp deep_dive_doc do
    %{
      "title" => "Caller deep dive",
      "steps" => [
        %{"id" => "c1", "title" => "Caller entry", "body" => "Calls Auth."}
      ]
    }
  end

  test "lands on overview Walkthrough on Round 1, switches between Diff and multiple Walkthroughs, and keeps visited state independent of viewed files",
       %{conn: conn, repo: repo} do
    {:ok, {_session, _w1}} = Reviewing.attach_walkthrough(repo, overview_doc())
    {:ok, {_, _w2}} = Reviewing.attach_walkthrough(repo, deep_dive_doc())
    {:ok, session} = Reviewing.request_review(repo)
    :ok = Reviewing.agent_asks_for_review(session)

    {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
    _ = render_async(view)

    # Round 1 lands on W1 (overview Walkthrough).
    assert has_element?(
             view,
             "#review-mode-switcher [data-review-view='W1'][aria-current='page']"
           )

    assert has_element?(view, "#walkthrough-threads h2", "Changeset overview")
    assert has_element?(view, "#walkthrough-step h2", "Mental model")
    refute has_element?(view, "#diffs")

    # Step to step 2 (diff + file pointers).
    view |> element("[data-step-nav='next']") |> render_click()
    _ = render_async(view)
    assert has_element?(view, "#walkthrough-step h2", "Guard in Auth.verify")
    assert has_element?(view, "[data-step-progress]", "2 of 2")
    assert has_element?(view, "[data-pointer='0']", "lib/auth.ex:3")
    assert has_element?(view, "[data-pointer='0'] [data-kind='added'][data-target='true']")
    assert has_element?(view, "[data-pointer='0'] [data-jump-to-diff='lib/auth.ex']")
    assert has_element?(view, "[data-pointer='1']", "lib/caller.ex:2")

    # Switch to W2 via sidebar switcher.
    view |> element("#review-mode-switcher [data-review-view='W2']") |> render_click()

    assert has_element?(
             view,
             "#review-mode-switcher [data-review-view='W2'][aria-current='page']"
           )

    assert has_element?(view, "#walkthrough-threads h2", "Caller deep dive")
    assert has_element?(view, "#walkthrough-step h2", "Caller entry")

    # Switch back to W1 and use "View in diff" jump link.
    view |> element("#review-mode-switcher [data-review-view='W1']") |> render_click()
    view |> element("[data-step-nav='next']") |> render_click()
    _ = render_async(view)
    view |> element("[data-jump-to-diff='lib/auth.ex']") |> render_click()

    assert has_element?(
             view,
             "#review-mode-switcher [data-review-view='diff'][aria-current='page']"
           )

    assert has_element?(view, "#diffs")

    # Visiting Walkthrough Steps did NOT mark lib/auth.ex as viewed in the Review.
    {:ok, cs} = Reviewing.changeset(session)
    assert Reviewing.viewed_paths(session, cs) == MapSet.new()
  end

  test "on Round 2+, stays on Diff when opening a Session or when a new Walkthrough arrives", %{
    conn: conn,
    repo: repo
  } do
    {:ok, {_session, _w1}} = Reviewing.attach_walkthrough(repo, overview_doc())
    {:ok, session} = Reviewing.request_review(repo)
    :ok = Reviewing.agent_asks_for_review(session)

    # Hand over Round 1 so the Session is now on Round 2+.
    {:ok, _thread} =
      Reviewing.start_thread(session, %{kind: :review}, "Looks good, one question.")

    {:ok, round1} = Reviewing.hand_over_round(session)
    {:ok, _} = Reviewing.acknowledge_round(round1)
    :ok = Reviewing.agent_asks_for_review(session)

    {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
    _ = render_async(view)

    # Round 2+ starts on Diff, not on W1.
    assert has_element?(
             view,
             "#review-mode-switcher [data-review-view='diff'][aria-current='page']"
           )

    assert has_element?(view, "#diffs")

    # Attaching a new Walkthrough W2 mid-Round-2+ keeps the human on Diff while listing W2.
    {:ok, {_, _w2}} = Reviewing.attach_walkthrough(repo, deep_dive_doc())
    _ = render(view)

    assert has_element?(
             view,
             "#review-mode-switcher [data-review-view='diff'][aria-current='page']"
           )

    assert has_element?(view, "#review-mode-switcher [data-review-view='W2']")
    assert has_element?(view, "#diffs")
  end

  test "renders PR Walkthrough file pointers from FakeForge at head_sha and marks diff pointers Outdated on PR reload",
       %{conn: conn} do
    pr =
      Fake.put(
        repo: "acme/web",
        number: 55,
        title: "Update lib.rs",
        author: "maria",
        head_branch: "update-lib",
        head_sha: "sha-1",
        base_sha: "base-0",
        changeset: Fake.lib_changeset(),
        files: %{
          "src/unchanged.rs" => "fn entry() {\n    start();\n}\n"
        }
      )

    doc = %{
      "title" => "PR Walkthrough",
      "steps" => [
        %{
          "id" => "s1",
          "title" => "Changed and unchanged",
          "body" => "Compares diff and file.",
          "pointers" => [
            %{
              "kind" => "diff",
              "path" => "lib.rs",
              "side" => "new",
              "start_line" => 2,
              "end_line" => 3
            },
            %{
              "kind" => "file",
              "path" => "src/unchanged.rs",
              "start_line" => 1,
              "end_line" => 2
            }
          ]
        }
      ]
    }

    {:ok, {session, _w1}} = Reviewing.attach_walkthrough({:pr, @pr_url}, doc)
    :ok = Reviewing.agent_asks_for_review(session)

    {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
    _ = render_async(view)
    _ = render_async(view)

    assert has_element?(view, "[data-pointer='0'] [data-line='2'][data-target='true']")
    assert has_element?(view, "[data-pointer='1']", "src/unchanged.rs:1-2")
    assert has_element?(view, "[data-pointer='1'] [data-line='1'][data-target='true']")

    # Push a new commit to the PR and reload: diff pointer becomes Outdated with captured excerpt.
    new_patch = "@@ -1,2 +1,2 @@\n fn a() {}\n-fn b() {}\n+fn b() { 99 }\n"

    new_changeset = %Changeset{
      files: [%FileDiff{path: "lib.rs", lines: Changeset.parse_patch(new_patch)}],
      read: fn
        :old, "lib.rs" -> "fn a() {}\nfn b() {}\n"
        :new, "lib.rs" -> "fn a() {}\nfn b() { 99 }\n"
      end
    }

    Fake.push(pr, head_sha: "sha-2", changeset: new_changeset, files: %{})
    assert :ok = Reviewing.reload_pull_request(session, :human)

    _ = render_async(view)
    _ = render_async(view)
    assert has_element?(view, "[data-pointer='0'] [data-outdated]", "Outdated")
    assert has_element?(view, "[data-pointer='0']", "fn b() { 1 }")
  end

  test "comments on a side: old diff pointer capture the old-side excerpt and never duplicate Threads on replaced lines",
       %{conn: conn, repo: repo} do
    doc = %{
      "title" => "Old vs new line 3",
      "steps" => [
        %{
          "id" => "replaced",
          "title" => "Removed line 3",
          "body" => "Points at the old version of line 3.",
          "pointers" => [
            %{
              "kind" => "diff",
              "path" => "lib/auth.ex",
              "side" => "old",
              "start_line" => 3,
              "end_line" => 3
            }
          ]
        }
      ]
    }

    {:ok, {_session, _w1}} = Reviewing.attach_walkthrough(repo, doc)
    {:ok, session} = Reviewing.request_review(repo)
    :ok = Reviewing.agent_asks_for_review(session)

    {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
    _ = render_async(view)
    _ = render_async(view)

    # Line 3 was replaced (- old line 3, + new line 3): only the old-side row is commentable.
    assert has_element?(
             view,
             "[data-pointer='0'] [data-side='old'][data-line='3'] [data-step-line='3']"
           )

    refute has_element?(
             view,
             "[data-pointer='0'] [data-side='new'][data-line='3'] [data-step-line='3']"
           )

    view
    |> element("[data-pointer='0'] [data-side='old'][data-line='3'] [data-step-line='3']")
    |> render_click()

    html =
      view
      |> form("#composer", %{body: "Why was this old check removed?"})
      |> render_submit()

    [thread] = Reviewing.threads(session)
    assert thread.side == :old
    assert thread.excerpt =~ ~s(token != "")
    refute thread.excerpt =~ "is_binary(token)"

    # Thread renders once (only under old line 3, not duplicated under new line 3).
    assert length(Regex.scan(~r/id="thread-#{thread.id}"/, html)) == 1
  end

  test "omits the view switcher and shows the Changeset when no Walkthroughs are attached", %{
    conn: conn,
    repo: repo
  } do
    {:ok, session} = Reviewing.request_review(repo)
    :ok = Reviewing.agent_asks_for_review(session)

    {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
    _ = render_async(view)

    refute has_element?(view, "#review-mode-switcher")
    assert has_element?(view, "#diffs")
  end

  test "renders attached Walkthroughs in a horizontal wrapping bar with capped tabs, tooltips, and progress",
       %{conn: conn, repo: repo} do
    long_title =
      "End-to-end authentication token verification and caller propagation across all modules"

    {:ok, {session, _w1}} =
      Reviewing.attach_walkthrough(repo, %{overview_doc() | "title" => long_title})

    {:ok, {_, _w2}} = Reviewing.attach_walkthrough(repo, deep_dive_doc())
    :ok = Reviewing.agent_asks_for_review(session)

    {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
    _ = render_async(view)

    assert has_element?(view, "nav#review-mode-switcher ul.flex-wrap")
    refute has_element?(view, ".grid #review-mode-switcher")

    assert has_element?(
             view,
             "#review-mode-switcher li.min-w-0.max-w-xs button.max-w-full[data-review-view='W1'][title='#{long_title}'] .truncate",
             long_title
           )

    assert has_element?(view, "#review-mode-switcher [data-review-view='W1']", "W1")

    assert has_element?(
             view,
             "#review-mode-switcher [data-review-view='W1'] [data-walkthrough-progress]",
             "1/2"
           )

    assert has_element?(
             view,
             "#review-mode-switcher li.min-w-0.max-w-xs button.max-w-full[data-review-view='W2'][title='Caller deep dive'] .truncate",
             "Caller deep dive"
           )

    assert has_element?(view, "#review-mode-switcher [data-review-view='W2']", "W2")

    assert has_element?(
             view,
             "#review-mode-switcher [data-review-view='W2'] [data-walkthrough-progress]",
             "0/1"
           )
  end

  test "updates a Walkthrough tab's progress badge when another Step is visited", %{
    conn: conn,
    repo: repo
  } do
    {:ok, {session, _w1}} = Reviewing.attach_walkthrough(repo, overview_doc())
    :ok = Reviewing.agent_asks_for_review(session)
    {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
    _ = render_async(view)

    view |> element("[data-step-nav='next']") |> render_click()

    assert has_element?(
             view,
             "#review-mode-switcher [data-review-view='W1'] [data-walkthrough-progress]",
             "2/2"
           )
  end
end
