defmodule Akshually.ReviewWalkthroughThreadsTest do
  use Akshually.DataCase

  alias Akshually.Forge.Fake
  alias Akshually.Reviewing
  alias Akshually.TestRepo

  @pr_url "https://github.com/acme/web/pull/42"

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

    TestRepo.commit!(repo, "Initial commit")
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

  defp local_doc(title \\ "Auth overview") do
    %{
      "title" => title,
      "steps" => [
        %{
          "id" => "intro",
          "title" => "Guard check",
          "body" => "Adds `is_binary/1`.",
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

  defp pr_doc(title \\ "PR overview") do
    %{
      "title" => title,
      "steps" => [
        %{
          "id" => "intro",
          "title" => "Main change",
          "body" => "Explains `lib.rs`.",
          "pointers" => [
            %{
              "kind" => "diff",
              "path" => "lib.rs",
              "side" => "new",
              "start_line" => 2,
              "end_line" => 3
            }
          ]
        }
      ]
    }
  end

  defp setup_pr do
    Fake.put(
      repo: "acme/web",
      number: 42,
      title: "Refactor lib",
      author: "maria",
      head_branch: "refactor",
      head_sha: "sha-v1",
      base_sha: "base-0",
      changeset: Fake.lib_changeset()
    )
  end

  describe "Walkthrough Threads in local Review Sessions" do
    test "flow through normal Rounds supporting reply, resolve, and --review --id W# revisions",
         %{repo: repo} do
      {:ok, {_session, _w1}} = Reviewing.attach_walkthrough(repo, local_doc())
      {:ok, session} = Reviewing.request_review(repo)
      :ok = Reviewing.agent_asks_for_review(session)

      {:ok, t1} =
        Reviewing.start_thread(session, %{kind: :walkthrough, walkthrough: "W1"}, "Add context")

      {:ok, t2} =
        Reviewing.start_thread(
          session,
          %{kind: :step, walkthrough: "W1", step: "intro"},
          "Why is_binary?"
        )

      {:ok, t3} =
        Reviewing.start_thread(
          session,
          %{
            kind: :step_lines,
            walkthrough: "W1",
            step: "intro",
            path: "lib/auth.ex",
            start: 3,
            end: 3
          },
          "What about nil?"
        )

      assert Reviewing.to_hand_over(Reviewing.threads(session)) == 3
      {:ok, round} = Reviewing.hand_over_round(session)

      wire = Reviewing.wire(round)
      assert Enum.map(wire.threads, & &1.id) == ["T1", "T2", "T3"]
      assert Enum.at(wire.threads, 0).anchor == %{kind: :walkthrough, walkthrough: "W1"}
      assert Enum.at(wire.threads, 1).anchor == %{kind: :step, walkthrough: "W1", step: "intro"}

      assert Enum.at(wire.threads, 2).anchor == %{
               kind: :step_lines,
               walkthrough: "W1",
               step: "intro",
               path: "lib/auth.ex",
               start: 3,
               end: 3
             }

      assert {:ok, _reply} =
               Reviewing.agent_reply(repo, Reviewing.thread_id(t1), "Added context.")

      assert {:ok, resolved} = Reviewing.agent_resolve(repo, Reviewing.thread_id(t2))
      assert resolved.resolved_by == :agent

      assert {:ok, _reply} =
               Reviewing.agent_reply(repo, Reviewing.thread_id(t3), "nil returns false.")

      # Revising W1 via --id W1 preserves Step Threads when step_id matches.
      revised = local_doc("Auth overview v2")
      assert {:ok, {_, w1_v2}} = Reviewing.attach_walkthrough(repo, revised, id: "W1")
      assert w1_v2.title == "Auth overview v2"

      threads = Reviewing.threads(session)
      assert Enum.find(threads, &(&1.id == t2.id)).outdated == false
    end

    test "step_lines Threads on a multi-file Step capture old-side vs new-side excerpts accurately",
         %{repo: repo} do
      TestRepo.write!(
        repo,
        "lib/caller.ex",
        """
        defmodule Caller do
          def run(token), do: Auth.verify(String.trim(token))
        end
        """
      )

      doc = %{
        "title" => "Multi-file step",
        "steps" => [
          %{
            "id" => "both",
            "title" => "Old auth and new caller",
            "body" => "Compares old auth with updated caller.",
            "pointers" => [
              %{
                "kind" => "diff",
                "path" => "lib/auth.ex",
                "side" => "old",
                "start_line" => 3,
                "end_line" => 3
              },
              %{
                "kind" => "diff",
                "path" => "lib/caller.ex",
                "side" => "new",
                "start_line" => 2,
                "end_line" => 2
              }
            ]
          }
        ]
      }

      {:ok, {session, _w1}} = Reviewing.attach_walkthrough(repo, doc)
      :ok = Reviewing.agent_asks_for_review(session)

      {:ok, old_thread} =
        Reviewing.start_thread(
          session,
          %{
            kind: :step_lines,
            walkthrough: "W1",
            step: "both",
            path: "lib/auth.ex",
            start: 3,
            end: 3
          },
          "Why was this removed?"
        )

      {:ok, new_thread} =
        Reviewing.start_thread(
          session,
          %{
            kind: :step_lines,
            walkthrough: "W1",
            step: "both",
            path: "lib/caller.ex",
            start: 2,
            end: 2
          },
          "Should this trim nil?"
        )

      assert old_thread.excerpt == "    token != \"\"\n"
      assert new_thread.excerpt == "  def run(token), do: Auth.verify(String.trim(token))\n"
    end
  end

  describe "Walkthrough Threads in Pull Request Review Sessions and Forge isolation" do
    test "flow through PR Rounds supporting reply, resolve, and Step revisions, and are strictly excluded from Publish.Plan and FakeForge" do
      setup_pr()
      {:ok, {session, _w1}} = Reviewing.attach_walkthrough({:pr, @pr_url}, pr_doc())
      :ok = Reviewing.agent_asks_for_review(session)

      # Add a normal PR Draft (publishable) alongside Walkthrough Threads (strictly private).
      {:ok, _pr_draft} =
        Reviewing.start_thread(
          session,
          %{kind: :lines, path: "lib.rs", side: :new, start: 2, end: 2},
          "Public PR comment"
        )

      {:ok, wt_t} =
        Reviewing.start_thread(
          session,
          %{kind: :walkthrough, walkthrough: "W1"},
          "Private question"
        )

      {:ok, step_t} =
        Reviewing.start_thread(
          session,
          %{kind: :step, walkthrough: "W1", step: "intro"},
          "Explain this step"
        )

      {:ok, line_t} =
        Reviewing.start_thread(
          session,
          %{
            kind: :step_lines,
            walkthrough: "W1",
            step: "intro",
            path: "lib.rs",
            start: 2,
            end: 3
          },
          "Private line question"
        )

      # Only the 3 Walkthrough Threads go to the co-Reviewer agent in the Round (not the human's PR Draft).
      assert Reviewing.to_hand_over(Reviewing.threads(session)) == 3
      {:ok, round} = Reviewing.hand_over_round(session)
      assert Enum.map(Reviewing.wire(round).threads, & &1.id) == ["T2", "T3", "T4"]

      # Co-Reviewer agent can reply and resolve Walkthrough Threads via --pr.
      assert {:ok, _} =
               Reviewing.agent_reply_in_pull_request(
                 @pr_url,
                 Reviewing.thread_id(wt_t),
                 "Here is why."
               )

      assert {:ok, _} =
               Reviewing.agent_resolve_in_pull_request(@pr_url, Reviewing.thread_id(step_t))

      assert {:ok, _} =
               Reviewing.agent_reply_in_pull_request(
                 @pr_url,
                 Reviewing.thread_id(line_t),
                 "Because of ownership."
               )

      # Revising W1 on PR works cleanly.
      assert {:ok, {_, w1_v2}} =
               Reviewing.attach_walkthrough({:pr, @pr_url}, pr_doc("PR overview v2"), id: "W1")

      assert w1_v2.title == "PR overview v2"

      # Add another un-handed-over Walkthrough Draft before checking Publish.Plan.
      {:ok, _unhanded_wt} =
        Reviewing.start_thread(
          session,
          %{kind: :walkthrough, walkthrough: "W1"},
          "Still a private draft"
        )

      # Forge isolation: Publish.Plan only includes the public PR Draft, never Walkthrough Threads.
      {:ok, plan} = Reviewing.publish_plan(session)
      assert Enum.map(plan.kept, fn {t, _} -> Reviewing.thread_id(t) end) == ["T1"]
      assert plan.discarded == []

      # Publishing sends only the public PR comment to FakeForge.
      assert {:ok, _published} = Reviewing.publish(session, :feedback, "")
      [{_pr, review}] = Fake.published()
      assert length(review.comments) == 1
      assert hd(review.comments).body == "Public PR comment"
    end
  end

  describe "request_walkthrough/3 and --thread linking" do
    test "creates walkthrough_requested Threads on lines, file, and review with optional note and surfaces them in Wire",
         %{repo: repo} do
      {:ok, session} = Reviewing.request_review(repo)
      :ok = Reviewing.agent_asks_for_review(session)

      {:ok, t_lines} =
        Reviewing.request_walkthrough(
          session,
          %{kind: :lines, path: "lib/auth.ex", side: :new, start: 2, end: 4},
          "Explain the guard"
        )

      {:ok, t_file} = Reviewing.request_walkthrough(session, %{kind: :file, path: "lib/auth.ex"})
      {:ok, t_review} = Reviewing.request_walkthrough(session, %{kind: :review}, "")

      assert t_lines.walkthrough_requested == true
      assert t_file.walkthrough_requested == true
      assert t_review.walkthrough_requested == true

      {:ok, round} = Reviewing.hand_over_round(session)
      wire = Reviewing.wire(round)

      assert [w1, w2, w3] = wire.threads
      assert w1.walkthrough_requested == true
      assert hd(w1.comments).body == "Explain the guard"
      assert w2.walkthrough_requested == true
      assert hd(w2.comments).body == ""
      assert w3.walkthrough_requested == true
      assert w3.anchor == %{kind: :review}
    end

    test "walkthrough_requested Threads in a Pull Request flow through Rounds and are excluded from Publish.Plan and FakeForge" do
      setup_pr()
      {:ok, session} = Reviewing.open_co_review(@pr_url)
      :ok = Reviewing.agent_asks_for_review(session)

      {:ok, _req} =
        Reviewing.request_walkthrough(
          session,
          %{kind: :file, path: "lib.rs"},
          "Walk me through lib.rs"
        )

      assert Reviewing.to_hand_over(Reviewing.threads(session)) == 1
      {:ok, plan} = Reviewing.publish_plan(session)
      assert plan.kept == []
      assert plan.discarded == []

      {:ok, round} = Reviewing.hand_over_round(session)
      assert [%{id: "T1", walkthrough_requested: true}] = Reviewing.wire(round).threads

      assert {:ok, _published} = Reviewing.publish(session, :approve, "LGTM")
      [{_pr, review}] = Fake.published()
      assert review.comments == []
    end

    test "attach_walkthrough with thread: T# links requested_by_thread_id and validates T# exists",
         %{repo: repo} do
      {:ok, session} = Reviewing.request_review(repo)
      :ok = Reviewing.agent_asks_for_review(session)

      {:ok, t1} =
        Reviewing.request_walkthrough(
          session,
          %{kind: :file, path: "lib/auth.ex"},
          "Explain auth"
        )

      {:ok, _round} = Reviewing.hand_over_round(session)

      assert {:ok, {_s, wt}} = Reviewing.attach_walkthrough(repo, local_doc(), thread: "T1")
      assert wt.requested_by_thread_id == t1.id

      assert {:error, msg} = Reviewing.attach_walkthrough(repo, local_doc(), thread: "T99")
      assert msg =~ "no Thread T99"

      assert {:error, msg} = Reviewing.attach_walkthrough(repo, local_doc(), thread: "bad")
      assert msg =~ "T1"
    end

    test "Wire.round/1 includes linked Walkthrough IDs on Threads linked via requested_by_thread_id",
         %{repo: repo} do
      {:ok, session} = Reviewing.request_review(repo)
      :ok = Reviewing.agent_asks_for_review(session)

      {:ok, t1} =
        Reviewing.request_walkthrough(
          session,
          %{kind: :file, path: "lib/auth.ex"},
          "Explain auth"
        )

      {:ok, round1} = Reviewing.hand_over_round(session)
      {:ok, _} = Reviewing.acknowledge_round(round1)
      {:ok, {_, _w1}} = Reviewing.attach_walkthrough(repo, local_doc(), thread: "T1")
      :ok = Reviewing.agent_asks_for_review(session)

      {:ok, _reply} = Reviewing.reply_in_thread(t1, "Can you add one more detail?")
      {:ok, round2} = Reviewing.hand_over_round(session)

      assert [%{id: "T1", walkthrough_requested: true, walkthroughs: ["W1"]}] =
               Reviewing.wire(round2).threads
    end

    test "reopening a Walkthrough Thread and a walkthrough_requested Thread in a Pull Request carries both with reopened: true" do
      setup_pr()
      {:ok, {session, _w1}} = Reviewing.attach_walkthrough({:pr, @pr_url}, pr_doc())
      :ok = Reviewing.agent_asks_for_review(session)

      {:ok, wt_thread} =
        Reviewing.start_thread(
          session,
          %{kind: :walkthrough, walkthrough: "W1"},
          "Clarify W1"
        )

      {:ok, req_thread} =
        Reviewing.request_walkthrough(
          session,
          %{kind: :file, path: "lib.rs"},
          "Explain lib.rs"
        )

      {:ok, round1} = Reviewing.hand_over_round(session)
      {:ok, _} = Reviewing.acknowledge_round(round1)

      {:ok, _} = Reviewing.agent_resolve_in_pull_request(@pr_url, Reviewing.thread_id(wt_thread))
      {:ok, _} = Reviewing.agent_resolve_in_pull_request(@pr_url, Reviewing.thread_id(req_thread))
      :ok = Reviewing.agent_asks_for_review(session)

      {:ok, _} = Reviewing.reopen_thread(wt_thread)
      {:ok, _} = Reviewing.reopen_thread(req_thread)

      assert Reviewing.to_hand_over(Reviewing.threads(session)) == 2
      {:ok, round2} = Reviewing.hand_over_round(session)

      wire_threads = Reviewing.wire(round2).threads

      assert Enum.map(wire_threads, &{&1.id, &1.reopened}) == [
               {Reviewing.thread_id(wt_thread), true},
               {Reviewing.thread_id(req_thread), true}
             ]
    end
  end
end
