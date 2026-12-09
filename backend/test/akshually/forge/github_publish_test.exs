defmodule Akshually.Forge.GitHubPublishTest do
  # Publishing through the GitHub adapter, against a mock server and never a real GitHub; the
  # Rust adapter's tests (`tests/github_publish.rs`) are the reference.
  use ExUnit.Case, async: false

  alias Akshually.Forge.GitHub
  alias Akshually.Forge.Host
  alias Akshually.Forge.PullRequest
  alias Akshually.Forge.Review
  alias Akshually.MockForgeServer, as: Mock

  @review_url "https://github.test/acme/web/pull/482#pullrequestreview-77"

  setup do
    server = Mock.start!()
    host = %Host{kind: :github, host: "github.test", api_base: server.url, token: "pasted"}

    pr = %PullRequest{
      host: "github.test",
      repo: "acme/web",
      number: 482,
      author: "maria",
      head_sha: "head1",
      base_sha: "base1"
    }

    # The happy path of every operation; a test replaces what it wants to go differently.
    serve(server, %{})
    {:ok, server: server, host: host, pr: pr}
  end

  # Answers GraphQL by the operation named in the query, with `overrides` (operation => a
  # function of the variables, answering `{status, data}` or `{:errors, message}`).
  defp serve(server, overrides) do
    handlers = Map.merge(happy(), overrides)

    Mock.route(server, "POST", "/graphql", fn request ->
      %{"query" => query, "variables" => variables} = Jason.decode!(request.body)

      {_operation, handler} =
        Enum.find(handlers, fn {operation, _} -> query =~ ~r/\b#{operation}\(/ end)

      case handler.(variables) do
        {:errors, message} -> {200, [], %{"data" => nil, "errors" => [%{"message" => message}]}}
        {status, data} when is_integer(status) -> {status, [], data}
        data -> {200, [], %{"data" => data}}
      end
    end)
  end

  defp happy do
    %{
      "pullRequest" => fn _ ->
        %{"repository" => %{"pullRequest" => %{"id" => "PR_1", "headRefOid" => "head1"}}}
      end,
      "addPullRequestReview" => fn _ ->
        %{"addPullRequestReview" => %{"pullRequestReview" => %{"id" => "PRRV_1"}}}
      end,
      "addPullRequestReviewThread" => fn _ ->
        %{"addPullRequestReviewThread" => %{"thread" => %{"id" => "PRRT_9"}}}
      end,
      "addPullRequestReviewThreadReply" => fn _ ->
        %{"addPullRequestReviewThreadReply" => %{"comment" => %{"id" => "PRRC_5"}}}
      end,
      "submitPullRequestReview" => fn _ ->
        %{"submitPullRequestReview" => %{"pullRequestReview" => %{"url" => @review_url}}}
      end,
      "deletePullRequestReview" => fn _ ->
        %{"deletePullRequestReview" => %{"pullRequestReview" => %{"id" => "PRRV_1"}}}
      end,
      "node" => fn _ -> %{"node" => %{"state" => "PENDING", "url" => nil}} end
    }
  end

  # The GraphQL operations the adapter sent, in order, with their variables.
  defp sent(server) do
    for %{path: "/graphql", body: body} <- Mock.requests(server) do
      %{"query" => query, "variables" => variables} = Jason.decode!(body)

      [_, operation] =
        Regex.run(~r/(?:mutation|query)\(.*?\{\s*(?:repository\()?(\w+)\(/s, query) || [nil, "?"]

      {operation, variables}
    end
  end

  defp operations(server), do: server |> sent() |> Enum.map(&elem(&1, 0))

  defp inputs(server, operation),
    do: for({^operation, %{"input" => input}} <- sent(server), do: input)

  defp lines(side, first, last),
    do: %{kind: :lines, path: "login.rs", side: side, start: first, end: last}

  describe "the person reviewing" do
    test "is the login of the token's user", ctx do
      Mock.route(ctx.server, "GET", "/user", {200, [], %{"login" => "lee", "id" => 1}})

      assert GitHub.viewer(ctx.host) == {:ok, "lee"}
      assert [%{headers: %{"authorization" => "Bearer pasted"}}] = Mock.requests(ctx.server)
    end

    test "may take every Verdict on someone else's Pull Request, and only feedback on their own",
         ctx do
      assert GitHub.verdicts(ctx.host, ctx.pr, false) ==
               {:ok, [:approve, :request_changes, :feedback]}

      assert GitHub.verdicts(ctx.host, ctx.pr, true) == {:ok, [:feedback]}
    end
  end

  describe "Publish" do
    test "sends one review: a pending review at the pinned head, its Threads, then the Verdict",
         ctx do
      review = %Review{
        verdict: :request_changes,
        body: "A few things first.",
        comments: [
          %Review.Comment{anchor: lines(:old, 1, 1), body: "Why was this removed?"},
          %Review.Comment{anchor: lines(:new, 2, 3), body: "Extract this."},
          %Review.Comment{anchor: %{kind: :file, path: "README.md"}, body: "Link the docs."}
        ]
      }

      assert GitHub.publish(ctx.host, ctx.pr, review) == {:ok, @review_url}

      assert operations(ctx.server) == [
               "repository",
               "addPullRequestReview",
               "addPullRequestReviewThread",
               "addPullRequestReviewThread",
               "addPullRequestReviewThread",
               "submitPullRequestReview"
             ]

      assert [%{"pullRequestId" => "PR_1", "commitOID" => "head1"}] =
               inputs(ctx.server, "addPullRequestReview")

      assert [removed, extract, docs] = inputs(ctx.server, "addPullRequestReviewThread")

      assert removed == %{
               "pullRequestReviewId" => "PRRV_1",
               "path" => "login.rs",
               "body" => "Why was this removed?",
               "subjectType" => "LINE",
               "line" => 1,
               "side" => "LEFT"
             }

      assert %{"startLine" => 2, "startSide" => "RIGHT", "line" => 3, "side" => "RIGHT"} = extract
      assert %{"subjectType" => "FILE", "path" => "README.md"} = docs

      assert [%{"pullRequestReviewId" => "PRRV_1", "event" => "REQUEST_CHANGES", "body" => body}] =
               inputs(ctx.server, "submitPullRequestReview")

      assert body == "A few things first."
    end

    test "sends feedback as GitHub's Comment and an approval as APPROVE", ctx do
      {:ok, _} = GitHub.publish(ctx.host, ctx.pr, %Review{verdict: :feedback, body: "Hm."})
      {:ok, _} = GitHub.publish(ctx.host, ctx.pr, %Review{verdict: :approve})

      assert ["COMMENT", "APPROVE"] =
               for(
                 %{"event" => event} <- inputs(ctx.server, "submitPullRequestReview"),
                 do: event
               )
    end

    test "writes a suggestion as GitHub's native block, in a longer fence around code with one",
         ctx do
      review = %Review{
        verdict: :approve,
        comments: [
          %Review.Comment{
            anchor: lines(:new, 2, 2),
            body: "Name it.",
            suggestion: "    okta();\n"
          },
          %Review.Comment{
            anchor: lines(:new, 4, 5),
            body: "Document it.",
            suggestion: "/// ```\n/// login();"
          },
          %Review.Comment{anchor: lines(:new, 7, 7), body: "Drop this.", suggestion: ""}
        ]
      }

      {:ok, _} = GitHub.publish(ctx.host, ctx.pr, review)

      assert [plain, fenced, delete] =
               for(
                 %{"body" => body} <- inputs(ctx.server, "addPullRequestReviewThread"),
                 do: body
               )

      assert plain == "Name it.\n\n```suggestion\n    okta();\n```"
      assert fenced == "Document it.\n\n````suggestion\n/// ```\n/// login();\n````"
      assert delete == "Drop this.\n\n```suggestion\n```"
    end

    test "puts replies in the pending review", ctx do
      review = %Review{
        verdict: :feedback,
        replies: [
          %Review.Reply{thread: "PRRT_1", body: "Agreed."},
          %Review.Reply{thread: "PRRT_2", body: "Fixed in head1."}
        ]
      }

      {:ok, _} = GitHub.publish(ctx.host, ctx.pr, review)

      assert [
               %{"pullRequestReviewThreadId" => "PRRT_1", "body" => "Agreed."},
               %{"pullRequestReviewThreadId" => "PRRT_2", "body" => "Fixed in head1."}
             ] = inputs(ctx.server, "addPullRequestReviewThreadReply")
    end

    test "marks Threads Resolved and reopens others before the review is submitted", ctx do
      serve(ctx.server, %{
        "resolveReviewThread" => fn _ ->
          %{"resolveReviewThread" => %{"thread" => %{"id" => "PRRT_1"}}}
        end,
        "unresolveReviewThread" => fn _ ->
          %{"unresolveReviewThread" => %{"thread" => %{"id" => "PRRT_2"}}}
        end
      })

      review = %Review{verdict: :approve, resolve: ["PRRT_1"], reopen: ["PRRT_2"]}

      assert {:ok, @review_url} = GitHub.publish(ctx.host, ctx.pr, review)

      assert [%{"threadId" => "PRRT_1"}] = inputs(ctx.server, "resolveReviewThread")
      assert [%{"threadId" => "PRRT_2"}] = inputs(ctx.server, "unresolveReviewThread")

      assert List.last(operations(ctx.server)) == "submitPullRequestReview"
    end

    test "that fails to resolve a Thread undoes those it did and deletes the pending review",
         ctx do
      serve(ctx.server, %{
        "resolveReviewThread" => fn %{"input" => %{"threadId" => id}} ->
          %{"resolveReviewThread" => %{"thread" => %{"id" => id}}}
        end,
        "unresolveReviewThread" => fn
          %{"input" => %{"threadId" => "PRRT_2"}} ->
            {:errors, "Could not resolve"}

          %{"input" => %{"threadId" => id}} ->
            %{"unresolveReviewThread" => %{"thread" => %{"id" => id}}}
        end
      })

      review = %Review{verdict: :approve, resolve: ["PRRT_1"], reopen: ["PRRT_2"]}

      assert {:error, {:api, _host, 200, "Could not resolve"}} =
               GitHub.publish(ctx.host, ctx.pr, review)

      # The reopening that failed was tried, and the Thread resolved before it is reopened again.
      assert [%{"threadId" => "PRRT_2"}, %{"threadId" => "PRRT_1"}] =
               inputs(ctx.server, "unresolveReviewThread")

      assert List.last(operations(ctx.server)) == "deletePullRequestReview"
      refute "submitPullRequestReview" in operations(ctx.server)
    end

    test "whose submit answer is lost but went through keeps the Threads as resolved", ctx do
      serve(ctx.server, %{
        "resolveReviewThread" => fn _ ->
          %{"resolveReviewThread" => %{"thread" => %{"id" => "PRRT_1"}}}
        end,
        "submitPullRequestReview" => fn _ -> {502, "Bad Gateway"} end,
        "node" => fn _ -> %{"node" => %{"state" => "APPROVED", "url" => @review_url}} end
      })

      review = %Review{verdict: :approve, resolve: ["PRRT_1"]}

      assert GitHub.publish(ctx.host, ctx.pr, review) == {:ok, @review_url}
      refute "unresolveReviewThread" in operations(ctx.server)
    end

    test "that GitHub refuses a Thread of deletes the pending review and submits nothing", ctx do
      serve(ctx.server, %{
        "addPullRequestReviewThread" => fn _ -> {:errors, "Line could not be resolved"} end
      })

      review = %Review{
        verdict: :approve,
        comments: [%Review.Comment{anchor: lines(:new, 40, 40), body: "Out of the diff."}]
      }

      assert {:error, {:api, _host, 200, "Line could not be resolved"}} =
               GitHub.publish(ctx.host, ctx.pr, review)

      assert List.last(operations(ctx.server)) == "deletePullRequestReview"
      refute "submitPullRequestReview" in operations(ctx.server)
    end

    test "whose submit answer is lost but went through is Published, and not undone", ctx do
      serve(ctx.server, %{
        "submitPullRequestReview" => fn _ -> {502, "Bad Gateway"} end,
        "node" => fn _ -> %{"node" => %{"state" => "APPROVED", "url" => @review_url}} end
      })

      assert GitHub.publish(ctx.host, ctx.pr, %Review{verdict: :approve}) == {:ok, @review_url}
      refute "deletePullRequestReview" in operations(ctx.server)
    end

    test "whose submit answer makes no sense but went through is Published, and not undone",
         ctx do
      serve(ctx.server, %{
        "submitPullRequestReview" => fn _ -> {200, %{}} end,
        "node" => fn _ -> %{"node" => %{"state" => "COMMENTED", "url" => @review_url}} end
      })

      assert GitHub.publish(ctx.host, ctx.pr, %Review{verdict: :approve}) == {:ok, @review_url}
      refute "deletePullRequestReview" in operations(ctx.server)
    end

    test "whose submit failed with the review still pending is deleted", ctx do
      serve(ctx.server, %{"submitPullRequestReview" => fn _ -> {502, "Bad Gateway"} end})

      assert {:error, {:api, _host, 502, _message}} =
               GitHub.publish(ctx.host, ctx.pr, %Review{verdict: :approve})

      assert List.last(operations(ctx.server)) == "deletePullRequestReview"
    end

    test "is refused before anything is sent when the Pull Request was pushed to since", ctx do
      serve(ctx.server, %{
        "pullRequest" => fn _ ->
          %{"repository" => %{"pullRequest" => %{"id" => "PR_1", "headRefOid" => "head2"}}}
        end
      })

      assert GitHub.publish(ctx.host, ctx.pr, %Review{verdict: :approve}) ==
               {:error, {:moved, "github.test/acme/web#482"}}

      assert operations(ctx.server) == ["repository"]
    end
  end
end
