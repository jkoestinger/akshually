defmodule Akshually.DraftsOnPullRequestTest do
  # The human's Drafts on a Pull Request, through the domain's code interface and a fake Forge.
  use Akshually.DataCase

  alias Akshually.Changeset
  alias Akshually.Changeset.FileDiff
  alias Akshually.Forge.Fake
  alias Akshually.Forge.RemoteThread
  alias Akshually.Reviewing
  alias Akshually.Reviewing.Comment

  @url "https://github.com/acme/web/pull/482"
  @text "one\ntwo\nthree\n"

  setup do
    Fake.reset()

    changeset = %Changeset{
      files: [%FileDiff{path: "lib.rs", status: :modified}],
      read: fn _side, "lib.rs" -> @text end
    }

    thread = %RemoteThread{
      id: "PRRT_1",
      kind: :lines,
      path: "lib.rs",
      side: :new,
      start_line: 2,
      end_line: 2,
      comments: [%RemoteThread.Comment{author: "lee", body: "Why?"}]
    }

    Fake.put(
      repo: "acme/web",
      number: 482,
      title: "Add retries",
      author: "maria",
      changeset: changeset,
      threads: [thread]
    )

    {:ok, session} = Reviewing.open_pull_request(@url)
    {:ok, session: session, thread: thread}
  end

  describe "replying in a Thread already on the Forge" do
    test "is a Draft in one Thread of the Session for all the replies in it", %{
      session: session,
      thread: remote
    } do
      assert {:ok, thread} = Reviewing.reply_in_forge_thread(session, remote, "Agreed.")
      assert {:ok, again} = Reviewing.reply_in_forge_thread(session, remote, "And again.")

      assert again.id == thread.id
      assert thread.forge_id == "PRRT_1"
      assert Enum.map(Reviewing.comments(thread), & &1.body) == ["Agreed.", "And again."]
      assert [only] = Reviewing.threads(session)
      assert only.id == thread.id
    end

    test "can be edited, and discarded with the Thread it was alone in", %{
      session: session,
      thread: remote
    } do
      {:ok, thread} = Reviewing.reply_in_forge_thread(session, remote, "Agreed.")
      [comment] = Reviewing.comments(thread)

      assert {:ok, edited} = Reviewing.edit_draft(comment, "Agreed, thanks.", nil)
      assert edited.body == "Agreed, thanks."
      assert :ok = Reviewing.discard_draft(edited)

      assert Reviewing.threads(session) == []
    end

    test "can't be edited to carry a suggestion", %{session: session, thread: remote} do
      {:ok, thread} = Reviewing.reply_in_forge_thread(session, remote, "Agreed.")
      [first] = Reviewing.comments(thread)

      result = Reviewing.edit_draft(first, "Agreed.", "two_fixed\n")

      assert {:error, error} = result
      assert Exception.message(error) =~ "only lines of the new side take a suggestion"
    end

    test "can't be edited to carry a suggestion on a later reply either", %{
      session: session,
      thread: remote
    } do
      {:ok, _} = Reviewing.reply_in_forge_thread(session, remote, "Agreed.")
      {:ok, thread} = Reviewing.reply_in_forge_thread(session, remote, "And again.")
      [_first, second] = Reviewing.comments(thread)

      result = Reviewing.edit_draft(second, "And again.", "two_fixed\n")

      assert {:error, error} = result
      assert Exception.message(error) =~ "only lines of the new side take a suggestion"
    end

    test "can't be empty", %{session: session, thread: remote} do
      assert {:error, error} = Reviewing.reply_in_forge_thread(session, remote, "  ")
      assert Exception.message(error) =~ "a Comment can't be empty"
      assert Reviewing.threads(session) == []
    end

    test "a subsequent reply can't be empty", %{session: session, thread: remote} do
      {:ok, thread} = Reviewing.reply_in_forge_thread(session, remote, "Agreed.")

      result = Reviewing.reply_in_forge_thread(session, remote, "  ")

      assert {:error, error} = result
      assert Exception.message(error) =~ "a Comment can't be empty"
      assert Enum.map(Reviewing.comments(thread), & &1.body) == ["Agreed."]
    end

    test "a subsequent reply can't carry a suggestion", %{session: session, thread: remote} do
      {:ok, thread} = Reviewing.reply_in_forge_thread(session, remote, "Agreed.")

      result = Reviewing.reply_in_forge_thread(session, remote, "And again.", "two_fixed\n")

      assert {:error, error} = result
      assert Exception.message(error) =~ "only lines of the new side take a suggestion"
      assert Enum.map(Reviewing.comments(thread), & &1.body) == ["Agreed."]
    end

    test "a subsequent reply is refused once the Session has ended", %{
      session: session,
      thread: remote
    } do
      {:ok, thread} = Reviewing.reply_in_forge_thread(session, remote, "Agreed.")
      {:ok, _} = Reviewing.abandon(session)

      result = Reviewing.reply_in_forge_thread(session, remote, "Too late.")

      assert {:error, error} = result
      assert Exception.message(error) =~ "this Session has ended"
      assert Enum.map(Reviewing.comments(thread), & &1.body) == ["Agreed."]
    end
  end

  # `Reviewing.reply_in_forge_thread/4` always pairs a Forge Thread with its own Session, so
  # these resource-level invariants are pinned directly on `Comment`'s `:reply_in_forge_thread`.
  describe "Comment :reply_in_forge_thread resource guards" do
    test "refuses a Thread that is not on a Forge", %{session: session} do
      {:ok, local_thread} = Reviewing.start_thread(session, %{kind: :review}, "General note.")

      result =
        Comment
        |> Ash.Changeset.for_create(:reply_in_forge_thread, %{
          thread_id: local_thread.id,
          session_id: session.id,
          body: "Reply."
        })
        |> Ash.create()

      assert {:error, error} = result
      assert Exception.message(error) =~ "this Thread isn't on a Forge"
    end

    test "refuses a session_id that does not match the Thread's Session", %{
      session: session,
      thread: remote
    } do
      {:ok, forge_thread} = Reviewing.reply_in_forge_thread(session, remote, "Agreed.")

      Fake.put(repo: "acme/web", number: 483, title: "Other PR", author: "maria")
      {:ok, other_session} = Reviewing.open_pull_request("https://github.com/acme/web/pull/483")

      result =
        Comment
        |> Ash.Changeset.for_create(:reply_in_forge_thread, %{
          thread_id: forge_thread.id,
          session_id: other_session.id,
          body: "Cross-session reply."
        })
        |> Ash.create()

      assert {:error, error} = result
      assert Exception.message(error) =~ "this Thread belongs to another Session"
    end
  end

  describe "writing Drafts" do
    test "on a line range, with the code it was written against", %{session: session} do
      anchor = %{kind: :lines, path: "lib.rs", side: :new, start: 2, end: 3}

      assert {:ok, thread} = Reviewing.start_thread(session, anchor, "Extract this.")

      assert thread.excerpt == "two\nthree\n"
      assert [comment] = Reviewing.comments(thread)
      assert comment.body == "Extract this."
    end

    test "on a file or on the Review as a whole", %{session: session} do
      assert {:ok, _} = Reviewing.start_thread(session, %{kind: :file, path: "lib.rs"}, "Hm.")
      assert {:ok, _} = Reviewing.start_thread(session, %{kind: :review}, "Overall: good.")
    end

    test "on new-side lines can be edited to carry a suggestion", %{session: session} do
      anchor = %{kind: :lines, path: "lib.rs", side: :new, start: 2, end: 2}
      {:ok, thread} = Reviewing.start_thread(session, anchor, "Rename this.")
      [comment] = Reviewing.comments(thread)

      assert {:ok, edited} = Reviewing.edit_draft(comment, "Rename this.", "two_fixed\n")

      assert edited.suggestion == "two_fixed\n"
    end
  end
end
