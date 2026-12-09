defmodule Akshually.LocalCoReviewRoundsTest do
  # What a Round carries on local work the agent co-reviews: only the human's questions on
  # the agent's Drafts, as on a Pull Request. The human's own Drafts and the Threads they
  # reopened wait; the behaviour is the Rust core's (`carried_in_next_round`).
  use Akshually.DataCase

  alias Akshually.Reviewing
  alias Akshually.TestRepo

  setup do
    repo = TestRepo.init!()
    TestRepo.write!(repo, "lib.rs", "fn a() {}\nfn b() {}\n")
    {:ok, questioned} = Reviewing.agent_draft_local(repo, %{kind: :review}, "Small and clear.")
    {:ok, session} = Reviewing.request_review(repo)
    :ok = Reviewing.agent_asks_for_review(session)
    {:ok, repo: repo, session: Reviewing.get_session!(questioned.session_id), thread: questioned}
  end

  test "carries only the question on the agent's Draft, not the human's own", %{
    session: session,
    thread: thread
  } do
    {:ok, mine} = Reviewing.start_thread(session, %{kind: :file, path: "lib.rs"}, "Docs?")
    {:ok, _question} = Reviewing.reply_in_thread(thread, "Why small?")
    assert Reviewing.to_hand_over(Reviewing.threads(session)) == 1

    assert {:ok, round} = Reviewing.hand_over_round(session)

    assert %{threads: [%{id: "T1", comments: [%{body: "Why small?"}]}]} = Reviewing.wire(round)
    assert [%{id: id}] = for(t <- Reviewing.threads(session), t.id == mine.id, do: t)
    assert id == mine.id
    assert Reviewing.draft?(hd(Reviewing.comments(mine)))
  end

  test "doesn't carry a Thread the human reopened", %{
    repo: repo,
    session: session,
    thread: thread
  } do
    {:ok, _question} = Reviewing.reply_in_thread(thread, "Why small?")
    {:ok, round} = Reviewing.hand_over_round(session)
    {:ok, _acknowledged} = Reviewing.acknowledge_round(round)
    {:ok, _resolved} = Reviewing.agent_resolve(repo, "T1")
    :ok = Reviewing.agent_asks_for_review(session)
    {:ok, _reopened} = Reviewing.reopen_thread(thread)

    assert Reviewing.to_hand_over(Reviewing.threads(session)) == 0
    assert {:error, error} = Reviewing.hand_over_round(session)
    assert Exception.message(error) =~ "there are no Drafts to hand over"
  end
end
