defmodule Akshually.Forge.GitLabTest do
  # The GitLab adapter's mapping and HTTP, against a mock server and never a real GitLab.
  use ExUnit.Case, async: false

  import Akshually.CredentialSourcesHelper

  alias Akshually.Forge
  alias Akshually.Forge.GitLab
  alias Akshually.Forge.Host
  alias Akshually.Forge.PullRequest
  alias Akshually.Forge.RemoteThread
  alias Akshually.MockForgeServer, as: Mock

  @mr "/projects/platform%2Finfra/merge_requests/97"

  @merge_request %{
    "iid" => 97,
    "title" => "Rotate database credentials",
    "state" => "opened",
    "target_branch" => "main",
    "source_branch" => "rotate-creds",
    "author" => %{"username" => "tom"},
    "web_url" => "https://gitlab.example.com/platform/infra/-/merge_requests/97",
    "diff_refs" => %{"base_sha" => "mb1", "head_sha" => "head1", "start_sha" => "target1"}
  }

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

  describe "recognising a Pull Request" do
    test "names it from any page of a merge request, on its own host only" do
      host = %Host{kind: :gitlab, host: "gitlab.example.com"}
      place = %PullRequest{host: "gitlab.example.com", repo: "platform/infra", number: 97}

      for url <- [
            "https://gitlab.example.com/platform/infra/-/merge_requests/97",
            "https://gitlab.example.com/platform/infra/-/merge_requests/97/diffs",
            "https://gitlab.example.com/platform/infra/-/merge_requests/97#note_123",
            "https://GitLab.example.com/platform/infra/-/merge_requests/97?tab=commits"
          ] do
        assert GitLab.recognise(host, url) == {:ok, place}, url
      end

      assert GitLab.recognise(
               host,
               "https://gitlab.example.com/acme/backend/api/-/merge_requests/5"
             ) ==
               {:ok, %{place | repo: "acme/backend/api", number: 5}}
    end

    test "ignores what is not one of its merge requests" do
      host = %Host{kind: :gitlab, host: "gitlab.example.com"}

      for url <- [
            "https://gitlab.example.com/platform/infra/-/merge_requests",
            "https://gitlab.example.com/platform/infra/-/issues/97",
            "https://gitlab.example.com/platform/infra/-/merge_requests/abc",
            "https://gitlab.example.com/-/merge_requests/97",
            "https://gitlab.com/platform/infra/-/merge_requests/97",
            "https://github.com/platform/infra/pull/97",
            "not a url"
          ] do
        assert GitLab.recognise(host, url) == :error, url
      end
    end

    test "a host under a relative root drops the root from project paths" do
      host = %Host{
        kind: :gitlab,
        host: "example.com",
        api_base: "https://example.com/gitlab/api/v4"
      }

      assert GitLab.recognise(
               host,
               "https://example.com/gitlab/platform/infra/-/merge_requests/97"
             ) ==
               {:ok, %PullRequest{host: "example.com", repo: "platform/infra", number: 97}}

      assert GitLab.recognise(host, "https://example.com/platform/infra/-/merge_requests/97") ==
               :error
    end
  end

  describe "the Pull Request" do
    test "is the merge request in Forge-neutral terms, asked for by project path with the token",
         ctx do
      Mock.route(ctx.server, "GET", @mr, {200, [], @merge_request})

      assert {:ok, pr} = GitLab.pull_request(ctx.host, ctx.pr)

      assert %PullRequest{
               url: "https://gitlab.example.com/platform/infra/-/merge_requests/97",
               title: "Rotate database credentials",
               author: "tom",
               head_branch: "rotate-creds",
               head_sha: "head1",
               base_branch: "main",
               # GitLab's diff is against the merge-base, which it names.
               base_sha: "mb1",
               state: :open
             } = pr

      assert [%{headers: %{"authorization" => "Bearer pasted"}}] = Mock.requests(ctx.server)
    end

    test "that doesn't exist is Not found, naming it as a Pull Request", ctx do
      assert GitLab.pull_request(ctx.host, ctx.pr) ==
               {:error, {:not_found, "gitlab.example.com/platform/infra!97"}}
    end

    test "that the token can't read is Unauthorized", ctx do
      Mock.route(ctx.server, "GET", @mr, {401, [], %{"message" => "401 Unauthorized"}})

      assert GitLab.pull_request(ctx.host, ctx.pr) == {:error, {:unauthorized, ctx.host, 401}}
    end

    test "that fails on the Forge says what GitLab said, a message or an error", ctx do
      Mock.route(ctx.server, "GET", @mr, {500, [], %{"message" => "500 Internal Server Error"}})

      assert GitLab.pull_request(ctx.host, ctx.pr) ==
               {:error, {:api, ctx.host, 500, "500 Internal Server Error"}}

      Mock.route(ctx.server, "GET", @mr, {403, [], %{"error" => "insufficient_scope"}})

      assert GitLab.pull_request(ctx.host, ctx.pr) ==
               {:error, {:api, ctx.host, 403, "insufficient_scope"}}

      Mock.route(ctx.server, "GET", @mr, {400, [], %{"message" => %{"line_code" => ["is bad"]}}})

      assert {:error, {:api, _host, 400, ~s({"line_code":["is bad"]})}} =
               GitLab.pull_request(ctx.host, ctx.pr)
    end

    test "that has no diff yet is an unexpected answer, not a merge request", ctx do
      Mock.route(ctx.server, "GET", @mr, {200, [], %{@merge_request | "diff_refs" => nil}})

      assert {:error, {:unexpected, _host, message}} = GitLab.pull_request(ctx.host, ctx.pr)
      assert message =~ "has no diff yet"
      refute message =~ "merge request"
    end

    test "reports :cli_not_found when `glab` is missing and there are no other credentials",
         ctx do
      host = %{ctx.host | token: nil}

      assert {:error, {:cli_not_found, ^host, _config}} = GitLab.pull_request(host, ctx.pr)
      assert Mock.requests(ctx.server) == []
    end

    @tag :tmp_dir
    test "asks for credentials when `glab` has none, without calling the Forge", ctx do
      put_unauthenticated_cli!(ctx.tmp_dir, :glab)
      host = %{ctx.host | token: nil}

      assert {:error, {:no_credentials, ^host, _config}} = GitLab.pull_request(host, ctx.pr)
      assert Mock.requests(ctx.server) == []
    end

    test "says GitLab's own states: merged, closed or locked is not open", ctx do
      for {state, expected} <- [{"merged", :merged}, {"closed", :closed}, {"locked", :closed}] do
        Mock.route(ctx.server, "GET", @mr, {200, [], %{@merge_request | "state" => state}})
        assert {:ok, %PullRequest{state: ^expected}} = GitLab.pull_request(ctx.host, ctx.pr)
      end
    end
  end

  describe "polling the Pull Request for pushes" do
    test "gives the Pull Request as it is now, with the ETag GitLab answered", ctx do
      Mock.route(ctx.server, "GET", @mr, fn request ->
        case request.headers["if-none-match"] do
          ~s("v1") -> {304, [], ""}
          _first -> {200, [{"etag", ~s("v1")}], @merge_request}
        end
      end)

      assert {:ok, %PullRequest{head_sha: "head1"}, ~s("v1")} =
               GitLab.update(ctx.host, ctx.pr, nil)

      assert GitLab.update(ctx.host, ctx.pr, ~s("v1")) == {:ok, :unchanged}
    end

    test "sees a push in the new head, and a merge in the state", ctx do
      pushed = put_in(@merge_request, ["diff_refs", "head_sha"], "head2")
      Mock.route(ctx.server, "GET", @mr, {200, [], %{pushed | "state" => "merged"}})

      assert {:ok, %PullRequest{head_sha: "head2", state: :merged}, nil} =
               GitLab.update(ctx.host, ctx.pr, nil)
    end
  end

  describe "the Changeset" do
    setup ctx do
      first = [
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
        }
      ]

      second = [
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
          "diff" => ""
        },
        %{
          "old_path" => "logo.png",
          "new_path" => "logo.png",
          "new_file" => true,
          "renamed_file" => false,
          "deleted_file" => false,
          "diff" => ""
        }
      ]

      Mock.route(ctx.server, "GET", @mr <> "/diffs", fn %{query: query} ->
        if query =~ "page=2",
          do: {200, [], second},
          else: {200, [{"x-next-page", "2"}], first}
      end)

      :ok
    end

    test "has each file with the lines of GitLab's diff, over every page, sorted by path", ctx do
      assert {:ok, changeset} = GitLab.changeset(ctx.host, ctx.pr)

      assert changeset.base == "mb1"

      # A rename is one file at its new path, as on GitHub; a pure rename has no lines and is
      # not a binary file, and a file with no diff that isn't one is.
      assert Enum.map(changeset.files, &{&1.path, &1.status, &1.binary?}) == [
               {"docs/new.md", :added, false},
               {"lib/b.rs", :modified, false},
               {"logo.png", :added, true},
               {"old.txt", :deleted, false},
               {"src/a.rs", :modified, false}
             ]

      a = Enum.find(changeset.files, &(&1.path == "src/a.rs"))

      assert Enum.map(a.lines, &{&1.kind, &1.old, &1.new}) == [
               {:hunk, nil, nil},
               {:removed, 1, nil},
               {:added, nil, 1}
             ]

      requests = Mock.requests(ctx.server)
      assert Enum.all?(requests, &(&1.headers["authorization"] == "Bearer pasted"))
      assert Enum.map(requests, & &1.query) |> Enum.all?(&(&1 =~ "per_page=100"))
    end

    test "says a file it can't download is an error, and doesn't raise", ctx do
      {:ok, changeset} = GitLab.changeset(ctx.host, ctx.pr)

      assert {:error, message} = changeset.read.(:new, "lib/b.rs")
      assert message =~ "lib/b.rs"
    end

    test "rejects a multi-page x-next-page cycle", ctx do
      Mock.route(ctx.server, "GET", @mr <> "/diffs", fn %{query: query} ->
        if query =~ "page=2",
          do: {200, [{"x-next-page", "1"}], []},
          else: {200, [{"x-next-page", "2"}], []}
      end)

      result = GitLab.changeset(ctx.host, ctx.pr)

      assert {:error, {:unexpected, _host, "a page link loops"}} = result
    end

    test "reads each side's whole text when asked: the merge-base for old, the head for new",
         ctx do
      raw = fn path, ref, text ->
        Mock.route(
          ctx.server,
          "GET",
          "/projects/platform%2Finfra/repository/files/#{path}/raw",
          fn %{query: query} ->
            if query =~ "ref=#{ref}", do: {200, [], text}, else: {404, [], %{"message" => "404"}}
          end
        )
      end

      raw.("src%2Fb.rs", "mb1", "fn b() {}\n")
      raw.("lib%2Fb.rs", "head1", "fn b() {}\n")
      raw.("src%2Fa.rs", "mb1", "fn a() {}\n")
      raw.("src%2Fa.rs", "head1", "fn a2() {}\n")

      assert {:ok, changeset} = GitLab.changeset(ctx.host, ctx.pr)

      # The old side of a renamed file is at its old path.
      assert changeset.read.(:old, "lib/b.rs") == "fn b() {}\n"
      assert changeset.read.(:new, "lib/b.rs") == "fn b() {}\n"
      assert changeset.read.(:old, "docs/new.md") == ""
      assert changeset.read.(:new, "old.txt") == ""
    end

    test "asks for pages by number on its own API, until the last", ctx do
      Mock.route(ctx.server, "GET", @mr <> "/diffs", fn %{query: query} ->
        if query =~ "page=2",
          do: {200, [{"x-next-page", ""}], []},
          else: {200, [{"x-next-page", "2"}], []}
      end)

      assert {:ok, %{files: []}} = GitLab.changeset(ctx.host, ctx.pr)
      assert length(Mock.requests(ctx.server)) == 2
    end

    test "stops paginating when x-next-page repeats the current page", ctx do
      Mock.route(ctx.server, "GET", @mr <> "/diffs", {200, [{"x-next-page", "1"}], []})

      assert {:ok, %{files: []}} = GitLab.changeset(ctx.host, ctx.pr)
      assert length(Mock.requests(ctx.server)) == 1
    end

    test "rejects a paginated response whose body is not a list", ctx do
      Mock.route(ctx.server, "GET", @mr <> "/diffs", {200, [], %{"diffs" => []}})

      assert {:error, {:unexpected, _host, "a page that is not a list"}} =
               GitLab.changeset(ctx.host, ctx.pr)
    end
  end

  describe "the Threads" do
    @thread_position %{
      "head_sha" => "head1",
      "old_path" => "src/a.rs",
      "new_path" => "src/a.rs",
      "position_type" => "text",
      "old_line" => nil,
      "new_line" => 1,
      "line_range" => nil
    }

    defp note(attrs) do
      Map.merge(
        %{
          "system" => false,
          "resolved" => false,
          "resolved_by" => nil,
          "author" => %{"username" => "lee"}
        },
        attrs
      )
    end

    setup ctx do
      first = [
        %{
          "id" => "rename",
          "notes" => [
            note(%{"body" => "Why the rename?", "position" => @thread_position}),
            note(%{"body" => "added 1 commit", "system" => true}),
            note(%{"body" => "Clearer.", "author" => %{"username" => "tom"}})
          ]
        },
        %{
          "id" => "old-lines",
          "notes" => [
            note(%{
              "body" => "Still needed?",
              "author" => nil,
              "resolved" => true,
              "resolved_by" => %{"username" => "tom"},
              "position" => %{
                @thread_position
                | "old_path" => "old.txt",
                  "new_path" => "old.txt",
                  "old_line" => 5,
                  "new_line" => nil,
                  "line_range" => %{
                    "start" => %{"old_line" => 3, "new_line" => nil},
                    "end" => %{"old_line" => 5, "new_line" => nil}
                  }
              }
            })
          ]
        },
        %{
          "id" => "typo",
          "notes" => [
            note(%{
              "body" => "Typo here.",
              "position" => %{
                @thread_position
                | "head_sha" => "head0",
                  "new_line" => 7,
                  "line_range" => %{
                    "start" => %{"old_line" => nil, "new_line" => 6},
                    "end" => %{"old_line" => nil, "new_line" => 7}
                  }
              }
            })
          ]
        }
      ]

      second = [
        %{
          "id" => "file",
          "notes" => [
            note(%{
              "body" => "Link this from the README.",
              "author" => %{"username" => "sam"},
              "position" => %{
                @thread_position
                | "old_path" => "docs/new.md",
                  "new_path" => "docs/new.md",
                  "position_type" => "file",
                  "new_line" => nil
              }
            })
          ]
        },
        %{
          "id" => "general",
          "notes" => [note(%{"body" => "Looks good overall."})]
        },
        %{"id" => "system", "notes" => [note(%{"body" => "requested review", "system" => true})]},
        %{
          "id" => "moved-file",
          "notes" => [
            note(%{
              "body" => "Old side of a renamed file.",
              "position" => %{
                @thread_position
                | "old_path" => "src/b.rs",
                  "new_path" => "lib/b.rs",
                  "old_line" => 2,
                  "new_line" => nil
              }
            })
          ]
        }
      ]

      Mock.route(ctx.server, "GET", @mr <> "/discussions", fn %{query: query} ->
        if query =~ "page=2",
          do: {200, [], second},
          else: {200, [{"x-next-page", "2"}], first}
      end)

      :ok
    end

    test "are the discussions on the diff, mapped with their anchors, Resolved and Outdated",
         ctx do
      assert {:ok, threads} = GitLab.threads(ctx.host, ctx.pr)

      comment = fn author, body -> %RemoteThread.Comment{author: author, body: body} end

      # General comments on the merge request aren't diff Threads, and system notes aren't
      # anyone's comments.
      assert threads == [
               %RemoteThread{
                 id: "rename",
                 kind: :lines,
                 path: "src/a.rs",
                 side: :new,
                 start_line: 1,
                 end_line: 1,
                 comments: [comment.("lee", "Why the rename?"), comment.("tom", "Clearer.")]
               },
               %RemoteThread{
                 id: "old-lines",
                 kind: :lines,
                 path: "old.txt",
                 side: :old,
                 start_line: 3,
                 end_line: 5,
                 resolved_by: "tom",
                 comments: [comment.("ghost", "Still needed?")]
               },
               %RemoteThread{
                 id: "typo",
                 kind: :lines,
                 path: "src/a.rs",
                 side: :new,
                 start_line: 6,
                 end_line: 7,
                 outdated: true,
                 comments: [comment.("lee", "Typo here.")]
               },
               %RemoteThread{
                 id: "file",
                 kind: :file,
                 path: "docs/new.md",
                 comments: [comment.("sam", "Link this from the README.")]
               },
               # On the old side of a renamed file, where the Changeset has the file once,
               # at its new path.
               %RemoteThread{
                 id: "moved-file",
                 kind: :lines,
                 path: "lib/b.rs",
                 side: :old,
                 start_line: 2,
                 end_line: 2,
                 comments: [comment.("lee", "Old side of a renamed file.")]
               }
             ]
    end

    test "that are on a missing merge request fail as Not found", ctx do
      Mock.route(ctx.server, "GET", @mr <> "/discussions", {404, [], %{"message" => "404"}})

      assert GitLab.threads(ctx.host, ctx.pr) ==
               {:error, {:not_found, "gitlab.example.com/platform/infra!97"}}
    end
  end

  describe "the person reviewing" do
    test "is the username of the token's user", ctx do
      Mock.route(ctx.server, "GET", "/user", {200, [], %{"id" => 1, "username" => "lee"}})

      assert GitLab.viewer(ctx.host) == {:ok, "lee"}
    end

    test "that GitLab names no one is an unexpected answer", ctx do
      Mock.route(ctx.server, "GET", "/user", {200, [], %{"id" => 1}})

      assert {:error, {:unexpected, _host, _message}} = GitLab.viewer(ctx.host)
    end
  end

  test "its credentials have the Forge's own words for how to give them", ctx do
    host = ctx.host

    message = Forge.error_message({:no_credentials, host, "/home/me/config.toml"})

    assert message =~ "glab auth login --hostname gitlab.example.com"
    assert message =~ "GITLAB_TOKEN"
    assert message =~ ~s(kind = "gitlab")
    refute message =~ "merge request"
  end

  describe "reading a file at the Pull Request head" do
    test "fetches a URL-encoded nested path at head_sha", ctx do
      Mock.route(
        ctx.server,
        "GET",
        "/projects/platform%2Finfra/repository/files/src%2Fnested%2Fapp.ex/raw",
        fn request ->
          assert request.query == "ref=head1"
          {200, [], "defmodule App do\nend\n"}
        end
      )

      assert GitLab.file(ctx.host, ctx.pr, "src/nested/app.ex") ==
               {:ok, "defmodule App do\nend\n"}
    end

    test "returns a not_found error tuple on 404", ctx do
      Mock.route(
        ctx.server,
        "GET",
        "/projects/platform%2Finfra/repository/files/src%2Fmissing.ex/raw",
        {404, [], %{"message" => "404 File Not Found"}}
      )

      assert GitLab.file(ctx.host, ctx.pr, "src/missing.ex") ==
               {:error, {:not_found, "platform/infra: src/missing.ex"}}
    end
  end
end
