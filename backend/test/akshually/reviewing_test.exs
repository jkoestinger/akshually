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

    test "calls made at the same time open one Session for the branch", %{repo: repo} do
      session_ids =
        1..8
        |> Task.async_stream(fn _ -> Reviewing.request_review(repo) end)
        |> Enum.map(fn {:ok, {:ok, session}} -> session.id end)

      assert length(Reviewing.list_sessions!()) == 1
      assert length(Enum.uniq(session_ids)) == 1
    end

    test "Drafts by a co-Reviewer made at the same time open one Session", %{repo: repo} do
      session_ids =
        1..8
        |> Task.async_stream(fn _ ->
          {:ok, thread} = Reviewing.agent_draft_local(repo, %{kind: :review}, "Fine.")
          thread.session_id
        end)
        |> Enum.map(fn {:ok, id} -> id end)

      assert length(Reviewing.list_sessions!()) == 1
      assert length(Enum.uniq(session_ids)) == 1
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

  describe "listing Sessions" do
    test "returns newly opened Sessions before older ones" do
      {:ok, first} = Reviewing.request_review(TestRepo.init!())
      {:ok, second} = Reviewing.request_review(TestRepo.init!())
      {:ok, third} = Reviewing.request_review(TestRepo.init!())

      assert Enum.map(Reviewing.list_sessions!(), & &1.id) == [third.id, second.id, first.id]
    end
  end

  describe "approving" do
    test "gives the Review its Verdict and ends the Session as Approved", %{repo: repo} do
      {:ok, session} = Reviewing.request_review(repo)

      {:ok, approved} = Reviewing.approve(session)

      assert Reviewing.outcome(approved) == :approved
      assert [%{verdict: :approve}] = Reviewing.reviews(approved)
    end

    test "is refused during the agent's Turn, until the human takes the Turn back", %{repo: repo} do
      TestRepo.write!(repo, "README.md", "hello\nworld\n")
      {:ok, session} = Reviewing.request_review(repo)
      {:ok, thread} = Reviewing.start_thread(session, %{kind: :review}, "Fine.")
      {:ok, _round} = Reviewing.hand_over_round(session)

      assert {:error, error} = Reviewing.approve(Reviewing.get_session!(session.id))
      assert Exception.message(error) =~ "it's the agent's Turn: take the Turn back first"

      {:ok, back} = Reviewing.take_turn_back(session)
      assert {:ok, approved} = Reviewing.approve(back)
      assert Reviewing.outcome(approved) == :approved
      assert thread.session_id == session.id
    end

    test "a Session that has ended can't be approved again", %{repo: repo} do
      {:ok, session} = Reviewing.request_review(repo)
      {:ok, approved} = Reviewing.approve(session)

      assert {:error, _} = Reviewing.approve(approved)
    end
  end

  describe "abandoning" do
    test "ends the Session as Abandoned, without a Verdict", %{repo: repo} do
      {:ok, session} = Reviewing.request_review(repo)

      {:ok, abandoned} = Reviewing.abandon(session)

      assert Reviewing.outcome(abandoned) == :abandoned
      assert [%{verdict: nil}] = Reviewing.reviews(abandoned)
    end

    test "is given to the agent's next request until it acknowledges it", %{repo: repo} do
      {:ok, session} = Reviewing.request_review(repo)
      {:ok, _} = Reviewing.abandon(session)

      {:ok, again} = Reviewing.request_review(repo)
      assert again.id == session.id
      assert Reviewing.outcome(again) == :abandoned

      {:ok, _} = Reviewing.acknowledge(again)
      {:ok, next} = Reviewing.request_review(repo)
      assert next.id != session.id
    end

    test "a Session that has ended can neither be abandoned nor approved", %{repo: repo} do
      {:ok, session} = Reviewing.request_review(repo)
      {:ok, abandoned} = Reviewing.abandon(session)

      assert {:error, _} = Reviewing.abandon(abandoned)
      assert {:error, _} = Reviewing.approve(abandoned)

      {:ok, other} = Reviewing.request_review(TestRepo.init!())
      {:ok, approved} = Reviewing.approve(other)
      assert {:error, _} = Reviewing.abandon(approved)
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

    test "is still shown when a tag has the name of the default branch", %{repo: repo} do
      TestRepo.git!(repo, ["checkout", "-q", "-b", "feature"])
      TestRepo.git!(repo, ["tag", "main"])
      TestRepo.write!(repo, "README.md", "hello\nworld\n")
      {:ok, session} = Reviewing.request_review(repo)

      assert {:ok, changeset} = Reviewing.changeset(session)

      assert Enum.map(changeset.files, & &1.path) == ["README.md"]
    end

    test "names a file whose name has a quote or a tab as it is on disk", %{repo: repo} do
      TestRepo.write!(repo, ~s(say "hi".txt), "one\n")
      TestRepo.write!(repo, "tab\there.txt", "two\n")
      TestRepo.git!(repo, ["add", "-A"])
      {:ok, session} = Reviewing.request_review(repo)

      assert {:ok, changeset} = Reviewing.changeset(session)

      assert changeset.files |> Enum.map(& &1.path) |> Enum.sort() ==
               [~s(say "hi".txt), "tab\there.txt"]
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

  describe "reviewing against another base" do
    setup %{repo: repo} do
      TestRepo.write!(repo, "a.txt", "a\n")
      TestRepo.commit!(repo, "base")
      TestRepo.git!(repo, ["checkout", "-q", "-b", "topic"])
      TestRepo.write!(repo, "a.txt", "topic\n")
      TestRepo.commit!(repo, "topic work")
      TestRepo.git!(repo, ["checkout", "-q", "-b", "feature"])
      TestRepo.write!(repo, "b.txt", "feature\n")
      TestRepo.commit!(repo, "feature work")
      :ok
    end

    test "shows the changes since HEAD's merge-base with that ref", %{repo: repo} do
      {:ok, session} = Reviewing.request_review(repo, base: "topic")

      assert paths(session) == ["b.txt"]
    end

    test "an unknown ref fails and opens no Session", %{repo: repo} do
      assert {:error, message} = Reviewing.request_review(repo, base: "no-such-ref")

      assert message =~ "no-such-ref"
      assert Reviewing.list_sessions!() == []
    end

    test "a ref that looks like an option is a ref, not an option", %{repo: repo} do
      assert {:error, _} = Reviewing.request_review(repo, base: "--output=pwned.txt")
      refute File.exists?(Path.join(repo, "pwned.txt"))
    end
  end

  describe "reviewing a commit range" do
    setup %{repo: repo} do
      for name <- ~w(one two three) do
        TestRepo.write!(repo, "#{name}.txt", "#{name}\n")
        TestRepo.commit!(repo, name)
      end

      TestRepo.write!(repo, "one.txt", "uncommitted\n")
      :ok
    end

    test "shows exactly those commits, not the uncommitted work", %{repo: repo} do
      {:ok, session} = Reviewing.request_review(repo, range: "HEAD~2..HEAD~1")

      assert paths(session) == ["two.txt"]
    end

    test "with three dots shows the changes since the merge-base", %{repo: repo} do
      TestRepo.git!(repo, ["stash", "-q"])
      TestRepo.git!(repo, ["checkout", "-q", "-b", "feature", "HEAD~1"])
      TestRepo.write!(repo, "feature.txt", "f\n")
      TestRepo.commit!(repo, "feature work")

      {:ok, session} = Reviewing.request_review(repo, range: "main...feature")

      assert paths(session) == ["feature.txt"]
    end

    test "an empty side means HEAD", %{repo: repo} do
      {:ok, session} = Reviewing.request_review(repo, range: "HEAD~1..")

      assert paths(session) == ["three.txt"]
    end

    test "is refused together with a base, or without `..`", %{repo: repo} do
      assert {:error, message} =
               Reviewing.request_review(repo, base: "main", range: "HEAD~1..HEAD")

      assert message =~ "either a base or a commit range"

      assert {:error, message} = Reviewing.request_review(repo, range: "HEAD~1")
      assert message =~ "not a commit range"

      assert Reviewing.list_sessions!() == []
    end
  end

  describe "untracked files" do
    setup %{repo: repo} do
      TestRepo.write!(repo, ".gitignore", "target/\n")
      TestRepo.write!(repo, "tracked.txt", "a\n")
      TestRepo.commit!(repo, "base")
      TestRepo.write!(repo, "tracked.txt", "b\n")
      TestRepo.write!(repo, "forgot.txt", "new\n")
      TestRepo.write!(repo, "target/out.bin", "build\n")
      :ok
    end

    test "are in the Changeset by default, ignored ones aside, and the index is untouched", %{
      repo: repo
    } do
      before = TestRepo.git!(repo, ["status", "--porcelain"])
      {:ok, session} = Reviewing.request_review(repo)

      assert paths(session) == ["forgot.txt", "tracked.txt"]
      assert TestRepo.git!(repo, ["status", "--porcelain"]) == before
    end

    test "are left out when the `untracked` setting says so", %{repo: repo} do
      settings!("untracked = false\n")
      {:ok, session} = Reviewing.request_review(repo)

      assert paths(session) == ["tracked.txt"]
    end

    test "a review call overrides the setting either way", %{repo: repo} do
      {:ok, excluded} = Reviewing.request_review(repo, untracked: false)
      assert paths(excluded) == ["tracked.txt"]
      {:ok, ended} = Reviewing.approve(excluded)
      {:ok, _} = Reviewing.acknowledge(ended)

      settings!("untracked = false\n")
      {:ok, included} = Reviewing.request_review(repo, untracked: true)
      assert paths(included) == ["forgot.txt", "tracked.txt"]
    end

    test "the options of the latest call apply to the Session it attaches to", %{repo: repo} do
      {:ok, session} = Reviewing.request_review(repo, untracked: false)
      {:ok, again} = Reviewing.request_review(repo)

      assert again.id == session.id
      assert paths(again) == ["forgot.txt", "tracked.txt"]
    end
  end

  describe "starting" do
    # The human has work in progress when the agent runs `start`.
    setup %{repo: repo} do
      TestRepo.write!(repo, "shared.txt", "1\n2\n")
      TestRepo.commit!(repo, "base")
      TestRepo.git!(repo, ["checkout", "-q", "-b", "feature"])
      TestRepo.write!(repo, "shared.txt", "1 (human)\n2\n")
      TestRepo.write!(repo, "notes.txt", "human notes\n")
      :ok
    end

    test "makes the next Review show only what changed since", %{repo: repo} do
      :ok = Reviewing.start(repo)
      TestRepo.write!(repo, "shared.txt", "1 (human)\n2 (agent)\n")
      TestRepo.write!(repo, "agent.txt", "agent\n")

      {:ok, session} = Reviewing.request_review(repo)

      assert paths(session) == ["agent.txt", "shared.txt"]
      {:ok, changeset} = Reviewing.changeset(session)
      shared = Enum.find(changeset.files, &(&1.path == "shared.txt"))
      assert {:added, "2 (agent)"} in Enum.map(shared.lines, &{&1.kind, &1.text})
      refute {:added, "1 (human)"} in Enum.map(shared.lines, &{&1.kind, &1.text})
    end

    test "leaves the whole branch to be seen as well, as the Rust app's full view", %{repo: repo} do
      :ok = Reviewing.start(repo)
      TestRepo.write!(repo, "agent.txt", "agent\n")
      {:ok, session} = Reviewing.request_review(repo)

      assert {:ok, whole} = Reviewing.changeset(session, :whole_branch)

      assert whole.files |> Enum.map(& &1.path) |> Enum.sort() ==
               ["agent.txt", "notes.txt", "shared.txt"]

      assert Reviewing.session_base?(session)
    end

    test "is not needed: without it the Changeset is the whole of the work", %{repo: repo} do
      {:ok, session} = Reviewing.request_review(repo)

      assert paths(session) == ["notes.txt", "shared.txt"]
    end

    test "keeps the human's untracked files out when they are excluded", %{repo: repo} do
      :ok = Reviewing.start(repo)
      TestRepo.write!(repo, "agent.txt", "agent\n")
      TestRepo.write!(repo, "notes.txt", "human notes, edited\n")

      {:ok, session} = Reviewing.request_review(repo, untracked: false)

      assert paths(session) == []
    end

    test "a second start replaces the Session base", %{repo: repo} do
      :ok = Reviewing.start(repo)
      TestRepo.write!(repo, "first.txt", "1\n")
      :ok = Reviewing.start(repo)
      TestRepo.write!(repo, "second.txt", "2\n")

      {:ok, session} = Reviewing.request_review(repo)

      assert paths(session) == ["second.txt"]
    end

    test "applies to its branch only", %{repo: repo} do
      :ok = Reviewing.start(repo)
      TestRepo.git!(repo, ["checkout", "-q", "-b", "other"])
      TestRepo.commit!(repo, "human work")

      {:ok, session} = Reviewing.request_review(repo)

      assert paths(session) == ["notes.txt", "shared.txt"]
    end

    test "is forgotten once the Session ends and its outcome is acknowledged", %{repo: repo} do
      :ok = Reviewing.start(repo)
      {:ok, session} = Reviewing.request_review(repo)
      {:ok, ended} = Reviewing.approve(session)
      {:ok, _} = Reviewing.acknowledge(ended)

      {:ok, next} = Reviewing.request_review(repo)

      assert paths(next) == ["notes.txt", "shared.txt"]
    end

    test "outside a repository is an error that says so" do
      assert {:error, message} = Reviewing.start(TestRepo.dir!())
      assert message =~ "not a git repository"
    end

    test "a range is not narrowed by it", %{repo: repo} do
      TestRepo.commit!(repo, "human work")
      :ok = Reviewing.start(repo)

      {:ok, session} = Reviewing.request_review(repo, range: "HEAD~1..HEAD")

      assert paths(session) == ["notes.txt", "shared.txt"]
    end
  end

  defp paths(session) do
    {:ok, changeset} = Reviewing.changeset(session)
    changeset.files |> Enum.map(& &1.path) |> Enum.sort()
  end

  # The config file `Reviewing` reads for the rest of the test.
  defp settings!(toml) do
    file = Path.join(TestRepo.dir!(), "config.toml")
    File.write!(file, toml)
    previous = Application.get_env(:akshually, :config_file)
    Application.put_env(:akshually, :config_file, file)
    on_exit(fn -> Application.put_env(:akshually, :config_file, previous) end)
  end
end
