defmodule Akshually.SinceLastRoundTest do
  # The human can see only what changed since the last Round. The behaviour is the Rust core's
  # (`reload.rs`, `since_last_round`).
  use Akshually.DataCase

  alias Akshually.Reviewing
  alias Akshually.TestRepo

  setup do
    repo = TestRepo.init!()
    TestRepo.write!(repo, "lib.rs", "fn a() {}\nfn b() {}\n")
    TestRepo.write!(repo, "other.rs", "x\n")
    {:ok, session} = Reviewing.request_review(repo)
    {:ok, repo: repo, session: session}
  end

  defp paths({:ok, changeset}), do: Enum.map(changeset.files, & &1.path)

  defp comment_and_hand_over(session) do
    lines = %{kind: :lines, path: "lib.rs", side: :new, start: 1, end: 1}
    {:ok, _thread} = Reviewing.start_thread(session, lines, "Why?")
    {:ok, round} = Reviewing.hand_over_round(session)
    round
  end

  test "shows the files the agent changed after the Round, with the Round's code as the old side",
       %{repo: repo, session: session} do
    comment_and_hand_over(session)
    TestRepo.write!(repo, "other.rs", "y\n")

    {:ok, since} = Reviewing.changeset(session, :since_last_round)

    assert paths({:ok, since}) == ["other.rs"]
    assert Enum.find_value(hd(since.files).lines, &(&1.kind == :removed && &1.text)) == "x"

    assert paths(Reviewing.changeset(session, :full)) ==
             ["lib.rs", "other.rs"]
  end

  test "has no changes when the agent changed nothing", %{session: session} do
    comment_and_hand_over(session)

    assert paths(Reviewing.changeset(session, :since_last_round)) == []
  end

  test "is the Changeset itself before there is a Round", %{session: session} do
    assert Reviewing.last_round_tree(session) == nil

    assert paths(Reviewing.changeset(session, :since_last_round)) ==
             paths(Reviewing.changeset(session))
  end

  test "starts from the Changeset the human was shown, not from what is on disk at hand over",
       %{repo: repo, session: session} do
    {:ok, shown} = Reviewing.changeset(session)
    TestRepo.write!(repo, "other.rs", "changed after the human looked\n")
    lines = %{kind: :lines, path: "lib.rs", side: :new, start: 1, end: 1}
    {:ok, _thread} = Reviewing.start_thread(session, lines, "Why?")

    {:ok, _round} = Reviewing.hand_over_round(session, shown.tree)

    assert paths(Reviewing.changeset(session, :since_last_round)) == ["other.rs"]
  end
end
