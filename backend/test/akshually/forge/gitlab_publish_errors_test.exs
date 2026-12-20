defmodule Akshually.Forge.GitLabPublishErrorsTest do
  # Refusals, thread resolution/reopening, and rollback on failure when publishing to GitLab,
  # against a mock server and never a real GitLab.
  use ExUnit.Case, async: false

  import Akshually.Forge.GitLabPublishHelper

  alias Akshually.Forge.GitLab
  alias Akshually.Forge.Review
  alias Akshually.MockForgeServer, as: Mock

  setup do
    setup_mock()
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
      Mock.route(ctx.server, "PUT", mr_path() <> "/discussions/t2", {200, [], %{}})
      Mock.route(ctx.server, "PUT", mr_path() <> "/discussions/t3", {200, [], %{}})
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
      Mock.route(ctx.server, "POST", mr_path() <> "/draft_notes/bulk_publish", {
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

      Mock.route(ctx.server, "POST", mr_path() <> "/draft_notes/bulk_publish", {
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

      Mock.route(ctx.server, "POST", mr_path() <> "/draft_notes", fn request ->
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

      assert GitLab.publish(ctx.host, ctx.pr, review(:approve, "Ship it.")) == {:ok, mr_url()}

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

    Mock.route(ctx.server, "GET", mr_path() <> "/draft_notes", fn _request ->
      :counters.add(reads, 1, 1)
      {200, [], if(:counters.get(reads, 1) == 1, do: [], else: left.(:after_failure))}
    end)

    Mock.route(
      ctx.server,
      "POST",
      mr_path() <> "/draft_notes/bulk_publish",
      {502, [], "Bad Gateway"}
    )
  end
end
