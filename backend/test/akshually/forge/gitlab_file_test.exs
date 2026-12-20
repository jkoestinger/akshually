defmodule Akshually.Forge.GitLabFileTest do
  # Reading a file at a GitLab Pull Request head against a mock HTTP server.
  use ExUnit.Case, async: false

  alias Akshually.Forge.GitLab
  alias Akshually.Forge.Host
  alias Akshually.Forge.PullRequest
  alias Akshually.MockForgeServer, as: Mock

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
