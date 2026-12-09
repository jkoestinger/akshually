defmodule Akshually.ConversationTest do
  # Replies, Resolved and the Turn, through the domain's code interface. The behaviour is the
  # Rust core's (`service/threads.rs`, and `take_turn_back` in `service/drafts.rs`).
  use Akshually.DataCase

  alias Akshually.Reviewing
  alias Akshually.TestRepo

  setup do
    repo = TestRepo.init!()
    TestRepo.write!(repo, "lib.rs", "fn a() {}\nfn b() {}\nfn c() {}\n")
    {:ok, session} = Reviewing.request_review(repo)
    {:ok, repo: repo, session: session}
  end

  # A Thread the human started and a Round carried to the agent, whose call got it.
  defp sent_thread(session, body \\ "Why?") do
    {:ok, thread} = Reviewing.start_thread(session, %{kind: :review}, body)
    {:ok, round} = Reviewing.hand_over_round(session)
    {:ok, round} = Reviewing.acknowledge_round(round)
    {thread, round}
  end

  defp human_turn(session),
    do: {:ok, _} = Reviewing.give_turn_to_human(Reviewing.get_session!(session.id))

  defp reload(thread) do
    thread.session_id
    |> Reviewing.get_session!()
    |> Reviewing.threads()
    |> Enum.find(&(&1.id == thread.id))
  end

  defp bodies(thread), do: thread |> reload() |> Map.fetch!(:comments) |> Enum.map(& &1.body)

  describe "the agent's reply" do
    test "adds the agent's Comment to a Thread a Round carried", %{repo: repo, session: session} do
      {thread, _round} = sent_thread(session)

      assert {:ok, comment} = Reviewing.agent_reply(repo, "T1", "Fixed.")

      assert comment.author == :agent
      assert bodies(thread) == ["Why?", "Fixed."]
    end

    test "is no Draft, and the human has nothing to hand over for it", %{
      repo: repo,
      session: session
    } do
      sent_thread(session)
      {:ok, _} = Reviewing.agent_reply(repo, "T1", "Fixed.")
      human_turn(session)

      assert {:error, _} = Reviewing.hand_over_round(session)
      assert Reviewing.to_hand_over(Reviewing.threads(session)) == 0
    end

    test "keeps its text as written", %{repo: repo, session: session} do
      sent_thread(session)

      {:ok, comment} = Reviewing.agent_reply(repo, "T1", "Done.\n")

      assert comment.body == "Done.\n"
    end

    test "refuses an empty Comment", %{repo: repo, session: session} do
      sent_thread(session)

      assert {:error, _} = Reviewing.agent_reply(repo, "T1", " \n")
    end

    test "refuses a Thread no Round carried: it is still the human's Draft", %{
      repo: repo,
      session: session
    } do
      {:ok, _} = Reviewing.start_thread(session, %{kind: :review}, "Not yet")

      assert {:error, {:unknown_thread, "T1"}} = Reviewing.agent_reply(repo, "T1", "Hi")
    end

    test "refuses a Thread that doesn't exist, and a name that isn't one", %{
      repo: repo,
      session: session
    } do
      sent_thread(session)

      assert {:error, {:unknown_thread, "T9"}} = Reviewing.agent_reply(repo, "T9", "Hi")
      assert {:error, {:unknown_thread, "nope"}} = Reviewing.agent_reply(repo, "nope", "Hi")
      assert {:error, {:unknown_thread, "T1x"}} = Reviewing.agent_resolve(repo, "T1x")
    end

    test "has no Session to go to when none was opened" do
      other = TestRepo.init!()

      assert {:error, {:no_session, ^other, _branch}} = Reviewing.agent_reply(other, "T1", "Hi")
      assert {:error, {:no_session, ^other, _branch}} = Reviewing.agent_resolve(other, "T1")
    end

    test "is refused once the Session ended", %{repo: repo, session: session} do
      sent_thread(session)
      {:ok, _} = Reviewing.take_turn_back(session)
      {:ok, _} = Reviewing.approve(Reviewing.get_session!(session.id))

      assert {:error, :ended} = Reviewing.agent_reply(repo, "T1", "Late")
      assert {:error, :ended} = Reviewing.agent_resolve(repo, "T1")
    end

    test "is no use outside a repository" do
      assert {:error, _} = Reviewing.agent_reply(System.tmp_dir!(), "T1", "Hi")
    end

    test "is allowed on the human's Turn too", %{repo: repo, session: session} do
      sent_thread(session)
      human_turn(session)

      assert {:ok, _} = Reviewing.agent_reply(repo, "T1", "Hi")
    end
  end

  describe "the agent's resolve" do
    test "marks the Thread Resolved by the agent", %{repo: repo, session: session} do
      {thread, _round} = sent_thread(session)

      assert {:ok, resolved} = Reviewing.agent_resolve(repo, "T1")

      assert resolved.resolved_by == :agent
      assert reload(thread).resolved_by == :agent
    end

    test "refuses a Thread no Round carried", %{repo: repo, session: session} do
      {:ok, _} = Reviewing.start_thread(session, %{kind: :review}, "Not yet")

      assert {:error, {:unknown_thread, "T1"}} = Reviewing.agent_resolve(repo, "T1")
    end
  end

  describe "the human in a Thread" do
    test "replies with a Draft the next Round carries under that Thread", %{session: session} do
      {thread, _round} = sent_thread(session)
      human_turn(session)

      assert {:ok, comment} = Reviewing.reply_in_thread(thread, "But why?")
      assert comment.author == :human
      assert comment.round_id == nil

      {:ok, round} = Reviewing.hand_over_round(session)

      assert [{"T1", ["But why?"]}] =
               for(
                 {t, cs} <- Reviewing.round_threads(round),
                 do: {Reviewing.thread_id(t), Enum.map(cs, & &1.body)}
               )
    end

    test "can't reply while the Thread is still all Drafts", %{session: session} do
      {:ok, thread} = Reviewing.start_thread(session, %{kind: :review}, "One")

      assert {:error, _} = Reviewing.reply_in_thread(thread, "Two")
    end

    test "can't reply with nothing to say", %{session: session} do
      {thread, _round} = sent_thread(session)

      assert {:error, _} = Reviewing.reply_in_thread(thread, "  ")
    end

    test "resolves a Thread and reopens it", %{session: session} do
      {thread, _round} = sent_thread(session)

      assert {:ok, resolved} = Reviewing.resolve_thread(thread)
      assert resolved.resolved_by == :human
      assert {:error, _} = Reviewing.resolve_thread(thread)

      assert {:ok, reopened} = Reviewing.reopen_thread(thread)
      assert reopened.resolved_by == nil
      assert reopened.reopened
    end

    test "can reopen a Thread the agent resolved", %{repo: repo, session: session} do
      {thread, _round} = sent_thread(session)
      {:ok, _} = Reviewing.agent_resolve(repo, "T1")

      assert {:ok, %{resolved_by: nil}} = Reviewing.reopen_thread(thread)
    end

    test "can't reopen a Thread that isn't Resolved", %{session: session} do
      {thread, _round} = sent_thread(session)

      assert {:error, _} = Reviewing.reopen_thread(thread)
    end

    test "can't resolve a Thread still all Drafts", %{session: session} do
      {:ok, thread} = Reviewing.start_thread(session, %{kind: :review}, "One")

      assert {:error, _} = Reviewing.resolve_thread(thread)
    end

    test "can do none of it once the Session ended", %{session: session} do
      {thread, _round} = sent_thread(session)
      {:ok, _} = Reviewing.resolve_thread(thread)
      {:ok, _} = Reviewing.take_turn_back(session)
      {:ok, _} = Reviewing.approve(Reviewing.get_session!(session.id))

      assert {:error, _} = Reviewing.reply_in_thread(thread, "x")
      assert {:error, _} = Reviewing.reopen_thread(thread)
    end

    test "resolving again drops a reopening the agent was not told of", %{session: session} do
      {thread, _round} = sent_thread(session)
      human_turn(session)
      {:ok, _} = Reviewing.resolve_thread(thread)
      {:ok, _} = Reviewing.reopen_thread(thread)

      {:ok, resolved} = Reviewing.resolve_thread(thread)

      refute resolved.reopened
      assert Reviewing.to_hand_over(Reviewing.threads(session)) == 0
    end
  end

  describe "a reopened Thread" do
    setup %{session: session} do
      {thread, _round} = sent_thread(session)
      human_turn(session)
      {:ok, _} = Reviewing.resolve_thread(thread)
      {:ok, _} = Reviewing.reopen_thread(thread)
      {:ok, thread: thread}
    end

    test "counts as something to hand over", %{session: session} do
      assert Reviewing.to_hand_over(Reviewing.threads(session)) == 1
    end

    test "goes with the next Round even without a new Comment", %{session: session} do
      {:ok, round} = Reviewing.hand_over_round(session)

      assert %{threads: [%{id: "T1", reopened: true, comments: []}]} = Reviewing.wire(round)
      assert Reviewing.to_hand_over(Reviewing.threads(session)) == 0
    end
  end

  describe "the Round that carries a Thread" do
    test "says who resolved it", %{repo: repo, session: session} do
      {thread, _round} = sent_thread(session)
      human_turn(session)
      {:ok, _} = Reviewing.agent_resolve(repo, "T1")
      {:ok, _} = Reviewing.reply_in_thread(thread, "Still wrong")

      {:ok, round} = Reviewing.hand_over_round(session)

      assert %{threads: [%{id: "T1", resolved: :agent}]} = Reviewing.wire(round)
    end
  end

  describe "taking the Turn back" do
    test "gives the Turn to the human while the agent works", %{session: session} do
      sent_thread(session)

      assert {:ok, back} = Reviewing.take_turn_back(session)

      assert Reviewing.turn(back) == :human
    end

    test "is only for the agent's Turn", %{session: session} do
      assert {:error, _} = Reviewing.take_turn_back(session)
    end

    test "is refused once the Session ended", %{session: session} do
      sent_thread(session)
      {:ok, _} = Reviewing.take_turn_back(session)
      {:ok, _} = Reviewing.approve(Reviewing.get_session!(session.id))

      assert {:error, _} = Reviewing.take_turn_back(session)
    end

    test "withdraws a Round the agent never got: its Comments are Drafts again", %{
      session: session
    } do
      {:ok, thread} = Reviewing.start_thread(session, %{kind: :review}, "Why?")
      {:ok, _round} = Reviewing.hand_over_round(session)

      {:ok, _} = Reviewing.take_turn_back(session)

      assert Reviewing.pending_round(session) == nil
      assert Enum.all?(reload(thread).comments, &(&1.round_id == nil))
      assert Reviewing.to_hand_over(Reviewing.threads(session)) == 1
    end

    test "lets the Drafts be edited and handed over again as the same Round number", %{
      session: session
    } do
      {:ok, thread} = Reviewing.start_thread(session, %{kind: :review}, "Why?")
      {:ok, _round} = Reviewing.hand_over_round(session)
      {:ok, _} = Reviewing.take_turn_back(session)

      {:ok, _} = Reviewing.edit_draft(hd(reload(thread).comments), "Why, though?", nil)
      {:ok, again} = Reviewing.hand_over_round(session)

      assert again.number == 1

      assert [%{comments: [%{body: "Why, though?"}]}] = Reviewing.wire(again).threads
    end

    test "keeps a Round the agent got", %{session: session} do
      {thread, round} = sent_thread(session)

      {:ok, _} = Reviewing.take_turn_back(session)

      assert Enum.all?(reload(thread).comments, &(&1.round_id == round.id))
    end

    test "keeps the Drafts written during the agent's Turn", %{session: session} do
      sent_thread(session)
      {:ok, _} = Reviewing.start_thread(session, %{kind: :review}, "Meanwhile")

      {:ok, _} = Reviewing.take_turn_back(session)

      assert Reviewing.to_hand_over(Reviewing.threads(session)) == 1
    end

    test "a withdrawn Round's reopening still needs telling", %{session: session} do
      {thread, _round} = sent_thread(session)
      human_turn(session)
      {:ok, _} = Reviewing.resolve_thread(thread)
      {:ok, _} = Reviewing.reopen_thread(thread)
      {:ok, _} = Reviewing.hand_over_round(session)

      {:ok, _} = Reviewing.take_turn_back(session)

      assert Reviewing.to_hand_over(Reviewing.threads(session)) == 1
      assert [%{reopened: true}] = Reviewing.threads(session)
    end

    test "a withdrawn Round's reopening is dropped if the human resolved it again", %{
      session: session
    } do
      {thread, _round} = sent_thread(session)
      human_turn(session)
      {:ok, _} = Reviewing.resolve_thread(thread)
      {:ok, _} = Reviewing.reopen_thread(thread)
      {:ok, _} = Reviewing.hand_over_round(session)
      {:ok, _} = Reviewing.take_turn_back(session)
      {:ok, _} = Reviewing.resolve_thread(thread)

      assert Reviewing.to_hand_over(Reviewing.threads(session)) == 0
    end
  end
end
