defmodule Akshually.CoReviewTest do
  # An agent as co-Reviewer of a Pull Request, through the domain's code interface and a fake
  # Forge: it adds Drafts, the human keeps, edits, discards or questions them, and only what
  # the human keeps is Published. The behaviour is the Rust core's (`tests/co_review.rs`).
  use Akshually.DataCase

  alias Akshually.Changeset
  alias Akshually.Changeset.FileDiff
  alias Akshually.Forge.Fake
  alias Akshually.Reviewing

  @url "https://github.com/acme/web/pull/7"
  @text "fn login() {\n    sso();\n}\n"

  setup do
    Fake.reset()
    Fake.login_as("lee")

    changeset = %Changeset{
      files: [
        %FileDiff{path: "login.rs", status: :modified},
        %FileDiff{path: "README.md", status: :modified}
      ],
      read: fn _side, _path -> @text end
    }

    pr =
      Fake.put(
        repo: "acme/web",
        number: 7,
        title: "Add SSO login",
        author: "maria",
        head_branch: "sso",
        changeset: changeset
      )

    {:ok, pr: pr}
  end

  defp lines(first, last),
    do: %{kind: :lines, path: "login.rs", side: :new, start: first, end: last}

  defp session!, do: List.first(Reviewing.list_sessions!())

  defp comment_of(thread), do: thread |> Reviewing.comments() |> List.first()

  describe "a Draft by the agent" do
    test "opens the Pull Request's Session with the agent as co-Reviewer, in the agent's Turn" do
      {:ok, thread} = Reviewing.agent_draft(@url, lines(2, 2), "Which provider?")

      session = session!()
      assert session.source == :pull_request
      assert session.agent == :co_reviewer
      assert session.turn == :agent
      assert Reviewing.thread_id(thread) == "T1"

      comment = comment_of(thread)
      assert {comment.author, comment.body} == {:agent, "Which provider?"}
      assert Reviewing.agent_draft?(comment)
      refute Reviewing.draft?(comment)
    end

    test "takes every Anchor kind, and a suggestion, into the one Session" do
      {:ok, t1} = Reviewing.agent_draft(@url, lines(2, 2), "Name it.", "    okta();\n")
      {:ok, t2} = Reviewing.agent_draft(@url, %{kind: :file, path: "README.md"}, "Link the docs.")
      {:ok, t3} = Reviewing.agent_draft(@url, %{kind: :review}, "Small and clear.")

      assert [_one] = Reviewing.list_sessions!()
      assert Enum.map([t1, t2, t3], &Reviewing.thread_id/1) == ["T1", "T2", "T3"]
      assert comment_of(t1).suggestion == "    okta();\n"
    end

    test "is refused when its Anchor isn't in the Changeset or its suggestion can't go there" do
      assert {:error, error} = Reviewing.agent_draft(@url, lines(9, 9), "Hm.")
      assert Exception.message(error) =~ "login.rs has no new lines 9-9"

      assert {:error, error} =
               Reviewing.agent_draft(@url, %{kind: :file, path: "README.md"}, "Hm.", "x")

      assert Exception.message(error) =~ "only lines of the new side take a suggestion"

      assert {:error, error} =
               Reviewing.agent_draft(@url, %{kind: :file, path: "nope.rs"}, "Hm.")

      assert Exception.message(error) =~ "nope.rs isn't changed"
    end

    test "is refused on lines outside the hunks of the Pull Request's diff, saying to take the file" do
      text = Enum.map_join(1..20, &"line #{&1}\n")

      patch =
        "@@ -3,3 +3,3 @@\n line 3\n-old\n+line 4\n line 5\n@@ -14,2 +14,2 @@\n line 14\n+line 15\n"

      Fake.put(
        repo: "acme/web",
        number: 9,
        author: "maria",
        changeset: %Changeset{
          files: [
            %FileDiff{path: "login.rs", status: :modified, lines: Changeset.parse_patch(patch)}
          ],
          read: fn _side, _path -> text end
        }
      )

      url = "https://github.com/acme/web/pull/9"

      anchor = fn first, last ->
        %{kind: :lines, path: "login.rs", side: :new, start: first, end: last}
      end

      assert {:error, outside} = Reviewing.agent_draft(url, anchor.(1, 1), "Hm.")
      assert {:error, across} = Reviewing.agent_draft(url, anchor.(5, 14), "Hm.")
      assert {:ok, _inside} = Reviewing.agent_draft(url, anchor.(3, 5), "Fine.")
      assert {:ok, _second} = Reviewing.agent_draft(url, anchor.(14, 15), "Fine.")

      assert Exception.message(outside) =~ "aren't within one hunk"
      assert Exception.message(outside) =~ "comment on the whole file instead"
      assert Exception.message(across) =~ "aren't within one hunk"
    end

    test "takes a line in a one-line hunk, whose header has no counts" do
      Fake.put(
        repo: "acme/web",
        number: 10,
        author: "maria",
        changeset: %Changeset{
          files: [
            %FileDiff{
              path: "login.rs",
              status: :modified,
              lines: Changeset.parse_patch("@@ -2 +2 @@\n-two\n+three\n")
            }
          ],
          read: fn _side, _path -> "one\nthree\n" end
        }
      )

      anchor = %{kind: :lines, path: "login.rs", side: :new, start: 2, end: 2}

      assert {:ok, _thread} =
               Reviewing.agent_draft("https://github.com/acme/web/pull/10", anchor, "Fine.")
    end

    test "is refused with the Forge's message when the file can't be downloaded" do
      Fake.put(
        repo: "acme/web",
        number: 8,
        author: "maria",
        changeset: %Changeset{
          files: [%FileDiff{path: "login.rs", status: :modified}],
          read: fn _side, _path -> {:error, "acme/web: login.rs doesn't exist"} end
        }
      )

      assert {:error, error} =
               Reviewing.agent_draft("https://github.com/acme/web/pull/8", lines(1, 1), "Hm.")

      assert Exception.message(error) =~ "login.rs doesn't exist"
    end

    test "does not take the Turn from a human who has the Pull Request open already" do
      {:ok, mine} = Reviewing.open_pull_request(@url)

      Reviewing.agent_draft(@url, %{kind: :review}, "Small and clear.")

      session = Reviewing.get_session!(mine.id)
      assert session.agent == :co_reviewer
      assert session.turn == :human
    end
  end

  describe "questions on the agent's Drafts" do
    setup do
      {:ok, questioned} = Reviewing.agent_draft(@url, lines(2, 2), "Validate the state.")
      {:ok, other} = Reviewing.agent_draft(@url, %{kind: :review}, "Small and clear.")
      {:ok, session} = Reviewing.open_co_review(@url)
      Reviewing.agent_asks_for_review(session)
      {:ok, session: Reviewing.get_session!(session.id), questioned: questioned, other: other}
    end

    test "the agent's review call makes it the human's Turn", %{session: session} do
      assert session.turn == :human
    end

    test "reach the agent as a Round, with only the question and not the human's own Drafts",
         %{session: session, questioned: questioned, other: other} do
      {:ok, mine} = Reviewing.start_thread(session, %{kind: :file, path: "README.md"}, "Docs?")
      {:ok, _} = Reviewing.reply_in_thread(questioned, "Which state? There are two.")
      assert Reviewing.to_hand_over(Reviewing.threads(session)) == 1

      assert {:ok, round} = Reviewing.hand_over_round(session)

      assert %{outcome: :round, threads: [%{id: "T1", comments: [comment]}]} =
               Reviewing.wire(round)

      assert comment.body == "Which state? There are two."
      assert Reviewing.get_session!(session.id).turn == :agent
      assert Reviewing.agent_draft?(comment_of(questioned))
      assert Reviewing.agent_draft?(comment_of(other))
      assert Reviewing.draft?(comment_of(mine))
    end

    test "handing over with no question is refused", %{session: session} do
      {:ok, _mine} = Reviewing.start_thread(session, %{kind: :file, path: "README.md"}, "Docs?")

      assert {:error, error} = Reviewing.hand_over_round(session)
      assert Exception.message(error) =~ "there are no Drafts to hand over"
    end

    test "are answered by the co-Reviewer in their Threads only, and only the Draft is Published",
         %{session: session, questioned: questioned, other: other} do
      {:ok, _} = Reviewing.reply_in_thread(questioned, "Which state?")
      {:ok, _round} = Reviewing.hand_over_round(session)

      assert {:ok, _} = Reviewing.agent_reply_in_pull_request(@url, "T1", "The OAuth `state`.")

      assert {:error, {:unknown_thread, "T2"}} =
               Reviewing.agent_reply_in_pull_request(@url, "T2", "Never asked.")

      assert {:ok, _} = Reviewing.agent_resolve_in_pull_request(@url, "T1")
      assert Reviewing.get_thread!(questioned.id).resolved_by == :agent

      assert Enum.map(Reviewing.comments(questioned), &{&1.author, &1.body}) == [
               {:agent, "Validate the state."},
               {:human, "Which state?"},
               {:agent, "The OAuth `state`."}
             ]

      {:ok, _} = Reviewing.keep_draft(comment_of(questioned))
      assert {:ok, _} = Reviewing.publish(session!(), :request_changes, "")
      assert [{_pr, review}] = Fake.published()
      assert Enum.map(review.comments, & &1.body) == ["Validate the state."]
      assert Reviewing.agent_draft?(comment_of(other))
    end

    test "an answer to a Pull Request nobody opened is refused and opens nothing" do
      Fake.put(repo: "acme/web", number: 8, title: "Other")

      assert {:error, {:no_session, _}} =
               Reviewing.agent_reply_in_pull_request(
                 "https://github.com/acme/web/pull/8",
                 "T1",
                 "Hi."
               )

      assert length(Reviewing.list_sessions!()) == 1
    end
  end

  describe "how the Session ends" do
    test "Published with a co-Reviewer in it is kept for the agent's review call" do
      {:ok, _} = Reviewing.agent_draft(@url, %{kind: :review}, "Small and clear.")
      {:ok, thread} = Reviewing.agent_draft(@url, %{kind: :review}, "Fine.")
      {:ok, _} = Reviewing.keep_draft(comment_of(thread))

      {:ok, published} = Reviewing.publish(session!(), :approve, "LGTM")

      assert Reviewing.outcome(published) == :published
      assert [%{id: id}] = Reviewing.list_sessions!()
      assert id == published.id
      assert {:ok, ^id} = Reviewing.open_co_review(@url) |> then(fn {:ok, s} -> {:ok, s.id} end)
    end

    test "Published or closed by the human alone: a later agent's call is not told how, and starts afresh" do
      {:ok, session} = Reviewing.open_pull_request(@url)
      {:ok, _} = Reviewing.start_thread(session, %{kind: :review}, "Fine.")
      {:ok, _} = Reviewing.publish(session, :approve, "")
      # The human still sees it, Published.
      assert [%{id: id}] = Reviewing.list_sessions!()
      assert id == session.id

      {:ok, fresh} = Reviewing.open_co_review(@url)

      assert fresh.id != session.id
      assert fresh.ending == nil
      assert [%{id: only}] = Reviewing.list_sessions!()
      assert only == fresh.id

      {:ok, _} = Reviewing.abandon(fresh)
      assert [_agent_is_to_be_told] = Reviewing.list_sessions!()
    end

    test "closing a co-review tells the co-Reviewer it was Abandoned" do
      {:ok, _} = Reviewing.agent_draft(@url, %{kind: :review}, "Fine.")

      {:ok, closed} = Reviewing.abandon(session!())

      assert Reviewing.outcome(closed) == :abandoned
      assert [_still_listed] = Reviewing.list_sessions!()
    end
  end

  describe "the human's say over the agent's Drafts" do
    test "discarding a Draft that has a question on it takes the Thread and the question" do
      {:ok, questioned} = Reviewing.agent_draft(@url, lines(2, 2), "Validate the state.")
      {:ok, _question} = Reviewing.reply_in_thread(questioned, "Which state?")
      {:ok, kept} = Reviewing.agent_draft(@url, %{kind: :review}, "Small and clear.")

      assert :ok = Reviewing.discard_draft(comment_of(questioned))

      assert Reviewing.threads(session!()) |> Enum.map(& &1.id) == [kept.id]
      assert Reviewing.to_hand_over(Reviewing.threads(session!())) == 0
    end

    test "a kept Draft becomes the human's own, and only kept ones are Published" do
      {:ok, kept} = Reviewing.agent_draft(@url, lines(2, 2), "Name the provider.")
      {:ok, edited} = Reviewing.agent_draft(@url, %{kind: :file, path: "README.md"}, "Docs?")
      {:ok, discarded} = Reviewing.agent_draft(@url, %{kind: :review}, "Looks fine.")
      {:ok, unvetted} = Reviewing.agent_draft(@url, %{kind: :file, path: "login.rs"}, "Test?")

      assert {:ok, comment} = Reviewing.keep_draft(comment_of(kept))
      assert comment.author == :human
      refute Reviewing.agent_draft?(comment)
      assert Reviewing.draft?(comment)

      assert {:ok, comment} =
               Reviewing.edit_draft(comment_of(edited), "Link the SSO docs here.", nil)

      assert {comment.author, comment.body} == {:human, "Link the SSO docs here."}
      assert :ok = Reviewing.discard_draft(comment_of(discarded))

      assert Reviewing.threads(session!()) |> Enum.map(& &1.id) == [
               kept.id,
               edited.id,
               unvetted.id
             ]

      assert Reviewing.agent_draft?(comment_of(unvetted))

      assert {:ok, plan} = Reviewing.publish_plan(session!())
      assert Enum.map(plan.kept, fn {thread, _} -> thread.id end) == [kept.id, edited.id]
      assert Enum.map(plan.discarded, fn {thread, _} -> thread.id end) == [unvetted.id]

      assert {:ok, _} = Reviewing.publish(session!(), :request_changes, "")
      assert [{_pr, review}] = Fake.published()

      assert Enum.map(review.comments, & &1.body) == [
               "Name the provider.",
               "Link the SSO docs here."
             ]
    end

    test "an edit can change or drop the suggestion" do
      {:ok, thread} = Reviewing.agent_draft(@url, lines(2, 2), "Name it.", "    okta();\n")

      {:ok, comment} = Reviewing.edit_draft(comment_of(thread), "Name it.", nil)

      assert comment.suggestion == nil
    end

    test "only an agent's Draft can be kept" do
      {:ok, session} = Reviewing.open_pull_request(@url)
      {:ok, mine} = Reviewing.start_thread(session, %{kind: :review}, "Mine.")
      {:ok, theirs} = Reviewing.agent_draft(@url, %{kind: :review}, "Theirs.")
      {:ok, kept} = Reviewing.keep_draft(comment_of(theirs))

      assert {:error, _} = Reviewing.keep_draft(comment_of(mine))
      assert {:error, _} = Reviewing.keep_draft(kept)
    end
  end
end
