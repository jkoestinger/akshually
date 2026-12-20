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

    test "a subsequent reply enforces empty body, suggestion, and open-Session rules", %{
      session: session,
      thread: remote
    } do
      {:ok, thread} = Reviewing.reply_in_forge_thread(session, remote, "Agreed.")

      assert {:error, empty_error} = Reviewing.reply_in_forge_thread(session, remote, "  ")
      assert Exception.message(empty_error) =~ "a Comment can't be empty"

      assert {:error, suggestion_error} =
               Reviewing.reply_in_forge_thread(session, remote, "And again.", "two_fixed\n")

      assert Exception.message(suggestion_error) =~ "only lines of the new side take a suggestion"

      {:ok, _} = Reviewing.abandon(session)

      assert {:error, ended_error} = Reviewing.reply_in_forge_thread(session, remote, "Too late.")
      assert Exception.message(ended_error) =~ "this Session has ended"

      assert Enum.map(Reviewing.comments(thread), & &1.body) == ["Agreed."]
    end

    test "Comment's :reply_in_forge_thread action enforces open-Session and Comment rules directly",
         %{session: session, thread: remote} do
      {:ok, thread} = Reviewing.reply_in_forge_thread(session, remote, "Agreed.")

      assert {:error, empty_error} =
               Comment
               |> Ash.Changeset.for_create(:reply_in_forge_thread, %{
                 thread_id: thread.id,
                 session_id: session.id,
                 body: "   "
               })
               |> Ash.create()

      assert Exception.message(empty_error) =~ "a Comment can't be empty"

      assert {:error, suggestion_error} =
               Comment
               |> Ash.Changeset.for_create(:reply_in_forge_thread, %{
                 thread_id: thread.id,
                 session_id: session.id,
                 body: "More.",
                 suggestion: "two_fixed\n"
               })
               |> Ash.create()

      assert Exception.message(suggestion_error) =~ "only lines of the new side take a suggestion"

      assert {:ok, reply} =
               Comment
               |> Ash.Changeset.for_create(:reply_in_forge_thread, %{
                 thread_id: thread.id,
                 session_id: session.id,
                 body: "Second."
               })
               |> Ash.create()

      assert reply.author == :human
      assert Reviewing.draft?(reply)

      {:ok, _} = Reviewing.abandon(session)

      assert {:error, ended_error} =
               Comment
               |> Ash.Changeset.for_create(:reply_in_forge_thread, %{
                 thread_id: thread.id,
                 session_id: session.id,
                 body: "Too late."
               })
               |> Ash.create()

      assert Exception.message(ended_error) =~ "this Session has ended"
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
