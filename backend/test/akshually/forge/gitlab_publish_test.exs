defmodule Akshually.Forge.GitLabPublishTest do
  # Publishing to GitLab: its Verdicts and the draft notes, resolved through bulk publish,
  # against a mock server and never a real GitLab.
  use ExUnit.Case, async: false

  import Akshually.Forge.GitLabPublishHelper

  alias Akshually.Forge.GitLab
  alias Akshually.Forge.Review
  alias Akshually.MockForgeServer, as: Mock

  setup do
    setup_mock()
  end

  describe "the Verdicts it takes" do
    test "are what its version and approval rules allow", ctx do
      # {GitLab's version, the human's own, can approve, has approved} and what's offered.
      cases = [
        {"19.2.0-ee", false, true, false, [:approve, :request_changes, :feedback]},
        {"19.10.1", false, true, false, [:approve, :request_changes, :feedback]},
        {"20.0.0", false, true, false, [:approve, :request_changes, :feedback]},
        # Requesting changes through the API came with GitLab 19.2.
        {"19.1.3-ee", false, true, false, [:approve, :feedback]},
        {"18.11.0", false, true, false, [:approve, :feedback]},
        # Approval rules (or the author approving their own) decide approving.
        {"19.2.0", false, false, false, [:request_changes, :feedback]},
        # Approving again keeps the approval.
        {"19.2.0", false, false, true, [:approve, :request_changes, :feedback]},
        # Authors can't request changes on their own merge request.
        {"19.2.0", true, false, false, [:feedback]}
      ]

      for {version, own?, can, has, offered} <- cases do
        gitlab(ctx, version)
        approvals(ctx, can, has)

        assert GitLab.verdicts(ctx.host, ctx.pr, own?) == {:ok, offered},
               "GitLab #{version}, own #{own?}, can approve #{can}, has approved #{has}"
      end
    end

    test "fail with the Forge's error when it can't be asked", ctx do
      assert GitLab.verdicts(ctx.host, ctx.pr, false) ==
               {:error, {:not_found, "gitlab.example.com/platform/infra!97"}}
    end
  end

  describe "publishing" do
    test "sends new Threads, replies and the summary as one review, the summary first", ctx do
      gitlab(ctx, "19.2.0-ee")

      review =
        review(:request_changes, "Needs another pass.",
          comments: [
            comment(lines(:new, "src/a.rs", 1, 1), "Name it rotate().", "fn rotate() {}"),
            comment(lines(:old, "old.txt", 1, 1), "Why remove this?"),
            comment(%{kind: :file, path: "docs/new.md"}, "Link this from the README.")
          ],
          replies: [%Review.Reply{thread: "rename-thread", body: "Still unclear."}]
        )

      assert GitLab.publish(ctx.host, ctx.pr, review) == {:ok, mr_url()}

      assert writes(ctx) == [
               {"POST", "/draft_notes", %{"note" => "Needs another pass."}},
               {"POST", "/draft_notes",
                %{
                  "note" => "Name it rotate().\n\n```suggestion:-0+0\nfn rotate() {}\n```",
                  "position" =>
                    position(%{
                      "position_type" => "text",
                      "old_path" => "src/a.rs",
                      "new_path" => "src/a.rs",
                      "new_line" => 1
                    })
                }},
               {"POST", "/draft_notes",
                %{
                  "note" => "Why remove this?",
                  "position" =>
                    position(%{
                      "position_type" => "text",
                      "old_path" => "old.txt",
                      "new_path" => "old.txt",
                      "old_line" => 1
                    })
                }},
               {"POST", "/draft_notes",
                %{
                  "note" => "Link this from the README.",
                  "position" =>
                    position(%{
                      "position_type" => "file",
                      "old_path" => "docs/new.md",
                      "new_path" => "docs/new.md"
                    })
                }},
               {"POST", "/draft_notes",
                %{"note" => "Still unclear.", "in_reply_to_discussion_id" => "rename-thread"}},
               {"POST", "/draft_notes/bulk_publish", %{"reviewer_state" => "requested_changes"}}
             ]

      assert Enum.all?(
               Mock.requests(ctx.server),
               &(&1.headers["authorization"] == "Bearer pasted")
             )
    end

    test "places a comment on the old side of a renamed file at the old path's line", ctx do
      gitlab(ctx, "18.11.0")

      review =
        review(:feedback, "", comments: [comment(lines(:old, "lib/b.rs", 2, 2), "Why TWO?")])

      assert {:ok, url} = GitLab.publish(ctx.host, ctx.pr, review)
      assert url == mr_url()

      assert [
               {"POST", "/draft_notes",
                %{
                  "position" => %{
                    "old_path" => "src/b.rs",
                    "new_path" => "lib/b.rs",
                    "old_line" => 2
                  }
                }},
               {"POST", "/draft_notes/bulk_publish", %{}}
             ] = writes(ctx)
    end

    test "carries both line numbers on unchanged lines and line codes on ranges", ctx do
      text = "@@ -2,3 +2,3 @@ fn c() {\n a\n-b\n+B\n c\n@@ -10,2 +10,3 @@\n x\n+y\n z\n"
      gitlab(ctx, "18.11.0", diffs: [diff("src/c.rs", "src/c.rs", [], text)])
      code = :crypto.hash(:sha, "src/c.rs") |> Base.encode16(case: :lower)

      review =
        review(:feedback, "",
          comments: [
            comment(lines(:new, "src/c.rs", 2, 3), "Range.", "A\nB2\n"),
            comment(lines(:old, "src/c.rs", 2, 3), "Removed."),
            comment(lines(:new, "src/c.rs", 7, 7), "Between."),
            comment(lines(:new, "src/c.rs", 12, 12), "In."),
            comment(lines(:new, "src/c.rs", 20, 20), "After."),
            comment(lines(:old, "src/c.rs", 19, 19), "Old side.")
          ]
        )

      assert {:ok, url} = GitLab.publish(ctx.host, ctx.pr, review)
      assert url == mr_url()

      text = fn fields ->
        position(
          Map.merge(
            %{"position_type" => "text", "old_path" => "src/c.rs", "new_path" => "src/c.rs"},
            fields
          )
        )
      end

      assert writes(ctx) == [
               # From an unchanged line to an added one: the note sits on the last.
               {"POST", "/draft_notes",
                %{
                  "note" => "Range.\n\n```suggestion:-1+0\nA\nB2\n```",
                  "position" =>
                    text.(%{
                      "new_line" => 3,
                      "line_range" => %{
                        "start" => %{
                          "line_code" => code <> "_2_2",
                          "type" => nil,
                          "old_line" => 2,
                          "new_line" => 2
                        },
                        "end" => %{
                          "line_code" => code <> "_4_3",
                          "type" => "new",
                          "old_line" => nil,
                          "new_line" => 3
                        }
                      }
                    })
                }},
               # A removed line in a range.
               {"POST", "/draft_notes",
                %{
                  "note" => "Removed.",
                  "position" =>
                    text.(%{
                      "old_line" => 3,
                      "line_range" => %{
                        "start" => %{
                          "line_code" => code <> "_2_2",
                          "type" => nil,
                          "old_line" => 2,
                          "new_line" => 2
                        },
                        "end" => %{
                          "line_code" => code <> "_3_3",
                          "type" => "old",
                          "old_line" => 3,
                          "new_line" => nil
                        }
                      }
                    })
                }},
               # Unchanged lines: between hunks, in one, after the last.
               {"POST", "/draft_notes",
                %{"note" => "Between.", "position" => text.(%{"old_line" => 7, "new_line" => 7})}},
               {"POST", "/draft_notes",
                %{"note" => "In.", "position" => text.(%{"old_line" => 11, "new_line" => 12})}},
               {"POST", "/draft_notes",
                %{"note" => "After.", "position" => text.(%{"old_line" => 19, "new_line" => 20})}},
               {"POST", "/draft_notes",
                %{
                  "note" => "Old side.",
                  "position" => text.(%{"old_line" => 19, "new_line" => 20})
                }},
               # Before GitLab 19.2, feedback leaves the reviewer state alone.
               {"POST", "/draft_notes/bulk_publish", %{}}
             ]
    end

    test "maps each Verdict to GitLab's reviewer state and approval", ctx do
      # {verdict, GitLab's version, bulk publish's body, approves}
      cases = [
        {:feedback, "19.2.0", %{"reviewer_state" => "reviewed"}, false},
        {:feedback, "18.11.0", %{}, false},
        {:approve, "19.2.0", %{}, true},
        {:approve, "18.11.0", %{}, true}
      ]

      for {verdict, version, state, approves} <- cases do
        server = Mock.start!()
        ctx = %{ctx | server: server, host: %{ctx.host | api_base: server.url}}
        gitlab(ctx, version)

        assert GitLab.publish(ctx.host, ctx.pr, review(verdict, "Thanks.")) == {:ok, mr_url()}

        approve = if approves, do: [{"POST", "/approve", %{"sha" => "head1"}}], else: []

        assert writes(ctx) ==
                 [{"POST", "/draft_notes", %{"note" => "Thanks."}}] ++
                   approve ++ [{"POST", "/draft_notes/bulk_publish", state}],
               "#{verdict} on GitLab #{version}"
      end
    end

    test "a bare approval only approves", ctx do
      gitlab(ctx, "19.2.0")

      assert GitLab.publish(ctx.host, ctx.pr, review(:approve)) == {:ok, mr_url()}
      assert writes(ctx) == [{"POST", "/approve", %{"sha" => "head1"}}]
    end

    test "approving again keeps the approval without sending it twice", ctx do
      gitlab(ctx, "19.2.0")
      approvals(ctx, false, true)

      assert GitLab.publish(ctx.host, ctx.pr, review(:approve, "Still good.")) == {:ok, mr_url()}

      assert writes(ctx) == [
               {"POST", "/draft_notes", %{"note" => "Still good."}},
               {"POST", "/draft_notes/bulk_publish", %{}}
             ]
    end
  end
end
