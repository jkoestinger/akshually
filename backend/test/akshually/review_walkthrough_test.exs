defmodule Akshually.ReviewWalkthroughTest do
  use Akshually.DataCase

  alias Akshually.Changeset
  alias Akshually.Changeset.FileDiff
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

    # Modify lib/auth.ex on the feature branch; leave lib/caller.ex unchanged.
    TestRepo.write!(
      repo,
      "lib/auth.ex",
      """
      defmodule Auth do
        def verify(token) do
          is_binary(token) and token != ""
        end

        def admin?(token) do
          token == "admin"
        end
      end
      """
    )

    {:ok, repo: repo}
  end

  defp sample_doc(title, pointers \\ []) do
    %{
      "title" => title,
      "steps" => [
        %{
          "id" => "intro",
          "title" => "Overview",
          "body" => "High-level summary."
        },
        %{
          "id" => "detail",
          "title" => "Key change",
          "body" => "Explains the change.",
          "pointers" => pointers
        }
      ]
    }
  end

  describe "attaching Walkthroughs to a local Review Session" do
    test "opens a local Session in the agent's Turn without locking agent role, so draft or review sets it cleanly",
         %{repo: repo} do
      doc = sample_doc("Changeset overview")

      assert {:ok, {session, wt}} = Reviewing.attach_walkthrough(repo, doc)
      assert session.source == :local
      assert session.agent == nil
      assert session.turn == :agent
      assert Reviewing.walkthrough_id(wt) == "W1"

      # A subsequent `review` call locks the role as :author and hands Turn to the human.
      assert {:ok, reviewed} = Reviewing.request_review(repo)
      assert reviewed.id == session.id
      assert reviewed.agent == :author
      :ok = Reviewing.agent_asks_for_review(reviewed)
      assert Reviewing.get_session!(session.id).turn == :human

      refute Reviewing.has_rounds?(reviewed)
      {:ok, _thread} = Reviewing.start_thread(reviewed, %{kind: :review}, "Looks good")
      {:ok, _round} = Reviewing.hand_over_round(reviewed)
      assert Reviewing.has_rounds?(reviewed)
    end

    test "subsequent draft after walkthrough --review sets agent role to :co_reviewer", %{
      repo: repo
    } do
      doc = sample_doc("Co-review tour")

      assert {:ok, {session, wt}} = Reviewing.attach_walkthrough(repo, doc)
      assert session.agent == nil
      assert session.turn == :agent
      assert Reviewing.walkthrough_id(wt) == "W1"

      anchor = %{kind: :lines, path: "lib/auth.ex", side: :new, start: 3, end: 3}
      assert {:ok, _thread} = Reviewing.agent_draft_local(repo, anchor, "Check empty string.")

      updated = Reviewing.get_session!(session.id)
      assert updated.agent == :co_reviewer
      assert updated.turn == :agent

      # Calling review after draft keeps :co_reviewer.
      assert {:ok, reviewed} = Reviewing.request_review(repo)
      assert reviewed.agent == :co_reviewer
    end

    test "a Review Session holds multiple Walkthroughs (W1, W2) and supports updating by ID", %{
      repo: repo
    } do
      {:ok, {session, w1}} = Reviewing.attach_walkthrough(repo, sample_doc("Overview"))
      {:ok, {session2, w2}} = Reviewing.attach_walkthrough(repo, sample_doc("Deep dive"))

      assert session2.id == session.id
      assert Reviewing.walkthrough_id(w1) == "W1"
      assert Reviewing.walkthrough_id(w2) == "W2"

      assert Enum.map(Reviewing.walkthroughs(session), &Reviewing.walkthrough_id/1) == [
               "W1",
               "W2"
             ]

      # Mark step 1 of W1 visited before updating W1.
      [step1 | _] = Reviewing.walkthroughs(session) |> hd() |> Map.fetch!(:steps)
      {:ok, _} = Reviewing.mark_step_visited(step1)

      revised_doc = %{
        "title" => "Overview (v2)",
        "steps" => [
          %{"id" => "intro", "title" => "Revised intro", "body" => "Updated prose."},
          %{"id" => "new-step", "title" => "Extra detail", "body" => "Added step."}
        ]
      }

      assert {:ok, {_, updated_w1}} =
               Reviewing.attach_walkthrough(repo, revised_doc, id: "W1")

      assert Reviewing.walkthrough_id(updated_w1) == "W1"
      assert updated_w1.title == "Overview (v2)"
      assert Enum.map(updated_w1.steps, & &1.step_id) == ["intro", "new-step"]
      # Preserves visited state on retained Step ID.
      assert hd(updated_w1.steps).visited == true
      assert List.last(updated_w1.steps).visited == false

      # Unknown Walkthrough ID fails cleanly.
      assert {:error, _} = Reviewing.attach_walkthrough(repo, revised_doc, id: "W99")
    end

    test "refuses attaching to an ended local Review Session", %{repo: repo} do
      {:ok, session} = Reviewing.request_review(repo)
      {:ok, _approved} = Reviewing.approve(session)

      assert {:error, :ended} = Reviewing.attach_walkthrough(repo, sample_doc("Too late"))
    end
  end

  describe "diff and file code pointers in local Review Walkthroughs" do
    test "resolves diff pointers (new and old side) with hunk kinds, expandable context, and Outdated on edit",
         %{repo: repo} do
      doc =
        sample_doc("Auth diff", [
          %{
            "kind" => "diff",
            "path" => "lib/auth.ex",
            "side" => "new",
            "start_line" => 3,
            "end_line" => 3,
            "caption" => "Type guard added"
          },
          %{
            "kind" => "diff",
            "path" => "lib/auth.ex",
            "side" => "old",
            "start_line" => 3,
            "end_line" => 3,
            "caption" => "Previous check"
          },
          %{
            "kind" => "file",
            "path" => "lib/caller.ex",
            "start_line" => 2,
            "end_line" => 2,
            "caption" => "Unchanged caller"
          }
        ])

      assert {:ok, {session, wt}} = Reviewing.attach_walkthrough(repo, doc)
      [_intro, detail] = wt.steps
      [new_ptr, old_ptr, file_ptr] = detail.pointers

      assert new_ptr["excerpt"] =~ "is_binary(token)"
      assert old_ptr["excerpt"] =~ ~s(token != "")
      assert file_ptr["excerpt"] =~ "Auth.verify(token)"

      resolved_new =
        Reviewing.resolve_pointer(session, new_ptr, context_above: 1, context_below: 1)

      refute resolved_new.outdated?
      target_new = Enum.filter(resolved_new.lines, & &1.target?)
      assert length(target_new) == 1
      assert hd(target_new).kind == :added
      assert hd(target_new).new == 3

      resolved_old =
        Reviewing.resolve_pointer(session, old_ptr, context_above: 1, context_below: 1)

      refute resolved_old.outdated?
      target_old = Enum.filter(resolved_old.lines, & &1.target?)
      assert length(target_old) == 1
      assert hd(target_old).kind == :removed
      assert hd(target_old).old == 3

      resolved_file = Reviewing.resolve_pointer(session, file_ptr)
      refute resolved_file.outdated?
      assert Enum.any?(resolved_file.lines, &(&1.number == 2 and &1.target?))

      # Editing the pointed diff line makes the diff pointer Outdated with captured excerpt.
      TestRepo.write!(
        repo,
        "lib/auth.ex",
        """
        defmodule Auth do
          def verify(token) do
            byte_size(token) > 0
          end
        end
        """
      )

      stale = Reviewing.resolve_pointer(session, new_ptr)
      assert stale.outdated?
      assert stale.excerpt =~ "is_binary(token)"
    end

    test "expands diff pointer context above and below hunk boundaries in exact line order", %{
      repo: repo
    } do
      original = Enum.map_join(1..20, "\n", &"line_#{&1}()") <> "\n"

      updated =
        1..20
        |> Enum.map_join("\n", fn
          10 -> "line_10_changed()"
          n -> "line_#{n}()"
        end)
        |> Kernel.<>("\n")

      TestRepo.git!(repo, ["checkout", "-q", "main"])
      TestRepo.write!(repo, "lib/long.ex", original)
      TestRepo.commit!(repo, "Add long file")
      TestRepo.git!(repo, ["checkout", "-q", "feature"])
      TestRepo.git!(repo, ["merge", "-q", "main"])
      TestRepo.write!(repo, "lib/long.ex", updated)

      doc =
        sample_doc("Long diff", [
          %{
            "kind" => "diff",
            "path" => "lib/long.ex",
            "start_line" => 10,
            "end_line" => 10
          },
          %{
            "kind" => "diff",
            "path" => "lib/long.ex",
            "side" => "old",
            "start_line" => 10,
            "end_line" => 10
          }
        ])

      assert {:ok, {session, wt}} = Reviewing.attach_walkthrough(repo, doc)
      [_intro, detail] = wt.steps
      [new_ptr, old_ptr] = detail.pointers

      # Omitting `side` on a diff pointer defaults to "new".
      assert new_ptr["side"] == "new"

      # 4 hunk lines precede index 4 (lines 7, 8, 9, removed 10) and 3 follow (lines 11, 12, 13),
      # so context_above: 6 and context_below: 5 expand 2 lines past both hunk edges.
      expanded = Reviewing.resolve_pointer(session, new_ptr, context_above: 6, context_below: 5)
      refute expanded.outdated?
      assert expanded.from_line == 5
      assert expanded.to_line == 15
      assert expanded.total_lines == 20
      assert expanded.can_expand_above?
      assert expanded.can_expand_below?

      assert Enum.map(expanded.lines, &{&1.kind, &1.side, &1.number}) == [
               {:context, :new, 5},
               {:context, :new, 6},
               {:context, :new, 7},
               {:context, :new, 8},
               {:context, :new, 9},
               {:removed, :old, 10},
               {:added, :new, 10},
               {:context, :new, 11},
               {:context, :new, 12},
               {:context, :new, 13},
               {:context, :new, 14},
               {:context, :new, 15}
             ]

      assert List.first(expanded.lines).html =~ "line_5"
      assert List.last(expanded.lines).html =~ "line_15"

      full = Reviewing.resolve_pointer(session, new_ptr, context_above: 20, context_below: 20)
      assert full.from_line == 1
      assert full.to_line == 20
      refute full.can_expand_above?
      refute full.can_expand_below?

      expanded_old =
        Reviewing.resolve_pointer(session, old_ptr, context_above: 5, context_below: 6)

      refute expanded_old.outdated?
      assert Enum.find(expanded_old.lines, &(&1.kind == :added)).side == :new
      assert Enum.find(expanded_old.lines, &(&1.kind == :removed)).side == :old
      assert Enum.find(expanded_old.lines, &(&1.kind == :context and &1.number == 7)).side == :old
    end
  end

  describe "Walkthroughs attached to Pull Request Review Sessions" do
    setup do
      pr =
        Fake.put(
          repo: "acme/web",
          number: 42,
          title: "Refactor lib",
          author: "maria",
          head_branch: "refactor",
          head_sha: "sha-v1",
          base_sha: "base-0",
          changeset: Fake.lib_changeset(),
          files: %{
            "src/unchanged.rs" => "fn main() {\n    call_helper();\n}\n"
          }
        )

      {:ok, pr: pr}
    end

    test "attaches multiple Walkthroughs to a PR Session as co-Reviewer and reads file pointers from Forge at head_sha",
         %{pr: pr} do
      doc =
        sample_doc("PR overview", [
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
            "end_line" => 2,
            "caption" => "Unchanged entry point"
          }
        ])

      assert {:ok, {session, w1}} = Reviewing.attach_walkthrough({:pr, @pr_url}, doc)
      assert session.source == :pull_request
      assert session.agent == :co_reviewer
      assert session.turn == :agent
      assert Reviewing.walkthrough_id(w1) == "W1"

      [_intro, detail] = w1.steps
      [diff_ptr, file_ptr] = detail.pointers

      assert diff_ptr["excerpt"] == "fn b() { 1 }\nfn c() {}"
      assert file_ptr["excerpt"] == "fn main() {\n    call_helper();"

      Fake.reset_calls()
      resolved_file = Reviewing.resolve_pointer(session, file_ptr)
      refute resolved_file.outdated?
      assert Enum.any?(resolved_file.lines, &(&1.number == 1 and &1.target?))

      assert Enum.any?(Fake.calls(), fn
               {:file, called_pr} -> called_pr.head_sha == "sha-v1"
               _ -> false
             end)

      resolved_diff = Reviewing.resolve_pointer(session, diff_ptr)
      refute resolved_diff.outdated?
      assert Enum.count(resolved_diff.lines, & &1.target?) == 2

      # Pushing a new head_sha and reloading the PR makes changed diff pointers Outdated.
      new_patch = "@@ -1,2 +1,2 @@\n fn a() {}\n-fn b() {}\n+fn b() { 2 }\n"

      new_changeset = %Changeset{
        files: [%FileDiff{path: "lib.rs", lines: Changeset.parse_patch(new_patch)}],
        read: fn
          :old, "lib.rs" -> "fn a() {}\nfn b() {}\n"
          :new, "lib.rs" -> "fn a() {}\nfn b() { 2 }\n"
        end
      }

      Fake.push(pr, head_sha: "sha-v2", changeset: new_changeset, files: %{})
      assert :ok = Reviewing.reload_pull_request(session, :human)

      stale_diff = Reviewing.resolve_pointer(session, diff_ptr)
      assert stale_diff.outdated?
      assert stale_diff.excerpt == "fn b() { 1 }\nfn c() {}"

      stale_file = Reviewing.resolve_pointer(session, file_ptr)
      assert stale_file.outdated?
      assert stale_file.excerpt == "fn main() {\n    call_helper();"
    end

    test "does not open an orphan Session when --id or --thread is invalid or has no open Session",
         %{repo: repo} do
      doc = %{
        "title" => "Bad opts",
        "steps" => [%{"title" => "One", "body" => "Body"}]
      }

      assert {:error, msg1} = Reviewing.attach_walkthrough(repo, doc, id: "bad")
      assert msg1 =~ "W1"
      assert Reviewing.list_sessions!() == []

      assert {:error, msg2} = Reviewing.attach_walkthrough(repo, doc, thread: "bad")
      assert msg2 =~ "T1"
      assert Reviewing.list_sessions!() == []

      assert {:error, msg3} = Reviewing.attach_walkthrough(repo, doc, id: "W1")
      assert msg3 =~ "no Session"
      assert Reviewing.list_sessions!() == []

      assert {:error, msg4} = Reviewing.attach_walkthrough(repo, doc, thread: "T1")
      assert msg4 =~ "no Session"
      assert Reviewing.list_sessions!() == []
    end

    test "serialises concurrent attach_walkthrough calls so W1 and W2 never collide", %{
      repo: repo
    } do
      {:ok, session} = Reviewing.request_review(repo)

      doc = fn title ->
        %{"title" => title, "steps" => [%{"title" => "Step", "body" => "Body"}]}
      end

      results =
        ["First", "Second"]
        |> Enum.map(&Task.async(fn -> Reviewing.attach_walkthrough(repo, doc.(&1)) end))
        |> Enum.map(&Task.await(&1, 5_000))

      assert [{:ok, {_, wt_a}}, {:ok, {_, wt_b}}] = results
      assert Enum.sort([wt_a.number, wt_b.number]) == [1, 2]
      assert length(Reviewing.walkthroughs(session)) == 2
    end
  end
end
