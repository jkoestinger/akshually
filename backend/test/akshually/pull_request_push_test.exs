defmodule Akshually.PullRequestPushTest do
  # What a push to a Pull Request does to its Session once the human reloads: the Review is
  # pinned to the new head, and Threads follow their code or become Outdated (as for local
  # work). The Forge is the fake one.
  use Akshually.DataCase

  alias Akshually.Changeset
  alias Akshually.Changeset.FileDiff
  alias Akshually.Forge.Fake
  alias Akshually.Reviewing
  alias Akshually.Reviewing.Thread

  @url "https://github.com/acme/web/pull/482"

  defp changeset(new) do
    patch = "@@ -0,0 +1,#{length(new)} @@\n" <> Enum.map_join(new, &("+" <> &1 <> "\n"))

    %Changeset{
      files: [%FileDiff{path: "lib.rs", lines: Changeset.parse_patch(patch)}],
      read: fn
        :old, "lib.rs" -> ""
        :new, "lib.rs" -> Enum.map_join(new, &(&1 <> "\n"))
      end
    }
  end

  setup do
    Fake.reset()

    place =
      Fake.put(
        repo: "acme/web",
        number: 482,
        head_sha: "head1",
        base_sha: "base1",
        changeset: changeset(["fn a() {}", "fn b() {}"])
      )

    {:ok, session} = Reviewing.open_pull_request(@url)
    {:ok, place: place, session: session}
  end

  # A Thread on the Pull Request: StartThread refuses a Pull Request until Drafts come to it.
  defp thread_on(session, number, line, excerpt) do
    Ash.Seed.seed!(Thread, %{
      session_id: session.id,
      number: number,
      kind: :lines,
      path: "lib.rs",
      side: :new,
      start_line: line,
      end_line: line,
      excerpt: excerpt
    })
  end

  describe "reloading a Pull Request" do
    test "pins the Session to the head the Forge has now, and shows its Changeset",
         %{place: place, session: session} do
      Fake.push(place, head_sha: "head2", base_sha: "base2", changeset: changeset(["fn z() {}"]))

      assert :ok = Reviewing.reload_pull_request(session, :human)

      assert [%{head_sha: "head2", base_sha: "base2"}] = Reviewing.reviews(session)
      assert {:ok, %{files: [%{lines: lines}]}} = Reviewing.changeset(session)
      assert Enum.any?(lines, &(&1.text == "fn z() {}"))
    end

    test "moves a Thread to where its code is now, and Outdates one whose code is gone",
         %{place: place, session: session} do
      kept = thread_on(session, 1, 2, "fn b() {}\n")
      gone = thread_on(session, 2, 1, "fn c() {}\n")

      Fake.push(place,
        head_sha: "head2",
        changeset: changeset(["fn new() {}", "fn a() {}", "fn b() {}"])
      )

      assert :ok = Reviewing.reload_pull_request(session, :human)

      threads = Map.new(Reviewing.threads(session), &{&1.number, &1})
      assert %{start_line: 3, outdated: false} = threads[kept.number]
      assert %{outdated: true} = threads[gone.number]
    end

    test "Outdates a new-side Thread when its file is deleted instead of failing the reload",
         %{place: place, session: session} do
      thread = thread_on(session, 1, 2, "fn b() {}\n")

      Fake.push(place,
        head_sha: "head2",
        changeset: %Changeset{
          files: [%FileDiff{path: "lib.rs", status: :deleted, lines: []}],
          read: fn
            :old, "lib.rs" -> "fn a() {}\nfn b() {}\n"
            :new, "lib.rs" -> {:error, "github.com: lib.rs can't be downloaded"}
          end
        }
      )

      assert :ok = Reviewing.reload_pull_request(session, :human)

      assert [%{head_sha: "head2"}] = Reviewing.reviews(session)
      assert [%{id: id, outdated: true}] = Reviewing.threads(session)
      assert id == thread.id
    end

    test "leaves the Session and its Threads as they were when a file can't be downloaded",
         %{place: place, session: session} do
      thread = thread_on(session, 1, 2, "fn b() {}\n")

      Fake.push(place,
        head_sha: "head2",
        changeset: %Changeset{
          files: [%FileDiff{path: "lib.rs", lines: []}],
          read: fn _side, _path -> {:error, "github.com: lib.rs can't be downloaded"} end
        }
      )

      assert {:error, message} = Reviewing.reload_pull_request(session, :human)

      assert message =~ "can't be downloaded"
      assert [%{head_sha: "head1"}] = Reviewing.reviews(session)
      assert [%{outdated: false}] = Reviewing.threads(session)
      assert [%{id: id}] = Reviewing.threads(session)
      assert id == thread.id
    end

    test "leaves the Session as it was when the Forge can't be reached",
         %{place: place, session: session} do
      Fake.fail(place, {:http, %Akshually.Forge.Host{host: "github.com"}, "closed"})

      assert {:error, message} = Reviewing.reload_pull_request(session, :human)

      assert message =~ "couldn't reach github.com"
      assert [%{head_sha: "head1"}] = Reviewing.reviews(session)
    end
  end
end
