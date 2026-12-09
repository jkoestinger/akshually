defmodule Akshually.Forge.GitLabPublishTest do
  # Publishing to GitLab: its Verdicts and the draft notes, resolved through bulk publish,
  # against a mock server and never a real GitLab; the Rust adapter's tests
  # (`crates/akshually-core/tests/gitlab_forge.rs`) are the reference.
  use ExUnit.Case, async: false

  alias Akshually.Forge.GitLab
  alias Akshually.Forge.Host
  alias Akshually.Forge.PullRequest
  alias Akshually.Forge.Review
  alias Akshually.MockForgeServer, as: Mock

  @mr "/projects/platform%2Finfra/merge_requests/97"
  @url "https://gitlab.example.com/platform/infra/-/merge_requests/97"

  @merge_request %{
    "iid" => 97,
    "title" => "Rotate database credentials",
    "state" => "opened",
    "target_branch" => "main",
    "source_branch" => "rotate-creds",
    "author" => %{"username" => "tom"},
    "web_url" => @url,
    "diff_refs" => %{"base_sha" => "mb1", "head_sha" => "head1", "start_sha" => "target1"}
  }

  defp diff(old, new, flags, text) do
    Map.merge(
      %{
        "old_path" => old,
        "new_path" => new,
        "new_file" => false,
        "renamed_file" => false,
        "deleted_file" => false,
        "diff" => text
      },
      Map.new(flags, &{&1, true})
    )
  end

  @diffs [
    %{
      "old_path" => "src/a.rs",
      "new_path" => "src/a.rs",
      "new_file" => false,
      "renamed_file" => false,
      "deleted_file" => false,
      "diff" => "@@ -1 +1 @@\n-fn a() {}\n+fn a2() {}\n"
    },
    %{
      "old_path" => "docs/new.md",
      "new_path" => "docs/new.md",
      "new_file" => true,
      "renamed_file" => false,
      "deleted_file" => false,
      "diff" => "@@ -0,0 +1 @@\n+# New\n"
    },
    %{
      "old_path" => "old.txt",
      "new_path" => "old.txt",
      "new_file" => false,
      "renamed_file" => false,
      "deleted_file" => true,
      "diff" => "@@ -1 +0,0 @@\n-bye\n"
    },
    %{
      "old_path" => "src/b.rs",
      "new_path" => "lib/b.rs",
      "new_file" => false,
      "renamed_file" => true,
      "deleted_file" => false,
      "diff" => "@@ -1,2 +1,2 @@\n one\n-two\n+TWO\n"
    }
  ]

  setup do
    server = Mock.start!()

    host = %Host{
      kind: :gitlab,
      host: "gitlab.example.com",
      api_base: server.url,
      token: "pasted"
    }

    pr = %PullRequest{
      host: "gitlab.example.com",
      repo: "platform/infra",
      number: 97,
      head_sha: "head1",
      base_sha: "mb1"
    }

    {:ok, server: server, host: host, pr: pr}
  end

  # What every Publish reads first: the merge request at `head1`, GitLab's `version`, and no
  # draft notes left in the browser; the draft notes it creates get the ids 501, 502, ...
  defp gitlab(ctx, version, options \\ []) do
    counter = :counters.new(1, [])
    left = Keyword.get(options, :left, [])

    Mock.route(ctx.server, "GET", @mr, {200, [], @merge_request})
    Mock.route(ctx.server, "GET", "/version", {200, [], %{"version" => version}})
    Mock.route(ctx.server, "GET", @mr <> "/draft_notes", {200, [], left})

    Mock.route(
      ctx.server,
      "GET",
      @mr <> "/diffs",
      {200, [], Keyword.get(options, :diffs, @diffs)}
    )

    Mock.route(ctx.server, "GET", @mr <> "/approvals", {
      200,
      [],
      %{"approved" => false, "user_can_approve" => true, "user_has_approved" => false}
    })

    Mock.route(ctx.server, "POST", @mr <> "/draft_notes", fn _request ->
      :counters.add(counter, 1, 1)
      {201, [], %{"id" => 500 + :counters.get(counter, 1)}}
    end)

    Mock.route(ctx.server, "POST", @mr <> "/draft_notes/bulk_publish", {204, [], ""})
    Mock.route(ctx.server, "POST", @mr <> "/approve", {201, [], %{}})
    Mock.route(ctx.server, "POST", @mr <> "/unapprove", {201, [], %{}})

    for id <- 501..509,
        do: Mock.route(ctx.server, "DELETE", @mr <> "/draft_notes/#{id}", {204, [], ""})
  end

  defp approvals(ctx, can, has) do
    Mock.route(ctx.server, "GET", @mr <> "/approvals", {
      200,
      [],
      %{"approved" => false, "user_can_approve" => can, "user_has_approved" => has}
    })
  end

  # What was sent to GitLab, in order: `{method, path after the merge request, JSON body}`.
  defp writes(ctx) do
    for %{method: method} = request <- Mock.requests(ctx.server), method != "GET" do
      body = if request.body == "", do: nil, else: Jason.decode!(request.body)
      {method, String.replace_prefix(request.path, @mr, ""), body}
    end
  end

  defp review(verdict, body \\ "", fields \\ []),
    do: struct!(%Review{verdict: verdict, body: body}, fields)

  defp comment(anchor, body, suggestion \\ nil),
    do: %Review.Comment{anchor: anchor, body: body, suggestion: suggestion}

  defp lines(side, path, first, last),
    do: %{kind: :lines, path: path, side: side, start: first, end: last}

  defp position(fields),
    do: Map.merge(%{"base_sha" => "mb1", "start_sha" => "target1", "head_sha" => "head1"}, fields)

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

      assert GitLab.publish(ctx.host, ctx.pr, review) == {:ok, @url}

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

      assert {:ok, @url} = GitLab.publish(ctx.host, ctx.pr, review)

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

      assert {:ok, @url} = GitLab.publish(ctx.host, ctx.pr, review)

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

        assert GitLab.publish(ctx.host, ctx.pr, review(verdict, "Thanks.")) == {:ok, @url}

        approve = if approves, do: [{"POST", "/approve", %{"sha" => "head1"}}], else: []

        assert writes(ctx) ==
                 [{"POST", "/draft_notes", %{"note" => "Thanks."}}] ++
                   approve ++ [{"POST", "/draft_notes/bulk_publish", state}],
               "#{verdict} on GitLab #{version}"
      end
    end

    test "a bare approval only approves", ctx do
      gitlab(ctx, "19.2.0")

      assert GitLab.publish(ctx.host, ctx.pr, review(:approve)) == {:ok, @url}
      assert writes(ctx) == [{"POST", "/approve", %{"sha" => "head1"}}]
    end

    test "approving again keeps the approval without sending it twice", ctx do
      gitlab(ctx, "19.2.0")
      approvals(ctx, false, true)

      assert GitLab.publish(ctx.host, ctx.pr, review(:approve, "Still good.")) == {:ok, @url}

      assert writes(ctx) == [
               {"POST", "/draft_notes", %{"note" => "Still good."}},
               {"POST", "/draft_notes/bulk_publish", %{}}
             ]
    end
  end

  describe "refusing before anything is sent" do
    test "draft notes left in the browser would be published with the review", ctx do
      gitlab(ctx, "19.2.0", left: [%{"id" => 9, "note" => "half a thought"}, %{"id" => 10}])

      assert GitLab.publish(ctx.host, ctx.pr, review(:feedback, "Looks good.")) ==
               {:error, {:drafts_in_browser, "gitlab.example.com/platform/infra!97", 2}}

      assert writes(ctx) == []

      message =
        Akshually.Forge.error_message(
          {:drafts_in_browser, "gitlab.example.com/platform/infra!97", 2}
        )

      assert message =~ "browser"
      assert message =~ "2 unpublished comment"
      refute message =~ "merge request"
    end

    test "a push since the Session pinned the Pull Request", ctx do
      gitlab(ctx, "19.2.0")
      stale = %{ctx.pr | head_sha: "head0"}

      assert GitLab.publish(ctx.host, stale, review(:feedback, "Looks good.")) ==
               {:error, {:moved, "gitlab.example.com/platform/infra!97"}}

      assert writes(ctx) == []
    end

    test "what an old GitLab can't take: file comments before 17.0, changes before 19.2", ctx do
      file_comment =
        review(:feedback, "",
          comments: [comment(%{kind: :file, path: "docs/new.md"}, "Link it.")]
        )

      cases = [{"16.11.0", file_comment}, {"19.1.0", review(:request_changes, "Fix it.")}]

      for {version, review} <- cases do
        server = Mock.start!()
        ctx = %{ctx | server: server, host: %{ctx.host | api_base: server.url}}
        gitlab(ctx, version)

        assert {:error, {:unsupported, _host, what}} = GitLab.publish(ctx.host, ctx.pr, review)
        assert what =~ "GitLab"
        assert writes(ctx) == [], "GitLab #{version}"
      end
    end

    test "a Thread on a file that is not in the diff", ctx do
      gitlab(ctx, "19.2.0")
      review = review(:feedback, "", comments: [comment(lines(:new, "nowhere.rs", 1, 1), "?")])

      assert {:error, {:unexpected, _host, message}} = GitLab.publish(ctx.host, ctx.pr, review)
      assert message =~ "nowhere.rs isn't in the Pull Request's diff"
      assert writes(ctx) == []
    end
  end

  describe "resolving and reopening Threads" do
    setup ctx do
      gitlab(ctx, "19.2.0")
      Mock.route(ctx.server, "PUT", @mr <> "/discussions/t2", {200, [], %{}})
      Mock.route(ctx.server, "PUT", @mr <> "/discussions/t3", {200, [], %{}})
      :ok
    end

    test "resolves with the reply that is sent, and the others and reopens after the notes",
         ctx do
      review =
        review(:feedback, "Summary.",
          replies: [%Review.Reply{thread: "t1", body: "Done."}],
          resolve: ["t1", "t2"],
          reopen: ["t3"]
        )

      assert {:ok, _url} = GitLab.publish(ctx.host, ctx.pr, review)

      assert writes(ctx) == [
               {"POST", "/draft_notes", %{"note" => "Summary."}},
               {"POST", "/draft_notes",
                %{
                  "note" => "Done.",
                  "in_reply_to_discussion_id" => "t1",
                  "resolve_discussion" => true
                }},
               {"PUT", "/discussions/t2", %{"resolved" => true}},
               {"PUT", "/discussions/t3", %{"resolved" => false}},
               {"POST", "/draft_notes/bulk_publish", %{"reviewer_state" => "reviewed"}}
             ]
    end

    test "that fails takes the Resolved changes back, with the draft notes", ctx do
      Mock.route(ctx.server, "POST", @mr <> "/draft_notes/bulk_publish", {
        429,
        [],
        %{"message" => "Try again later."}
      })

      review = review(:feedback, "Summary.", resolve: ["t2"], reopen: ["t3"])

      assert {:error, {:api, _host, 429, _message}} = GitLab.publish(ctx.host, ctx.pr, review)

      assert [
               {"POST", "/draft_notes", _},
               {"PUT", "/discussions/t2", %{"resolved" => true}},
               {"PUT", "/discussions/t3", %{"resolved" => false}},
               {"POST", "/draft_notes/bulk_publish", _},
               {"DELETE", "/draft_notes/501", nil},
               {"PUT", "/discussions/t2", %{"resolved" => false}},
               {"PUT", "/discussions/t3", %{"resolved" => true}}
             ] = writes(ctx)
    end
  end

  describe "a failure on the way" do
    test "deletes the draft notes and undoes the approval", ctx do
      gitlab(ctx, "19.2.0")

      Mock.route(ctx.server, "POST", @mr <> "/draft_notes/bulk_publish", {
        429,
        [],
        %{"message" => "This endpoint has been requested too many times. Try again later."}
      })

      review =
        review(:approve, "Ship it.", replies: [%Review.Reply{thread: "t1", body: "Thanks."}])

      assert {:error, {:api, _host, 429, "This endpoint has been requested too many times." <> _}} =
               GitLab.publish(ctx.host, ctx.pr, review)

      assert writes(ctx) == [
               {"POST", "/draft_notes", %{"note" => "Ship it."}},
               {"POST", "/draft_notes",
                %{"note" => "Thanks.", "in_reply_to_discussion_id" => "t1"}},
               {"POST", "/approve", %{"sha" => "head1"}},
               {"POST", "/draft_notes/bulk_publish", %{}},
               {"DELETE", "/draft_notes/501", nil},
               {"DELETE", "/draft_notes/502", nil},
               {"POST", "/unapprove", %{}}
             ]
    end

    test "that is a refused draft note deletes the ones before it", ctx do
      gitlab(ctx, "19.2.0")

      Mock.route(ctx.server, "POST", @mr <> "/draft_notes", fn request ->
        if request.body =~ "Here.",
          do: {400, [], %{"message" => %{"line_code" => ["can't be blank"]}}},
          else: {201, [], %{"id" => 501}}
      end)

      review =
        review(:feedback, "Summary.", comments: [comment(lines(:new, "src/a.rs", 1, 1), "Here.")])

      assert {:error, {:api, _host, 400, message}} = GitLab.publish(ctx.host, ctx.pr, review)
      assert message =~ "line_code"

      assert [
               {"POST", "/draft_notes", %{"note" => "Summary."}},
               {"POST", "/draft_notes", %{"note" => "Here." <> _}},
               {"DELETE", "/draft_notes/501", nil}
             ] = writes(ctx)
    end

    test "that lost the answer of bulk publish, which went through, is published and not undone",
         ctx do
      lost_answer(ctx, fn _after_failure -> [] end)

      assert GitLab.publish(ctx.host, ctx.pr, review(:approve, "Ship it.")) == {:ok, @url}

      assert [
               {"POST", "/draft_notes", _},
               {"POST", "/approve", _},
               {"POST", "/draft_notes/bulk_publish", _}
             ] =
               writes(ctx)
    end

    test "that lost the answer with the draft notes still there is undone", ctx do
      lost_answer(ctx, fn _after_failure -> [%{"id" => 501, "note" => "Ship it."}] end)

      assert {:error, {:api, _host, 502, "Bad Gateway"}} =
               GitLab.publish(ctx.host, ctx.pr, review(:approve, "Ship it."))

      assert [
               {"POST", "/draft_notes", _},
               {"POST", "/approve", _},
               {"POST", "/draft_notes/bulk_publish", _},
               {"DELETE", "/draft_notes/501", nil},
               {"POST", "/unapprove", %{}}
             ] = writes(ctx)
    end
  end

  # Bulk publish fails with HTTP 502, as when GitLab's answer is lost. The first read of the
  # draft notes (before Publish) finds none, the second `left.(:after_failure)`.
  defp lost_answer(ctx, left) do
    gitlab(ctx, "19.2.0")
    reads = :counters.new(1, [])

    Mock.route(ctx.server, "GET", @mr <> "/draft_notes", fn _request ->
      :counters.add(reads, 1, 1)
      {200, [], if(:counters.get(reads, 1) == 1, do: [], else: left.(:after_failure))}
    end)

    Mock.route(ctx.server, "POST", @mr <> "/draft_notes/bulk_publish", {502, [], "Bad Gateway"})
  end
end
