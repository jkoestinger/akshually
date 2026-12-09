defmodule Akshually.ViewedTest do
  # Ticking a file as viewed: kept across restarts, cleared when that file changes.
  use Akshually.DataCase

  alias Akshually.Reviewing
  alias Akshually.TestRepo

  setup do
    repo = TestRepo.init!()
    TestRepo.write!(repo, "a.txt", "one\n")
    TestRepo.write!(repo, "b.txt", "two\n")
    {:ok, session} = Reviewing.request_review(repo)
    {:ok, repo: repo, session: session}
  end

  defp changeset!(session) do
    {:ok, changeset} = Reviewing.changeset(session)
    changeset
  end

  defp viewed(session), do: session |> Reviewing.viewed_paths(changeset!(session)) |> Enum.sort()

  test "a ticked file is viewed, and unticking it takes it back", %{session: session} do
    assert viewed(session) == []

    :ok = Reviewing.mark_viewed(session, changeset!(session), "a.txt")
    assert viewed(session) == ["a.txt"]

    :ok = Reviewing.unmark_viewed(session, "a.txt")
    assert viewed(session) == []
  end

  test "ticking twice is one tick", %{session: session} do
    :ok = Reviewing.mark_viewed(session, changeset!(session), "a.txt")
    :ok = Reviewing.mark_viewed(session, changeset!(session), "a.txt")

    assert viewed(session) == ["a.txt"]
  end

  test "the tick is cleared when that file changes, and not when another does",
       %{session: session, repo: repo} do
    for path <- ["a.txt", "b.txt"],
        do: :ok = Reviewing.mark_viewed(session, changeset!(session), path)

    TestRepo.write!(repo, "a.txt", "one, edited\n")

    assert viewed(session) == ["b.txt"]
  end

  test "a file that changes and changes back is not viewed again", %{session: session, repo: repo} do
    :ok = Reviewing.mark_viewed(session, changeset!(session), "a.txt")

    TestRepo.write!(repo, "a.txt", "one, edited\n")
    assert viewed(session) == []

    TestRepo.write!(repo, "a.txt", "one\n")
    assert viewed(session) == []
  end

  test "a file that leaves the Changeset loses its tick", %{session: session, repo: repo} do
    :ok = Reviewing.mark_viewed(session, changeset!(session), "a.txt")

    File.rm!(Path.join(repo, "a.txt"))

    assert viewed(session) == []
  end

  test "a deleted file can be ticked", %{repo: repo} do
    TestRepo.commit!(repo, "add files")
    File.rm!(Path.join(repo, "README.md"))
    {:ok, session} = Reviewing.request_review(repo)

    :ok = Reviewing.mark_viewed(session, changeset!(session), "README.md")

    assert viewed(session) == ["README.md"]
  end

  test "a tick is the same in the changes since the last Round", %{session: session, repo: repo} do
    :ok = Reviewing.mark_viewed(session, changeset!(session), "a.txt")
    {:ok, _thread} = Reviewing.start_thread(session, %{kind: :review}, "looks fine")
    {:ok, _round} = Reviewing.hand_over_round(session)
    TestRepo.write!(repo, "b.txt", "two, edited\n")
    {:ok, since} = Reviewing.changeset(session, :since_last_round)

    assert Enum.map(since.files, & &1.path) == ["b.txt"]
    assert Reviewing.viewed_paths(session, since) == MapSet.new(["a.txt"])
  end

  test "a Changeset with no repository fingerprints a file by its lines" do
    line = fn text -> %{kind: :added, text: text, old: nil, new: 1} end

    changeset = fn text ->
      %Akshually.Changeset{
        files: [%Akshually.Changeset.FileDiff{path: "a", lines: [line.(text)]}]
      }
    end

    assert Akshually.Changeset.fingerprint(changeset.("x"), "a") ==
             Akshually.Changeset.fingerprint(changeset.("x"), "a")

    refute Akshually.Changeset.fingerprint(changeset.("x"), "a") ==
             Akshually.Changeset.fingerprint(changeset.("y"), "a")
  end
end
