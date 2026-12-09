defmodule Akshually.ReanchoringTest do
  # A Changeset that changes: Threads follow their code by content, or become Outdated. The
  # cases are the Rust core's (`review_service.rs`, `threads_are_re_anchored_by_content...`).
  use Akshually.DataCase

  alias Akshually.Reviewing
  alias Akshually.TestRepo

  defp lines(side, from, to),
    do: %{kind: :lines, side: side, path: "lib.rs", start: from, end: to}

  # Comments on `anchor` in `before`, hands the Round over, lets the agent rewrite `lib.rs`
  # to `later`, and returns the Thread as the agent's next `review` call leaves it.
  defp reanchored(before, anchor, later) do
    repo = TestRepo.init!()
    TestRepo.write!(repo, "lib.rs", "fn base() {}\n")
    TestRepo.commit!(repo, "base")
    TestRepo.write!(repo, "lib.rs", before)
    {:ok, session} = Reviewing.request_review(repo)
    {:ok, _thread} = Reviewing.start_thread(session, anchor, "Look here")
    {:ok, _round} = Reviewing.hand_over_round(session)

    TestRepo.write!(repo, "lib.rs", later)
    {:ok, session} = Reviewing.request_review(repo)
    :ok = Reviewing.agent_asks_for_review(session)

    [thread] = Reviewing.threads(session)
    thread
  end

  test "the agent is told in a Round that a Thread is Outdated" do
    repo = TestRepo.init!()
    TestRepo.write!(repo, "lib.rs", "fn f() {\n    one();\n}\n")
    {:ok, session} = Reviewing.request_review(repo)
    {:ok, _thread} = Reviewing.start_thread(session, lines(:new, 2, 2), "Why one?")
    TestRepo.write!(repo, "lib.rs", "fn g() {}\n")
    :ok = Reviewing.reanchor(session, :human)

    {:ok, round} = Reviewing.hand_over_round(session)

    assert [%{id: "T1", outdated: true, excerpt: "    one();\n"}] = Reviewing.wire(round).threads
  end

  # A Thread on lines 2-3 of `lib.rs`, handed over; then the agent rewrites the file so that
  # its code is gone. Returns the repository and the Session.
  defp outdated_thread do
    repo = TestRepo.init!()
    TestRepo.write!(repo, "lib.rs", "fn base() {}\n")
    TestRepo.commit!(repo, "base")
    TestRepo.write!(repo, "lib.rs", "fn a() {}\nfn b2() {}\nfn c2() {}\n")
    {:ok, session} = Reviewing.request_review(repo)
    {:ok, _thread} = Reviewing.start_thread(session, lines(:new, 2, 3), "Why rename?")
    {:ok, _round} = Reviewing.hand_over_round(session)
    TestRepo.write!(repo, "lib.rs", "fn a() {}\nfn everything_else() {}\n")
    :ok = Reviewing.reanchor(session, :agent)
    {repo, session}
  end

  test "an Outdated Thread stays in the Session with its code and Comments" do
    {_repo, session} = outdated_thread()

    assert [thread] = Reviewing.threads(session)

    assert thread.outdated
    assert thread.excerpt == "fn b2() {}\nfn c2() {}\n"
    assert Reviewing.anchor(thread) == lines(:new, 2, 3)
    assert Enum.map(thread.comments, & &1.body) == ["Why rename?"]
  end

  test "an Outdated Thread is placed again when its code comes back" do
    {repo, session} = outdated_thread()

    TestRepo.write!(repo, "lib.rs", "// back\nfn a() {}\nfn b2() {}\nfn c2() {}\n")
    :ok = Reviewing.reanchor(session, :human)

    assert [thread] = Reviewing.threads(session)
    refute thread.outdated
    assert Reviewing.anchor(thread) == lines(:new, 3, 4)
  end

  @cases [
    {"lines moved down", "fn a() {}\nfn b() {}\nfn c() {}\n", {:new, 2, 3},
     "use x;\n\nfn a() {}\nfn b() {}\nfn c() {}\n", {:new, 4, 5}},
    {"lines moved up", "use x;\n\nfn a() {}\nfn b() {}\n", {:new, 4, 4}, "fn a() {}\nfn b() {}\n",
     {:new, 2, 2}},
    {"lines untouched while others changed", "fn a() {}\nfn b() {}\n", {:new, 1, 1},
     "fn a() {}\nfn b2() {}\n", {:new, 1, 1}},
    {"moved, re-indented and lightly edited",
     "fn f() {\n    let a = 1;\n    let b = 2;\n    a + b\n}\n", {:new, 2, 4},
     "mod m {\n    fn f() {\n        let a = 1;\n        let b = 3;\n        a + b\n    }\n}\n",
     {:new, 3, 5}},
    {"repeated code: the copy nearest the old place", "x();\nfn a() {}\ny();\nfn a() {}\n",
     {:new, 4, 4}, "x();\nfn a() {}\ny();\nz();\nfn a() {}\n", {:new, 5, 5}},
    {"old side, unchanged base", "fn a() {}\n", {:old, 1, 1}, "fn a() {}\nfn b() {}\n",
     {:old, 1, 1}},
    {"rewritten beyond recognition", "fn f() {\n    let a = 1;\n    let b = 2;\n    a + b\n}\n",
     {:new, 2, 4}, "fn f() {\n    3\n}\n", nil},
    {"only brackets and blank lines left alike", "fn f() {\n    one();\n}\n\nfn g() {}\n",
     {:new, 2, 4}, "fn f() {\n    two();\n}\n\nfn h() {}\n", nil},
    {"the file no longer changed", "fn a() {}\n", {:new, 1, 1}, "fn base() {}\n", nil}
  ]

  for {name, before, {side, from, to}, later, expected} <- @cases do
    test "a Thread is re-anchored by content: #{name}" do
      anchor = lines(unquote(side), unquote(from), unquote(to))
      thread = reanchored(unquote(before), anchor, unquote(later))

      case unquote(Macro.escape(expected)) do
        {side, from, to} ->
          assert Reviewing.anchor(thread) == lines(side, from, to)
          refute thread.outdated

        nil ->
          assert thread.outdated
          # Outdated: it keeps its last Anchor and the code it was written against.
          assert Reviewing.anchor(thread) == anchor
          assert thread.excerpt != ""
      end
    end
  end
end
