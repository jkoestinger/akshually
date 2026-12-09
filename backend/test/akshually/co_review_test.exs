defmodule Akshually.CoReviewTest do
  # An agent as co-Reviewer of a Pull Request, through the domain's code interface and a fake
  # Forge: it adds Drafts, the human keeps, edits, discards or questions them, and only what
  # the human keeps is Published. The behaviour is the Rust core's (`tests/co_review.rs`).
  use Akshually.DataCase

  alias Akshually.Changeset
  alias Akshually.Changeset.FileDiff
  alias Akshually.Forge.Fake
  alias Akshually.Reviewing

  @url "https://github.com/acme/web/pull/7"
  @text "fn login() {\n    sso();\n}\n"

  setup do
    Fake.reset()
    Fake.login_as("lee")

    changeset = %Changeset{
      files: [
        %FileDiff{path: "login.rs", status: :modified},
        %FileDiff{path: "README.md", status: :modified}
      ],
      read: fn _side, _path -> @text end
    }

    pr =
      Fake.put(
        repo: "acme/web",
        number: 7,
        title: "Add SSO login",
        author: "maria",
        head_branch: "sso",
        changeset: changeset
      )

    {:ok, pr: pr}
  end

  defp lines(first, last),
    do: %{kind: :lines, path: "login.rs", side: :new, start: first, end: last}

  defp session!, do: List.first(Reviewing.list_sessions!())

  defp comment_of(thread), do: thread |> Reviewing.comments() |> List.first()

  describe "a Draft by the agent" do
    test "opens the Pull Request's Session with the agent as co-Reviewer, in the agent's Turn" do
      {:ok, thread} = Reviewing.agent_draft(@url, lines(2, 2), "Which provider?")

      session = session!()
      assert session.source == :pull_request
      assert session.agent == :co_reviewer
      assert session.turn == :agent
      assert Reviewing.thread_id(thread) == "T1"

      comment = comment_of(thread)
      assert {comment.author, comment.body} == {:agent, "Which provider?"}
      assert Reviewing.agent_draft?(comment)
      refute Reviewing.draft?(comment)
    end

    test "takes every Anchor kind, and a suggestion, into the one Session" do
      {:ok, t1} = Reviewing.agent_draft(@url, lines(2, 2), "Name it.", "    okta();\n")
      {:ok, t2} = Reviewing.agent_draft(@url, %{kind: :file, path: "README.md"}, "Link the docs.")
      {:ok, t3} = Reviewing.agent_draft(@url, %{kind: :review}, "Small and clear.")

      assert [_one] = Reviewing.list_sessions!()
      assert Enum.map([t1, t2, t3], &Reviewing.thread_id/1) == ["T1", "T2", "T3"]
      assert comment_of(t1).suggestion == "    okta();\n"
    end

    test "is refused when its Anchor isn't in the Changeset or its suggestion can't go there" do
      assert {:error, error} = Reviewing.agent_draft(@url, lines(9, 9), "Hm.")
      assert Exception.message(error) =~ "login.rs has no new lines 9-9"

      assert {:error, error} =
               Reviewing.agent_draft(@url, %{kind: :file, path: "README.md"}, "Hm.", "x")

      assert Exception.message(error) =~ "only lines of the new side take a suggestion"

      assert {:error, error} =
               Reviewing.agent_draft(@url, %{kind: :file, path: "nope.rs"}, "Hm.")

      assert Exception.message(error) =~ "nope.rs isn't changed"
    end

    test "does not take the Turn from a human who has the Pull Request open already" do
      {:ok, mine} = Reviewing.open_pull_request(@url)

      Reviewing.agent_draft(@url, %{kind: :review}, "Small and clear.")

      session = Reviewing.get_session!(mine.id)
      assert session.agent == :co_reviewer
      assert session.turn == :human
    end
  end
end
