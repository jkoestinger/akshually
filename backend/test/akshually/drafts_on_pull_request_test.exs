defmodule Akshually.DraftsOnPullRequestTest do
  # The human's Drafts on a Pull Request, through the domain's code interface and a fake Forge.
  use Akshually.DataCase

  alias Akshually.Changeset
  alias Akshually.Changeset.FileDiff
  alias Akshually.Forge.Fake
  alias Akshually.Forge.RemoteThread
  alias Akshually.Reviewing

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
  end
end
