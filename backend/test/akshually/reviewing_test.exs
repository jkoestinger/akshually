defmodule Akshually.ReviewingTest do
  use Akshually.DataCase

  alias Akshually.Changeset
  alias Akshually.Reviewing
  alias Akshually.TestRepo

  setup do
    {:ok, repo: TestRepo.init!()}
  end

  describe "requesting a Review of local work" do
    test "opens a Session for the repository's branch, waiting on the human", %{repo: repo} do
      {:ok, session} = Reviewing.request_review(repo)

      assert session.repo == repo
      assert session.branch == "main"
      assert Reviewing.outcome(session) == nil
    end

    test "from a subdirectory finds the same Session as from the root", %{repo: repo} do
      TestRepo.write!(repo, "lib/a.txt", "a\n")

      {:ok, from_root} = Reviewing.request_review(repo)
      {:ok, from_subdirectory} = Reviewing.request_review(Path.join(repo, "lib"))

      assert from_subdirectory.id == from_root.id
    end

    test "outside a repository is an error that says so" do
      outside = TestRepo.dir!()

      assert {:error, message} = Reviewing.request_review(outside)
      assert message =~ "not a git repository"
    end

    test "on another branch opens another Session", %{repo: repo} do
      {:ok, on_main} = Reviewing.request_review(repo)
      TestRepo.git!(repo, ["checkout", "-q", "-b", "feature"])

      {:ok, on_feature} = Reviewing.request_review(repo)

      assert on_feature.id != on_main.id
      assert on_feature.branch == "feature"
    end
  end

  describe "approving" do
    test "gives the Review its Verdict and ends the Session as Approved", %{repo: repo} do
      {:ok, session} = Reviewing.request_review(repo)

      {:ok, approved} = Reviewing.approve(session)

      assert Reviewing.outcome(approved) == :approved
      assert [%{verdict: :approve}] = Reviewing.reviews(approved)
    end

    test "a Session that has ended can't be approved again", %{repo: repo} do
      {:ok, session} = Reviewing.request_review(repo)
      {:ok, approved} = Reviewing.approve(session)

      assert {:error, _} = Reviewing.approve(approved)
    end
  end

  describe "an outcome the agent didn't acknowledge" do
    test "is given to the next request instead of opening a new Session", %{repo: repo} do
      {:ok, session} = Reviewing.request_review(repo)
      {:ok, _} = Reviewing.approve(session)

      {:ok, again} = Reviewing.request_review(repo)

      assert again.id == session.id
      assert Reviewing.outcome(again) == :approved
    end

    test "is gone once acknowledged, and the next request opens a new Session", %{repo: repo} do
      {:ok, session} = Reviewing.request_review(repo)
      {:ok, approved} = Reviewing.approve(session)
      {:ok, _} = Reviewing.acknowledge(approved)

      {:ok, next} = Reviewing.request_review(repo)

      assert next.id != session.id
      assert Reviewing.outcome(next) == nil
    end

    test "can't be acknowledged before there is one", %{repo: repo} do
      {:ok, session} = Reviewing.request_review(repo)

      assert {:error, _} = Reviewing.acknowledge(session)
    end
  end

  describe "the Changeset" do
    test "is the branch against its merge-base with the default branch, plus uncommitted and untracked work",
         %{repo: repo} do
      TestRepo.git!(repo, ["checkout", "-q", "-b", "feature"])
      TestRepo.write!(repo, "committed.txt", "committed\n")
      TestRepo.commit!(repo, "on the branch")
      TestRepo.write!(repo, "README.md", "hello\nworld\n")
      TestRepo.write!(repo, "untracked.txt", "new\n")
      {:ok, session} = Reviewing.request_review(repo)

      {:ok, changeset} = Reviewing.changeset(session)

      assert changeset.files |> Enum.map(& &1.path) |> Enum.sort() ==
               ["README.md", "committed.txt", "untracked.txt"]
    end

    test "shows each file's added and removed lines", %{repo: repo} do
      TestRepo.write!(repo, "README.md", "goodbye\n")
      {:ok, session} = Reviewing.request_review(repo)

      {:ok, changeset} = Reviewing.changeset(session)

      assert [%{path: "README.md", lines: lines}] = changeset.files

      assert Enum.map(lines, &{&1.kind, &1.text}) == [
               {:hunk, "@@ -1 +1 @@"},
               {:removed, "hello"},
               {:added, "goodbye"}
             ]
    end

    test "is empty when the work changed nothing", %{repo: repo} do
      {:ok, session} = Reviewing.request_review(repo)

      assert {:ok, %{files: []}} = Reviewing.changeset(session)
    end

    test "colours a line by the whole text of its side, even when the diff starts inside a string",
         %{repo: repo} do
      TestRepo.write!(repo, "lib.rs", "let s = \"\n1\n2\n3\n4\n5\n6\n7\n8\n9\n\";\n")
      TestRepo.commit!(repo, "a long string")
      TestRepo.write!(repo, "lib.rs", "let s = \"\n1\n2\n3\n4\n5\n6\n7\n8\nnine\n\";\n")
      {:ok, session} = Reviewing.request_review(repo)
      {:ok, changeset} = Reviewing.changeset(session)

      {:ok, file} = Changeset.colour(changeset, "lib.rs")

      assert Enum.find(file.lines, &(&1.kind == :added)).html ==
               ~s(<span class="l-string">nine</span>)

      assert Enum.find(file.lines, &(&1.kind == :removed)).html ==
               ~s(<span class="l-string">9</span>)
    end

    test "colours the lines of a new file, which has no old side", %{repo: repo} do
      TestRepo.write!(repo, "new.rs", "fn main() {}\n")
      {:ok, session} = Reviewing.request_review(repo)
      {:ok, changeset} = Reviewing.changeset(session)

      {:ok, file} = Changeset.colour(changeset, "new.rs")

      assert Enum.find(file.lines, &(&1.kind == :added)).html =~ "l-keyword-function"
    end

    test "reflects the work as it is now, since it isn't stored", %{repo: repo} do
      {:ok, session} = Reviewing.request_review(repo)
      TestRepo.write!(repo, "later.txt", "x\n")

      {:ok, changeset} = Reviewing.changeset(session)

      assert Enum.map(changeset.files, & &1.path) == ["later.txt"]
    end
  end
end
