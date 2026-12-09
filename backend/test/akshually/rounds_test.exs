defmodule Akshually.RoundsTest do
  # Threads, Comments and Rounds of local work, through the domain's code interface. The
  # behaviour is the Rust core's (`own_drafts`, `anchors_and_suggestions`, `review_service`).
  use Akshually.DataCase

  alias Akshually.Reviewing
  alias Akshually.TestRepo

  setup do
    repo = TestRepo.init!()
    TestRepo.write!(repo, "lib.rs", "fn a() {}\nfn b() {}\nfn c() {}\n")
    {:ok, session} = Reviewing.request_review(repo)
    {:ok, repo: repo, session: session}
  end

  defp lines(side, path, from, to),
    do: %{kind: :lines, side: side, path: path, start: from, end: to}

  defp carried(round) do
    for {thread, comments} <- Reviewing.round_threads(round),
        do: {Reviewing.thread_id(thread), Enum.map(comments, & &1.body)}
  end

  describe "starting a Thread" do
    test "on lines of the new side keeps the code it was written against", %{session: session} do
      {:ok, thread} = Reviewing.start_thread(session, lines(:new, "lib.rs", 2, 3), "Merge these.")

      assert thread.number == 1
      assert thread.excerpt == "fn b() {}\nfn c() {}\n"
      assert Reviewing.thread_id(thread) == "T1"
    end

    test "on lines of the old side reads the file at the Changeset's base", %{
      repo: repo,
      session: session
    } do
      TestRepo.write!(repo, "README.md", "goodbye\n")

      {:ok, thread} = Reviewing.start_thread(session, lines(:old, "README.md", 1, 1), "Why?")

      assert thread.excerpt == "hello\n"
    end

    test "on a file or on the Review holds no code", %{session: session} do
      {:ok, file} = Reviewing.start_thread(session, %{kind: :file, path: "lib.rs"}, "Split it.")
      {:ok, review} = Reviewing.start_thread(session, %{kind: :review}, "Add a changelog.")

      assert {file.excerpt, review.excerpt} == {"", ""}
      assert {file.number, review.number} == {1, 2}
    end

    test "refuses what the Changeset doesn't have", %{session: session} do
      assert {:error, _} = Reviewing.start_thread(session, lines(:new, "lib.rs", 3, 4), "x")
      assert {:error, _} = Reviewing.start_thread(session, lines(:new, "lib.rs", 0, 1), "x")
      assert {:error, _} = Reviewing.start_thread(session, lines(:new, "lib.rs", 3, 2), "x")
      assert {:error, _} = Reviewing.start_thread(session, lines(:old, "lib.rs", 1, 1), "x")
      assert {:error, _} = Reviewing.start_thread(session, %{kind: :file, path: "nope.rs"}, "x")
    end

    test "refuses an empty Comment", %{session: session} do
      assert {:error, _} = Reviewing.start_thread(session, %{kind: :review}, "  \n")
    end

    test "takes a suggestion only on new-side lines", %{repo: repo, session: session} do
      TestRepo.write!(repo, "README.md", "goodbye\n")

      assert {:ok, _} =
               Reviewing.start_thread(
                 session,
                 lines(:new, "lib.rs", 2, 3),
                 "Merge.",
                 "fn bc() {}\n"
               )

      assert {:error, _} =
               Reviewing.start_thread(session, lines(:old, "README.md", 1, 1), "Merge.", "x\n")

      assert {:error, _} =
               Reviewing.start_thread(session, %{kind: :file, path: "lib.rs"}, "m", "x\n")
    end

    test "is refused once the Session has ended", %{session: session} do
      {:ok, _} = Reviewing.approve(session)

      assert {:error, _} = Reviewing.start_thread(session, %{kind: :review}, "Too late.")
    end

    test "is allowed on the agent's Turn", %{session: session} do
      {:ok, _} = Reviewing.start_thread(session, %{kind: :review}, "One.")
      {:ok, _round} = Reviewing.hand_over_round(session)

      assert {:ok, _} = Reviewing.start_thread(session, %{kind: :review}, "Two.")
    end
  end

  describe "the human's own Drafts" do
    test "can be edited until a Round carries them", %{session: session} do
      {:ok, thread} = Reviewing.start_thread(session, lines(:new, "lib.rs", 1, 1), "Fisrt")
      [comment] = Reviewing.comments(thread)

      {:ok, edited} = Reviewing.edit_draft(comment, "First", nil)

      assert edited.body == "First"
      {:ok, _round} = Reviewing.hand_over_round(session)
      assert {:error, _} = Reviewing.edit_draft(edited, "Again", nil)
    end

    test "that reply in a Thread can't be edited to carry a suggestion", %{session: session} do
      {:ok, thread} = Reviewing.start_thread(session, lines(:new, "lib.rs", 1, 1), "Why?")
      {:ok, _round} = Reviewing.hand_over_round(session)
      {:ok, reply} = Reviewing.reply_in_thread(thread, "Because.")

      assert {:error, error} = Reviewing.edit_draft(reply, "Because.", "fn x() {}\n")

      assert Exception.message(error) =~ "only lines of the new side take a suggestion"
    end

    test "can't be edited into an empty Comment", %{session: session} do
      {:ok, thread} = Reviewing.start_thread(session, %{kind: :review}, "x")

      assert {:error, _} = Reviewing.edit_draft(hd(Reviewing.comments(thread)), " ", nil)
    end

    test "discarding the one that opened a Thread removes the Thread, and its ID is not reused",
         %{session: session} do
      {:ok, first} = Reviewing.start_thread(session, %{kind: :review}, "One")
      :ok = Reviewing.discard_draft(hd(Reviewing.comments(first)))

      {:ok, second} = Reviewing.start_thread(session, %{kind: :review}, "Two")

      assert Enum.map(Reviewing.threads(session), &Reviewing.thread_id/1) == ["T2"]
      assert second.number == 2
    end

    test "can't be discarded once carried", %{session: session} do
      {:ok, thread} = Reviewing.start_thread(session, %{kind: :review}, "One")
      {:ok, _} = Reviewing.hand_over_round(session)

      assert {:error, _} = Reviewing.discard_draft(hd(Reviewing.comments(thread)))
    end
  end

  describe "handing over a Round" do
    test "carries every Draft and passes the Turn to the agent", %{session: session} do
      {:ok, _} = Reviewing.start_thread(session, lines(:new, "lib.rs", 2, 2), "Rename b")
      {:ok, _} = Reviewing.start_thread(session, %{kind: :review}, "Changelog")
      assert Reviewing.turn(session) == :human

      {:ok, round} = Reviewing.hand_over_round(session)

      assert round.number == 1
      assert Reviewing.turn(Reviewing.get_session!(session.id)) == :agent
      assert carried(round) == [{"T1", ["Rename b"]}, {"T2", ["Changelog"]}]
    end

    test "needs a Draft", %{session: session} do
      assert {:error, _} = Reviewing.hand_over_round(session)
    end

    test "needs the human's Turn", %{session: session} do
      {:ok, _} = Reviewing.start_thread(session, %{kind: :review}, "One")
      {:ok, _} = Reviewing.hand_over_round(session)
      {:ok, _} = Reviewing.start_thread(session, %{kind: :review}, "Two")

      assert {:error, _} = Reviewing.hand_over_round(session)
    end

    test "counts Rounds up from 1, and the next one carries only newer Drafts", %{
      session: session
    } do
      {:ok, _} = Reviewing.start_thread(session, %{kind: :review}, "One")
      {:ok, _} = Reviewing.hand_over_round(session)
      {:ok, _} = Reviewing.give_turn_to_human(Reviewing.get_session!(session.id))
      {:ok, _} = Reviewing.start_thread(session, %{kind: :review}, "Two")

      {:ok, second} = Reviewing.hand_over_round(session)

      assert second.number == 2
      assert carried(second) == [{"T2", ["Two"]}]
    end
  end

  describe "the Round the agent gets" do
    test "is the oldest one not acknowledged, until it is", %{session: session} do
      {:ok, _} = Reviewing.start_thread(session, %{kind: :review}, "One")
      {:ok, round} = Reviewing.hand_over_round(session)

      assert Reviewing.pending_round(session).id == round.id
      assert Reviewing.pending_round(session).id == round.id

      {:ok, _} = Reviewing.acknowledge_round(round)
      assert Reviewing.pending_round(session) == nil
    end

    test "the agent's next request gives the Turn back to the human", %{session: session} do
      {:ok, _} = Reviewing.start_thread(session, %{kind: :review}, "One")
      {:ok, _} = Reviewing.hand_over_round(session)

      {:ok, back} = Reviewing.give_turn_to_human(Reviewing.get_session!(session.id))

      assert Reviewing.turn(back) == :human
    end

    test "is told as the wire says: the Round's number and its Threads", %{session: session} do
      {:ok, _} =
        Reviewing.start_thread(session, lines(:new, "lib.rs", 2, 3), "Merge", "fn bc() {}\n")

      {:ok, round} = Reviewing.hand_over_round(session)

      assert Reviewing.wire(round) == %{
               outcome: :round,
               number: 1,
               threads: [
                 %{
                   id: "T1",
                   anchor: %{kind: :lines, path: "lib.rs", side: :new, start: 2, end: 3},
                   excerpt: "fn b() {}\nfn c() {}\n",
                   comments: [
                     %{author: :human, body: "Merge", round: 1, suggestion: "fn bc() {}\n"}
                   ]
                 }
               ]
             }
    end
  end
end
