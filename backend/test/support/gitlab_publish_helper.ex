defmodule Akshually.Forge.GitLabPublishHelper do
  @moduledoc """
  Shared mock GitLab API setup and request/fixture helpers for GitLab Publish tests.
  """

  use Boundary, top_level?: true, check: [in: false, out: false]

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

  @doc "The API path prefix for the fixture merge request."
  @spec mr_path() :: String.t()
  def mr_path, do: @mr

  @doc "The web URL for the fixture merge request."
  @spec mr_url() :: String.t()
  def mr_url, do: @url

  @doc "Starts a local `MockForgeServer` and returns `{:ok, server: ..., host: ..., pr: ...}`."
  @spec setup_mock() :: {:ok, server: map(), host: Host.t(), pr: PullRequest.t()}
  def setup_mock do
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

  @doc "Builds a GitLab merge request diff entry map for `old` -> `new` with `flags` and `text`."
  @spec diff(String.t(), String.t(), [String.t()], String.t()) :: map()
  def diff(old, new, flags, text) do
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

  @doc """
  Configures the default GitLab mock routes for a Publish run at `version` with `options`
  (`:left` existing draft notes and `:diffs` override).
  """
  @spec gitlab(map(), String.t(), keyword()) :: :ok
  def gitlab(ctx, version, options \\ []) do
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

    :ok
  end

  @doc "Overrides the merge request approvals route with `user_can_approve` and `user_has_approved`."
  @spec approvals(map(), boolean(), boolean()) :: :ok
  def approvals(ctx, can, has) do
    Mock.route(ctx.server, "GET", @mr <> "/approvals", {
      200,
      [],
      %{"approved" => false, "user_can_approve" => can, "user_has_approved" => has}
    })
  end

  @doc "Returns non-GET requests sent to the mock server as `{method, suffix_path, decoded_body}`."
  @spec writes(map()) :: [{String.t(), String.t(), term()}]
  def writes(ctx) do
    for %{method: method} = request <- Mock.requests(ctx.server), method != "GET" do
      body = if request.body == "", do: nil, else: Jason.decode!(request.body)
      {method, String.replace_prefix(request.path, @mr, ""), body}
    end
  end

  @doc "Builds a `%Review{}` struct for `verdict`, optional `body`, and optional `fields`."
  @spec review(atom(), String.t(), keyword()) :: Review.t()
  def review(verdict, body \\ "", fields \\ []),
    do: struct!(%Review{verdict: verdict, body: body}, fields)

  @doc "Builds a `%Review.Comment{}` struct."
  @spec comment(map(), String.t(), String.t() | nil) :: Review.Comment.t()
  def comment(anchor, body, suggestion \\ nil),
    do: %Review.Comment{anchor: anchor, body: body, suggestion: suggestion}

  @doc "Builds a line-range Anchor map."
  @spec lines(atom(), String.t(), pos_integer(), pos_integer()) :: map()
  def lines(side, path, first, last),
    do: %{kind: :lines, path: path, side: side, start: first, end: last}

  @doc "Merges GitLab's fixture diff SHAs with `fields`."
  @spec position(map()) :: map()
  def position(fields),
    do: Map.merge(%{"base_sha" => "mb1", "start_sha" => "target1", "head_sha" => "head1"}, fields)
end
