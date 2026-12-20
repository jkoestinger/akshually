defmodule Akshually.PublishTest do
  # Publishing the human's Drafts on a Pull Request as one review, through the domain's code
  # interface and a fake Forge that records what it is sent. The behaviour is the Rust core's
  # (`tests/publish.rs`).
  use Akshually.DataCase

  alias Akshually.Changeset
  alias Akshually.Changeset.FileDiff
  alias Akshually.Forge.Fake
  alias Akshually.Forge.RemoteThread
  alias Akshually.Reviewing
  alias Akshually.Reviewing.Publish.Plan

  @url "https://github.com/acme/web/pull/482"
  @text "one\ntwo\nthree\n"

  setup do
    Fake.reset()
    Fake.login_as("lee")

    changeset = %Changeset{
      files: [%FileDiff{path: "lib.rs", status: :modified}],
      read: fn _side, "lib.rs" -> @text end
    }

    remote = %RemoteThread{
      id: "PRRT_1",
      kind: :lines,
      path: "lib.rs",
      side: :new,
      start_line: 2,
      end_line: 2,
      comments: [%RemoteThread.Comment{author: "bob", body: "Why?"}]
    }

    pr =
      Fake.put(
        repo: "acme/web",
        number: 482,
        title: "Add retries",
        author: "maria",
        head_sha: "head1",
        changeset: changeset,
        threads: [remote]
      )

    {:ok, session} = Reviewing.open_pull_request(@url)
    {:ok, session: session, pr: pr, remote: remote}
  end

  defp draft!(session, anchor, body, suggestion \\ nil) do
    {:ok, thread} = Reviewing.start_thread(session, anchor, body, suggestion)
    thread
  end

  defp lines(first, last),
    do: %{kind: :lines, path: "lib.rs", side: :new, start: first, end: last}

  describe "Publish" do
    test "sends every kept Draft, the summary and the Verdict as one review", %{
      session: session,
      remote: remote
    } do
      draft!(session, lines(2, 3), "Extract this.", "two();\n")
      draft!(session, %{kind: :file, path: "lib.rs"}, "Link the docs.")
      draft!(session, %{kind: :review}, "Overall: close.")
      {:ok, _} = Reviewing.reply_in_forge_thread(session, remote, "Agreed.")
      {:ok, _} = Reviewing.reply_in_forge_thread(session, remote, "Thanks.")

      assert {:ok, _published} = Reviewing.publish(session, :request_changes, "  A few things.  ")

      assert [{pr, review}] = Fake.published()
      assert pr.head_sha == "head1"
      assert review.verdict == :request_changes
      assert review.body == "A few things.\n\nOverall: close."

      assert [lines_comment, file_comment] = review.comments

      assert lines_comment == %Akshually.Forge.Review.Comment{
               anchor: %{kind: :lines, path: "lib.rs", side: :new, start: 2, end: 3},
               body: "Extract this.",
               suggestion: "two();\n"
             }

      assert file_comment.anchor == %{kind: :file, path: "lib.rs"}

      assert review.replies == [
               %Akshually.Forge.Review.Reply{thread: "PRRT_1", body: "Agreed.\n\nThanks."}
             ]
    end

    test "ends the Session as Published, with the Verdict and the review's page", %{
      session: session
    } do
      draft!(session, %{kind: :review}, "Fine.")

      assert {:ok, published} = Reviewing.publish(session, :approve, "")

      assert Reviewing.outcome(published) == :published

      assert Reviewing.publication(published) == %{
               verdict: :approve,
               url: "https://github.com/acme/web/pull/482#pullrequestreview-1"
             }
    end

    test "turns the Drafts sent into Published Comments, which take no edits", %{session: session} do
      thread = draft!(session, %{kind: :review}, "Fine.")

      {:ok, _} = Reviewing.publish(session, :approve, "")

      [comment] = Reviewing.comments(thread)
      refute Reviewing.draft?(comment)
      assert {:error, _} = Reviewing.edit_draft(comment, "Changed my mind.", nil)
    end

    test "leaves out a new Thread gone Outdated", %{session: session} do
      outdated = draft!(session, lines(1, 1), "Stale.")
      outdated |> Ash.Changeset.for_update(:reanchor, %{outdated: true}) |> Ash.update!()
      draft!(session, %{kind: :review}, "Fine.")

      {:ok, plan} = Reviewing.publish_plan(session)
      {:ok, _} = Reviewing.publish(session, :feedback, "")

      assert [{_, review}] = Fake.published()
      assert review.comments == []
      assert review.body == "Fine."
      assert plan.discarded |> Enum.map(fn {thread, _} -> thread.id end) == [outdated.id]
    end

    test "takes no more Drafts once Published", %{session: session} do
      draft!(session, %{kind: :review}, "Fine.")
      {:ok, _} = Reviewing.publish(session, :approve, "")

      assert {:error, _} = Reviewing.start_thread(session, %{kind: :review}, "One more.")
      assert {:error, error} = Reviewing.publish(session, :approve, "")
      assert error =~ "Published already"
      assert length(Fake.published()) == 1
    end

    test "refused by the Forge leaves the Drafts and the Session as they were", %{
      session: session,
      pr: pr
    } do
      thread = draft!(session, %{kind: :review}, "Fine.")

      Fake.refuse_publish(
        pr,
        {:api, %Akshually.Forge.Host{host: "github.com"}, 422, "Line could not be resolved"}
      )

      assert {:error, message} = Reviewing.publish(session, :approve, "")

      assert message == "github.com answered HTTP 422: Line could not be resolved"
      assert [comment] = Reviewing.comments(thread)
      assert Reviewing.draft?(comment)
      assert Reviewing.outcome(Reviewing.get_session!(session.id)) == nil
    end

    test "is refused with a reload when the Pull Request has new commits", %{
      session: session,
      pr: pr
    } do
      draft!(session, %{kind: :review}, "Fine.")
      Fake.refuse_publish(pr, {:moved, "github.com/acme/web#482"})

      assert {:error, message} = Reviewing.publish(session, :approve, "")

      assert message ==
               "github.com/acme/web#482 has new commits since it was opened: reload it, then Publish"
    end

    test "is refused with a Verdict the Forge doesn't offer: the human's own Pull Request takes only feedback" do
      Fake.login_as("Maria")
      {:ok, session} = Reviewing.open_pull_request(@url)
      draft!(session, %{kind: :review}, "Fine.")

      assert {:ok, %Plan{} = plan} = Reviewing.publish_plan(session)
      assert plan.verdicts == [:feedback]
      assert plan.own?

      assert {:error, message} = Reviewing.publish(session, :approve, "")
      assert message == "the Forge doesn't accept the Verdict approve here"
      assert Fake.published() == []
    end

    test "is refused for anything but an approval with nothing to say", %{session: session} do
      assert {:error, message} = Reviewing.publish(session, :feedback, " ")

      assert message == "only an approval can be published without a summary or a Comment"
      assert Fake.published() == []
      assert {:ok, _} = Reviewing.publish(session, :approve, "")
    end

    test "can't be started twice at once", %{session: session} do
      draft!(session, %{kind: :review}, "Fine.")
      Fake.hold_publish(self())

      first = Task.async(fn -> Reviewing.publish(session, :approve, "") end)
      assert_receive {:publishing, holder}

      assert {:error, "this Session is being published"} =
               Reviewing.publish(session, :approve, "")

      send(holder, :go)
      assert {:ok, _} = Task.await(first)
      assert length(Fake.published()) == 1
    end

    test "keeps the replies in a Thread that vanished from the Forge out of the review, not failing it",
         %{session: session, remote: remote, pr: pr} do
      draft!(session, %{kind: :review}, "Fine.")
      {:ok, _} = Reviewing.reply_in_forge_thread(session, remote, "Agreed.")
      Fake.push(pr, threads: [])

      assert {:ok, %Plan{} = plan} = Reviewing.publish_plan(session)
      assert {:ok, _published} = Reviewing.publish(session, :approve, "")

      assert [%{forge_id: "PRRT_1"}] = for({thread, _} <- plan.discarded, do: thread)
      assert [{_pr, review}] = Fake.published()
      assert review.replies == []
      assert review.body == "Fine."
    end

    test "still ends the Session when a sent Draft was discarded during the Forge's answer", %{
      session: session
    } do
      draft!(session, %{kind: :review}, "Fine.")
      doomed = draft!(session, %{kind: :file, path: "lib.rs"}, "Link the docs.")
      Fake.hold_publish(self())

      publishing = Task.async(fn -> Reviewing.publish(session, :approve, "") end)
      assert_receive {:publishing, holder}
      [comment] = Reviewing.comments(doomed)
      :ok = Reviewing.discard_draft(comment)
      send(holder, :go)

      assert {:ok, published} = Task.await(publishing)
      assert published.ending == :published
      assert length(Fake.published()) == 1
    end

    test "is not for local work" do
      repo = Akshually.TestRepo.init!()
      {:ok, session} = Reviewing.request_review(repo, [])

      assert {:error, message} = Reviewing.publish(session, :approve, "")
      assert message =~ "Pull Request"
    end
  end

  describe "the plan" do
    test "says where the review goes and lists the Drafts sent and the ones left out", %{
      session: session,
      remote: remote
    } do
      draft!(session, lines(2, 2), "Rename.")
      {:ok, _} = Reviewing.reply_in_forge_thread(session, remote, "Agreed.")

      assert {:ok, %Plan{} = plan} = Reviewing.publish_plan(session)

      assert plan.host == "github.com"
      assert plan.reference == "acme/web #482"
      assert plan.verdicts == [:approve, :request_changes, :feedback]
      refute plan.own?
      assert [{first, [%{body: "Rename."}]}, {second, [%{body: "Agreed."}]}] = plan.kept
      assert {first.forge_id, second.forge_id} == {nil, "PRRT_1"}
      assert plan.discarded == []
    end
  end
end
