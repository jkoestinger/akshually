defmodule Akshually.Forge.GitHubTest do
  # The GitHub adapter's mapping and HTTP, against a mock server and never a real GitHub; the
  # Rust adapter's tests (`forge/github.rs`) are the reference.
  use ExUnit.Case, async: false

  import Akshually.CredentialSourcesHelper

  alias Akshually.Forge.GitHub
  alias Akshually.Forge.Host
  alias Akshually.Forge.PullRequest
  alias Akshually.Forge.RemoteThread
  alias Akshually.MockForgeServer, as: Mock

  @pull %{
    "html_url" => "https://github.test/acme/web/pull/482",
    "title" => "Add retries",
    "user" => %{"login" => "alice"},
    "head" => %{"ref" => "retries", "sha" => "headsha"},
    "base" => %{"ref" => "main", "sha" => "basesha"}
  }

  setup do
    server = Mock.start!()
    host = %Host{kind: :github, host: "github.test", api_base: server.url, token: "pasted"}
    pr = %PullRequest{host: "github.test", repo: "acme/web", number: 482}
    {:ok, server: server, host: host, pr: pr}
  end

  describe "recognising a Pull Request" do
    test "names it from any page of it, on its own host only" do
      host = %Host{kind: :github, host: "github.example.com"}
      place = %PullRequest{host: "github.example.com", repo: "acme/web", number: 482}

      assert GitHub.recognise(host, "https://github.example.com/acme/web/pull/482") ==
               {:ok, place}

      assert GitHub.recognise(host, "https://GITHUB.example.com/acme/web/pull/482/files") ==
               {:ok, place}

      assert GitHub.recognise(host, "https://github.com/acme/web/pull/482") == :error
      assert GitHub.recognise(host, "https://github.example.com/acme/web/issues/482") == :error
      assert GitHub.recognise(host, "not a url") == :error
    end
  end

  describe "polling the Pull Request for pushes" do
    test "asks conditionally: unchanged costs a 304, a push comes with its new state", ctx do
      Mock.route(ctx.server, "GET", "/repos/acme/web/pulls/482", fn request ->
        case request.headers["if-none-match"] do
          ~s("v1") -> {304, [], ""}
          _first -> {200, [{"etag", ~s("v1")}], Map.put(@pull, "state", "open")}
        end
      end)

      assert {:ok, %PullRequest{head_sha: "headsha", state: :open}, ~s("v1")} =
               GitHub.update(ctx.host, ctx.pr, nil)

      assert GitHub.update(ctx.host, ctx.pr, ~s("v1")) == {:ok, :unchanged}

      assert [%{headers: first}, %{headers: second}] = Mock.requests(ctx.server)
      refute Map.has_key?(first, "if-none-match")
      assert second["if-none-match"] == ~s("v1")
    end

    test "says a Pull Request merged or closed on the Forge is", ctx do
      merged = Map.merge(@pull, %{"state" => "closed", "merged" => true})
      Mock.route(ctx.server, "GET", "/repos/acme/web/pulls/482", {200, [], merged})
      assert {:ok, %PullRequest{state: :merged}, nil} = GitHub.update(ctx.host, ctx.pr, nil)

      closed = Map.merge(@pull, %{"state" => "closed", "merged" => false})
      Mock.route(ctx.server, "GET", "/repos/acme/web/pulls/482", {200, [], closed})
      assert {:ok, %PullRequest{state: :closed}, nil} = GitHub.update(ctx.host, ctx.pr, nil)
    end

    test "that fails, offline or rate limited, is an error and nothing else", ctx do
      Mock.route(ctx.server, "GET", "/repos/acme/web/pulls/482", {
        403,
        [],
        %{"message" => "API rate limit exceeded"}
      })

      assert {:error, {:api, _host, 403, "API rate limit exceeded"}} =
               GitHub.update(ctx.host, ctx.pr, nil)
    end
  end

  describe "the Pull Request" do
    test "is mapped to Forge-neutral terms, asked for with the token", ctx do
      Mock.route(ctx.server, "GET", "/repos/acme/web/pulls/482", {200, [], @pull})

      assert {:ok, pr} = GitHub.pull_request(ctx.host, ctx.pr)

      assert %PullRequest{
               url: "https://github.test/acme/web/pull/482",
               title: "Add retries",
               author: "alice",
               head_branch: "retries",
               head_sha: "headsha",
               base_branch: "main",
               base_sha: "basesha"
             } = pr

      assert [%{headers: %{"authorization" => "Bearer pasted"}}] = Mock.requests(ctx.server)
    end

    test "that doesn't exist is Not found, naming it", ctx do
      assert GitHub.pull_request(ctx.host, ctx.pr) ==
               {:error, {:not_found, "github.test/acme/web#482"}}
    end

    test "that the token can't read is Unauthorized", ctx do
      Mock.route(
        ctx.server,
        "GET",
        "/repos/acme/web/pulls/482",
        {401, [], %{"message" => "Bad credentials"}}
      )

      assert GitHub.pull_request(ctx.host, ctx.pr) == {:error, {:unauthorized, ctx.host, 401}}
    end

    test "that fails on the Forge says what GitHub said", ctx do
      Mock.route(
        ctx.server,
        "GET",
        "/repos/acme/web/pulls/482",
        {500, [], %{"message" => "Server Error"}}
      )

      assert GitHub.pull_request(ctx.host, ctx.pr) ==
               {:error, {:api, ctx.host, 500, "Server Error"}}
    end

    test "that can't be reached is an Http error", ctx do
      host = %{ctx.host | api_base: "http://127.0.0.1:1"}

      assert {:error, {:http, ^host, _message}} = GitHub.pull_request(host, ctx.pr)
    end

    test "never follows redirects so the token stays on the API host", ctx do
      Mock.route(
        ctx.server,
        "GET",
        "/repos/acme/web/pulls/482",
        {302, [{"location", "#{ctx.server.url}/redirected"}], ""}
      )

      assert {:error, {:api, _host, 302, ""}} = GitHub.pull_request(ctx.host, ctx.pr)
      assert length(Mock.requests(ctx.server)) == 1
    end

    test "reports :cli_not_found when `gh` is missing and there are no other credentials", ctx do
      host = %{ctx.host | token: nil}

      assert {:error, {:cli_not_found, ^host, _config}} = GitHub.pull_request(host, ctx.pr)
      assert Mock.requests(ctx.server) == []
    end

    @tag :tmp_dir
    test "asks for credentials when `gh` has none, without calling the Forge", ctx do
      put_unauthenticated_cli!(ctx.tmp_dir, :gh)
      host = %{ctx.host | token: nil}

      assert {:error, {:no_credentials, ^host, _config}} = GitHub.pull_request(host, ctx.pr)
      assert Mock.requests(ctx.server) == []
    end
  end

  describe "the Changeset" do
    setup ctx do
      pr = %{ctx.pr | head_sha: "headsha", base_sha: "basesha"}

      Mock.route(
        ctx.server,
        "GET",
        "/repos/acme/web/compare/basesha...headsha",
        {200, [], %{"merge_base_commit" => %{"sha" => "mergebase"}}}
      )

      first_page = [
        %{
          "filename" => "lib.rs",
          "status" => "modified",
          "patch" => "@@ -1 +1,2 @@\n fn a() {}\n+fn b() {}"
        },
        %{"filename" => "logo.png", "status" => "added", "patch" => nil}
      ]

      second_page = [
        %{"filename" => "new.rs", "status" => "added", "patch" => "@@ -0,0 +1 @@\n+fn n() {}"},
        %{"filename" => "gone.rs", "status" => "removed", "patch" => "@@ -1 +0,0 @@\n-fn g() {}"},
        %{
          "filename" => "moved.rs",
          "previous_filename" => "old/moved.rs",
          "status" => "renamed",
          "patch" => "@@ -1 +1 @@\n-fn m() {}\n+fn m2() {}"
        }
      ]

      next = ~s(<#{ctx.server.url}/repositories/1/pulls/482/files?page=2>; rel="next")

      Mock.route(ctx.server, "GET", "/repos/acme/web/pulls/482/files", fn %{query: query} ->
        if query =~ "page=2",
          do: {200, [], second_page},
          else: {200, [{"link", next}], first_page}
      end)

      Mock.route(ctx.server, "GET", "/repositories/1/pulls/482/files", {200, [], second_page})
      {:ok, pr: pr}
    end

    test "has each file with the lines of GitHub's patch, over every page, sorted by path", ctx do
      assert {:ok, changeset} = GitHub.changeset(ctx.host, ctx.pr)

      assert Enum.map(changeset.files, &{&1.path, &1.status, &1.binary?}) == [
               {"gone.rs", :deleted, false},
               {"lib.rs", :modified, false},
               {"logo.png", :added, true},
               {"moved.rs", :modified, false},
               {"new.rs", :added, false}
             ]

      lib = Enum.find(changeset.files, &(&1.path == "lib.rs"))

      assert Enum.map(lib.lines, &{&1.kind, &1.old, &1.new}) == [
               {:hunk, nil, nil},
               {:context, 1, 1},
               {:added, nil, 2}
             ]
    end

    test "never sends the token to a page link that leaves the API", ctx do
      Mock.route(
        ctx.server,
        "GET",
        "/repos/acme/web/pulls/482/files",
        {200, [{"link", ~s(<http://elsewhere.invalid/x>; rel="next")}], []}
      )

      assert {:error, {:unexpected, _host, message}} = GitHub.changeset(ctx.host, ctx.pr)
      assert message =~ "leads off the API"
    end

    test "rejects a paginated response whose body is not a list", ctx do
      Mock.route(
        ctx.server,
        "GET",
        "/repos/acme/web/pulls/482/files",
        {200, [], %{"files" => []}}
      )

      assert {:error, {:unexpected, _host, "a page that is not a list"}} =
               GitHub.changeset(ctx.host, ctx.pr)
    end

    test "rejects a multi-page link cycle", ctx do
      page_1 = "#{ctx.server.url}/repos/acme/web/pulls/482/files?per_page=100"
      page_2 = "#{ctx.server.url}/repos/acme/web/pulls/482/files?per_page=100&page=2"

      Mock.route(ctx.server, "GET", "/repos/acme/web/pulls/482/files", fn %{query: query} ->
        if query =~ "page=2",
          do: {200, [{"link", ~s(<#{page_1}>; rel="next")}], []},
          else: {200, [{"link", ~s(<#{page_2}>; rel="next")}], []}
      end)

      result = GitHub.changeset(ctx.host, ctx.pr)

      assert {:error, {:unexpected, _host, "a page link loops"}} = result
    end

    test "says a file it can't download is an error, and doesn't raise", ctx do
      Mock.route(ctx.server, "GET", "/repos/acme/web/contents/lib.rs", {404, [], %{}})
      {:ok, changeset} = GitHub.changeset(ctx.host, ctx.pr)

      assert {:error, message} = changeset.read.(:new, "lib.rs")

      assert message =~ "lib.rs"
    end

    test "reads each side's whole text when asked: the merge-base for old, the head for new",
         ctx do
      raw = fn text -> fn _request -> {200, [], text} end end

      Mock.route(ctx.server, "GET", "/repos/acme/web/contents/lib.rs", fn %{query: query} ->
        if query =~ "ref=headsha", do: {200, [], "new text\n"}, else: {200, [], "old text\n"}
      end)

      Mock.route(
        ctx.server,
        "GET",
        "/repos/acme/web/contents/old/moved.rs",
        raw.("moved from here\n")
      )

      {:ok, changeset} = GitHub.changeset(ctx.host, ctx.pr)

      assert changeset.read.(:new, "lib.rs") == "new text\n"
      assert changeset.read.(:old, "lib.rs") == "old text\n"
      assert changeset.read.(:old, "moved.rs") == "moved from here\n"
      assert changeset.read.(:old, "new.rs") == ""
      assert changeset.read.(:new, "gone.rs") == ""

      assert Enum.any?(Mock.requests(ctx.server), &(&1.query =~ "ref=mergebase"))

      assert Enum.find(Mock.requests(ctx.server), &(&1.path =~ "contents/lib.rs")).headers[
               "accept"
             ] == "application/vnd.github.raw+json"
    end
  end

  describe "the Threads" do
    defp thread_node(overrides) do
      Map.merge(
        %{
          "id" => "PRT_1",
          "isResolved" => false,
          "resolvedBy" => nil,
          "isOutdated" => false,
          "path" => "lib.rs",
          "subjectType" => "LINE",
          "line" => 3,
          "originalLine" => 3,
          "startLine" => 2,
          "originalStartLine" => 2,
          "diffSide" => "RIGHT",
          "comments" => %{
            "pageInfo" => %{"hasNextPage" => false, "endCursor" => nil},
            "nodes" => [
              %{
                "body" => "Why?",
                "author" => %{"login" => "bob"},
                "diffHunk" => "@@ -1 +1 @@\n x"
              }
            ]
          }
        },
        overrides
      )
    end

    defp threads_answer(nodes),
      do:
        {200, [],
         %{
           "data" => %{
             "repository" => %{
               "pullRequest" => %{
                 "reviewThreads" => %{
                   "pageInfo" => %{"hasNextPage" => false, "endCursor" => nil},
                   "nodes" => nodes
                 }
               }
             }
           }
         }}

    test "are mapped with their anchors, Resolved and Outdated states", ctx do
      nodes = [
        thread_node(%{}),
        thread_node(%{
          "id" => "PRT_2",
          "isResolved" => true,
          "resolvedBy" => %{"login" => "carol"},
          "line" => 9,
          "startLine" => nil,
          "diffSide" => "LEFT"
        }),
        thread_node(%{
          "id" => "PRT_3",
          "isOutdated" => true,
          "line" => nil,
          "startLine" => nil,
          "originalLine" => 7,
          "originalStartLine" => 5
        }),
        thread_node(%{
          "id" => "PRT_4",
          "subjectType" => "FILE",
          "line" => nil,
          "originalLine" => nil,
          "comments" => %{
            "pageInfo" => %{"hasNextPage" => false, "endCursor" => nil},
            "nodes" => [%{"body" => "Split it", "author" => nil, "diffHunk" => ""}]
          }
        })
      ]

      Mock.route(ctx.server, "POST", "/graphql", threads_answer(nodes))

      assert {:ok, [lines, resolved, outdated, file]} = GitHub.threads(ctx.host, ctx.pr)

      assert %RemoteThread{
               id: "PRT_1",
               kind: :lines,
               path: "lib.rs",
               side: :new,
               start_line: 2,
               end_line: 3,
               resolved_by: nil,
               outdated: false
             } = lines

      assert [%RemoteThread.Comment{author: "bob", body: "Why?"}] = lines.comments
      assert lines.diff_hunk == "@@ -1 +1 @@\n x"

      assert %RemoteThread{side: :old, start_line: 9, end_line: 9, resolved_by: "carol"} =
               resolved

      assert %RemoteThread{outdated: true, start_line: 5, end_line: 7} = outdated

      assert %RemoteThread{
               kind: :file,
               path: "lib.rs",
               comments: [%{author: "ghost", body: "Split it"}]
             } = file
    end

    test "that are on a missing Pull Request fail as Not found", ctx do
      Mock.route(
        ctx.server,
        "POST",
        "/graphql",
        {200, [], %{"data" => %{"repository" => %{"pullRequest" => nil}}}}
      )

      assert GitHub.threads(ctx.host, ctx.pr) ==
               {:error, {:not_found, "github.test/acme/web#482"}}
    end

    test "are asked for page after page, and a Thread's Comments page after page", ctx do
      comment = fn body ->
        %{"body" => body, "author" => %{"login" => "bob"}, "diffHunk" => "@@ -1 +1 @@\n x"}
      end

      more = fn has_next -> %{"hasNextPage" => has_next, "endCursor" => "c"} end

      first_page =
        thread_node(%{
          "id" => "PRT_1",
          "comments" => %{"pageInfo" => more.(true), "nodes" => [comment.("one")]}
        })

      second_page = thread_node(%{"id" => "PRT_2"})

      Mock.route(ctx.server, "POST", "/graphql", fn %{body: body} ->
        %{"query" => query, "variables" => variables} = Jason.decode!(body)

        cond do
          query =~ "PullRequestReviewThread" ->
            {200, [],
             %{
               "data" => %{
                 "node" => %{
                   "comments" => %{"pageInfo" => more.(false), "nodes" => [comment.("two")]}
                 }
               }
             }}

          variables["after"] == nil ->
            {200, [], threads_page([first_page], more.(true))}

          true ->
            {200, [], threads_page([second_page], more.(false))}
        end
      end)

      assert {:ok, [first, second]} = GitHub.threads(ctx.host, ctx.pr)

      assert {first.id, Enum.map(first.comments, & &1.body)} == {"PRT_1", ["one", "two"]}
      assert second.id == "PRT_2"
    end

    defp threads_page(nodes, page_info) do
      %{
        "data" => %{
          "repository" => %{
            "pullRequest" => %{"reviewThreads" => %{"pageInfo" => page_info, "nodes" => nodes}}
          }
        }
      }
    end

    test "that GraphQL refuses fail with its message", ctx do
      Mock.route(
        ctx.server,
        "POST",
        "/graphql",
        {200, [], %{"errors" => [%{"message" => "Resource not accessible"}]}}
      )

      assert GitHub.threads(ctx.host, ctx.pr) ==
               {:error, {:api, ctx.host, 200, "Resource not accessible"}}
    end
  end

  describe "reading a file at the Pull Request head" do
    test "fetches a nested path at head_sha with the raw accept header", ctx do
      pr = %{ctx.pr | head_sha: "headsha"}

      Mock.route(
        ctx.server,
        "GET",
        "/repos/acme/web/contents/lib/nested/my%20file.ex",
        fn request ->
          assert request.query == "ref=headsha"
          assert request.headers["accept"] == "application/vnd.github.raw+json"
          {200, [], "defmodule Nested do\nend\n"}
        end
      )

      assert GitHub.file(ctx.host, pr, "lib/nested/my file.ex") ==
               {:ok, "defmodule Nested do\nend\n"}
    end

    test "returns a not_found error tuple on 404", ctx do
      pr = %{ctx.pr | head_sha: "headsha"}

      Mock.route(
        ctx.server,
        "GET",
        "/repos/acme/web/contents/lib/missing.ex",
        {404, [], %{"message" => "Not Found"}}
      )

      assert GitHub.file(ctx.host, pr, "lib/missing.ex") ==
               {:error, {:not_found, "acme/web: lib/missing.ex"}}
    end
  end
end
