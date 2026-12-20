defmodule Akshually.WalkthroughRoundsTest do
  use Akshually.DataCase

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

    doc = %{
      "title" => "Authentication flow",
      "steps" => [
        %{
          "id" => "intro",
          "title" => "Overview",
          "body" => "High-level auth flow."
        },
        %{
          "id" => "verify",
          "title" => "Token check",
          "body" => "Checks the token.",
          "pointers" => [
            %{
              "kind" => "file",
              "path" => "lib/auth.ex",
              "start_line" => 2,
              "end_line" => 4
            }
          ]
        }
      ]
    }

    {:ok, {session, walkthrough}} = Reviewing.open_walkthrough(repo, doc)
    {:ok, repo: repo, session: session, walkthrough: walkthrough}
  end

  describe "Walkthrough Threads and Rounds" do
    test "supports Walkthrough, Step, and Step-line Anchors, Rounds, replies, resolve, reopen, and take Turn back",
         %{session: session} do
      wt_anchor = %{kind: :walkthrough, walkthrough: "W1"}
      step_anchor = %{kind: :step, walkthrough: "W1", step: "intro"}

      lines_anchor = %{
        kind: :step_lines,
        walkthrough: "W1",
        step: "verify",
        path: "lib/auth.ex",
        start: 2,
        end: 3
      }

      assert {:ok, wt_thread} =
               Reviewing.start_thread(session, wt_anchor, "Can we add a summary?")

      assert {:ok, step_thread} =
               Reviewing.start_thread(session, step_anchor, "Clarify this step")

      assert {:ok, lines_thread} =
               Reviewing.start_thread(session, lines_anchor, "Why check empty string?")

      assert Reviewing.anchor(wt_thread) == wt_anchor
      assert Reviewing.anchor(step_thread) == step_anchor
      assert Reviewing.anchor(lines_thread) == lines_anchor
      assert step_thread.excerpt == "Overview"
      assert lines_thread.excerpt == "  def verify(token) do\n    token != \"\"\n"

      # Hand over Round 1
      assert {:ok, round} = Reviewing.hand_over_round(session)
      assert round.number == 1
      assert Reviewing.turn(Reviewing.get_session!(session.id)) == :agent

      wire = Reviewing.wire(round)
      assert wire.outcome == :round
      assert wire.number == 1
      assert wire.session == session.id
      assert Enum.map(wire.threads, & &1.anchor) == [wt_anchor, step_anchor, lines_anchor]

      # Take Turn back withdraws the unacknowledged Round
      assert {:ok, taken} = Reviewing.take_turn_back(session)
      assert Reviewing.turn(taken) == :human
      assert Reviewing.pending_round(taken) == nil

      # Hand over again and acknowledge
      assert {:ok, round} = Reviewing.hand_over_round(taken)
      assert {:ok, _} = Reviewing.acknowledge_round(round)

      # Agent replies and resolves by session ID
      assert {:ok, agent_comment} =
               Reviewing.agent_reply_in_session(session.id, "T1", "Added a summary.")

      assert agent_comment.author == :agent

      assert {:ok, resolved} = Reviewing.agent_resolve_in_session(session.id, "T1")
      assert resolved.resolved_by == :agent

      # Human can reopen, reply, and resolve
      assert {:ok, reopened} = Reviewing.reopen_thread(resolved)
      assert reopened.reopened == true
      assert {:ok, _} = Reviewing.reply_in_thread(step_thread, "Follow-up question")
      assert {:ok, resolved_by_human} = Reviewing.resolve_thread(lines_thread)
      assert resolved_by_human.resolved_by == :human
    end

    test "rejects invalid Walkthrough, Step, and Step-line Anchors", %{session: session} do
      assert {:error, _} =
               Reviewing.start_thread(
                 session,
                 %{kind: :walkthrough, walkthrough: "W9"},
                 "Missing walkthrough"
               )

      assert {:error, _} =
               Reviewing.start_thread(
                 session,
                 %{kind: :step, walkthrough: "W1", step: "nonexistent"},
                 "Missing step"
               )

      assert {:error, _} =
               Reviewing.start_thread(
                 session,
                 %{
                   kind: :step_lines,
                   walkthrough: "W1",
                   step: "verify",
                   path: "lib/auth.ex",
                   start: 10,
                   end: 12
                 },
                 "Out of bounds"
               )
    end

    test "agent_reply_in_session and agent_resolve_in_session reject missing, ended, and uncarried Threads",
         %{session: session} do
      assert {:error, {:no_session_id, "missing-id"}} =
               Reviewing.agent_reply_in_session("missing-id", "T1", "hi")

      assert {:ok, _draft} =
               Reviewing.start_thread(
                 session,
                 %{kind: :walkthrough, walkthrough: "W1"},
                 "Still a draft"
               )

      assert {:error, {:unknown_thread, "T1"}} =
               Reviewing.agent_reply_in_session(session.id, "T1", "Too early")

      assert {:ok, _closed} = Reviewing.abandon(session)

      assert {:error, :ended} =
               Reviewing.agent_resolve_in_session(session.id, "T1")
    end

    test "removing a Step marks only open Step Threads Outdated, leaving Resolved Threads alone",
         %{session: session} do
      [intro_step, verify_step] = Reviewing.walkthrough(session).steps

      {:ok, resolved_thread} =
        Reviewing.start_thread(
          session,
          %{kind: :step, walkthrough: "W1", step: verify_step.step_id},
          "Already handled"
        )

      {:ok, open_thread} =
        Reviewing.start_thread(
          session,
          %{kind: :step, walkthrough: "W1", step: verify_step.step_id},
          "Still open"
        )

      {:ok, _round} = Reviewing.hand_over_round(session)
      {:ok, _} = Reviewing.agent_resolve_in_session(session.id, "T#{resolved_thread.number}")

      {:ok, _revised} =
        Reviewing.update_walkthrough(session, %{
          "title" => "Only intro",
          "steps" => [
            %{"id" => intro_step.step_id, "title" => intro_step.title, "body" => intro_step.body}
          ]
        })

      threads_by_id = session |> Reviewing.threads() |> Map.new(&{&1.id, &1})
      refute threads_by_id[resolved_thread.id].outdated
      assert threads_by_id[open_thread.id].outdated
      assert Enum.map(Reviewing.walkthrough(session).steps, & &1.step_id) == [intro_step.step_id]
    end
  end

  describe "atomic Step revisions" do
    test "matches Steps by step_id across edits and reorders, preserves visited, and marks deleted Step Threads Outdated",
         %{session: session} do
      [intro_step, verify_step] = Reviewing.walkthrough(session).steps
      assert {:ok, _} = Reviewing.mark_step_visited(verify_step)

      {:ok, intro_thread} =
        Reviewing.start_thread(
          session,
          %{kind: :step, walkthrough: "W1", step: intro_step.step_id},
          "Question on intro"
        )

      {:ok, verify_thread} =
        Reviewing.start_thread(
          session,
          %{kind: :step, walkthrough: "W1", step: verify_step.step_id},
          "Question on verify"
        )

      {:ok, verify_lines_thread} =
        Reviewing.start_thread(
          session,
          %{
            kind: :step_lines,
            walkthrough: "W1",
            step: verify_step.step_id,
            path: "lib/auth.ex",
            start: 2,
            end: 3
          },
          "Line question"
        )

      revised = %{
        "title" => "Authentication flow (v2)",
        "steps" => [
          %{
            "id" => "verify",
            "title" => "Token check (revised)",
            "body" => "Updated explanation.",
            "pointers" => [
              %{
                "kind" => "file",
                "path" => "lib/auth.ex",
                "start_line" => 2,
                "end_line" => 4
              }
            ]
          },
          %{
            "id" => "wrap-up",
            "title" => "Wrap up",
            "body" => "New closing step."
          }
        ]
      }

      assert {:ok, updated_walkthrough} = Reviewing.update_walkthrough(session, revised)
      assert updated_walkthrough.title == "Authentication flow (v2)"
      assert Reviewing.get_session!(session.id).title == "Authentication flow (v2)"

      assert [step1, step2] = updated_walkthrough.steps
      assert step1.step_id == "verify"
      assert step1.position == 1
      assert step1.title == "Token check (revised)"
      assert step1.visited == true

      assert step2.step_id == "wrap-up"
      assert step2.position == 2
      assert step2.visited == false
      assert Enum.map(Reviewing.walkthrough(session).steps, & &1.step_id) == ["verify", "wrap-up"]

      threads_by_id = session |> Reviewing.threads() |> Map.new(&{&1.id, &1})

      # Deleted step's Thread is marked Outdated with its captured Step title
      assert threads_by_id[intro_thread.id].outdated == true
      assert threads_by_id[intro_thread.id].excerpt == "Overview"

      # Edited & reordered step's Threads remain attached and not Outdated
      assert threads_by_id[verify_thread.id].outdated == false
      assert threads_by_id[verify_lines_thread.id].outdated == false
    end

    test "rejects invalid revision documents without changing existing Steps", %{session: session} do
      assert {:error, _} = Reviewing.update_walkthrough(session, %{"title" => "", "steps" => []})
      assert Enum.map(Reviewing.walkthrough(session).steps, & &1.step_id) == ["intro", "verify"]
    end

    test "rejects revising an ended standalone Walkthrough Session", %{session: session} do
      {:ok, closed} = Reviewing.abandon(session)

      assert {:error, :ended} =
               Reviewing.update_walkthrough(closed, %{
                 "title" => "Updated",
                 "steps" => [%{"id" => "s1", "title" => "S1", "body" => "Body"}]
               })
    end
  end

  describe "code pointer staleness when lines move" do
    test "marks a pointer Outdated and falls back to its captured excerpt when referenced lines shift",
         %{repo: repo, session: session} do
      [_intro, verify] = Reviewing.walkthrough(session).steps
      [pointer] = verify.pointers

      # Insert lines at the top so lines 2..4 now contain different code
      TestRepo.write!(
        repo,
        "lib/auth.ex",
        """
        # Header comment 1
        # Header comment 2
        # Header comment 3
        defmodule Auth do
          def verify(token) do
            token != ""
          end
        end
        """
      )

      resolved = Reviewing.resolve_pointer(session, pointer)
      assert resolved.outdated? == true
      assert resolved.excerpt == "  def verify(token) do\n    token != \"\"\n  end"
      assert resolved.lines == []
    end
  end
end
