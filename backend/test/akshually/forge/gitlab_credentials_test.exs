defmodule Akshually.Forge.GitLabCredentialsTest do
  # The Rust app's `gitlab_token`: `glab`, then `GITLAB_TOKEN` for the host `GITLAB_HOST`
  # names (gitlab.com when unset), then the pasted token. Never the real `glab` or environment.
  use ExUnit.Case, async: true

  alias Akshually.Forge.Credentials
  alias Akshually.Forge.Host

  @moduletag :tmp_dir

  # A `glab` that knows `token` for `host`, and gives nothing when handed a token in its
  # environment: it would answer that one whatever the host.
  defp glab(dir, host, token) do
    path = Path.join(dir, "glab")

    File.write!(path, """
    #!/bin/sh
    [ -n "$GITLAB_TOKEN$GITLAB_ACCESS_TOKEN$OAUTH_TOKEN" ] && exit 0
    [ "$*" = "config get token --host #{host}" ] && echo #{token}
    exit 0
    """)

    File.chmod!(path, 0o755)
    path
  end

  defp sources(glab, env \\ %{}),
    do: %{gh: "/nonexistent/gh", glab: glab, env: env, config: "/nowhere/config.toml"}

  test "prefers the token `glab` knows for the host", %{tmp_dir: dir} do
    host = %Host{kind: :gitlab, host: "gitlab.example.com", token: "pasted"}
    env = %{"GITLAB_HOST" => "gitlab.example.com", "GITLAB_TOKEN" => "env"}

    assert Credentials.gitlab_token(host, sources(glab(dir, host.host, "glpat_glab"), env)) ==
             {:ok, "glpat_glab"}
  end

  test "when glab prints nothing, GITLAB_TOKEN serves the host GITLAB_HOST names", %{tmp_dir: dir} do
    host = %Host{kind: :gitlab, host: "gitlab.example.com", token: "pasted"}
    env = %{"GITLAB_HOST" => "https://gitlab.example.com/", "GITLAB_TOKEN" => "from_env"}

    assert Credentials.gitlab_token(host, sources(glab(dir, "gitlab.other.com", "x"), env)) ==
             {:ok, "from_env"}
  end

  test "without GITLAB_HOST, GITLAB_TOKEN is gitlab.com's", %{tmp_dir: dir} do
    glab = glab(dir, "nowhere", "x")
    env = %{"GITLAB_TOKEN" => "from_env"}

    assert Credentials.gitlab_token(%Host{kind: :gitlab, host: "gitlab.com"}, sources(glab, env)) ==
             {:ok, "from_env"}

    assert Credentials.gitlab_token(
             %Host{kind: :gitlab, host: "gitlab.example.com"},
             sources(glab, env)
           ) == {:error, :none}
  end

  test "a token meant for one host is never sent to another, and the pasted one is the last resort",
       %{tmp_dir: dir} do
    host = %Host{kind: :gitlab, host: "gitlab.example.com", token: " pasted \n"}
    env = %{"GITLAB_TOKEN" => "for_gitlab_com"}

    assert Credentials.gitlab_token(host, sources(glab(dir, "nowhere", "x"), env)) ==
             {:ok, "pasted"}
  end

  test "reports :cli_not_found when `glab` is missing and no other source has a token" do
    host = %Host{kind: :gitlab, host: "gitlab.com"}

    assert Credentials.gitlab_token(host, sources("/nonexistent/glab")) ==
             {:error, :cli_not_found}
  end

  test "falls back to GITLAB_TOKEN when `glab` is missing" do
    host = %Host{kind: :gitlab, host: "gitlab.com", token: "pasted"}

    token =
      Credentials.gitlab_token(
        host,
        sources("/nonexistent/glab", %{"GITLAB_TOKEN" => "from_env"})
      )

    assert token == {:ok, "from_env"}
  end

  test "falls back to the pasted token when `glab` is missing" do
    host = %Host{kind: :gitlab, host: "gitlab.com", token: "pasted"}

    token = Credentials.gitlab_token(host, sources("/nonexistent/glab"))

    assert token == {:ok, "pasted"}
  end

  test "falls back to fallback directories when bare `glab` is absent from PATH", %{tmp_dir: dir} do
    path_dir = Path.join(dir, "path_bin")
    fallback_dir = Path.join(dir, "fallback_bin")
    File.mkdir_p!(path_dir)
    File.mkdir_p!(fallback_dir)
    host = %Host{kind: :gitlab, host: "gitlab.example.com"}
    glab(fallback_dir, host.host, "from_fallback")

    sources =
      sources("glab", %{"PATH" => path_dir})
      |> Map.put(:fallback_dirs, [fallback_dir])

    assert Credentials.gitlab_token(host, sources) == {:ok, "from_fallback"}
  end

  test "prefers bare `glab` on PATH over fallback directories", %{tmp_dir: dir} do
    path_dir = Path.join(dir, "path_bin")
    fallback_dir = Path.join(dir, "fallback_bin")
    File.mkdir_p!(path_dir)
    File.mkdir_p!(fallback_dir)
    host = %Host{kind: :gitlab, host: "gitlab.example.com"}
    glab(fallback_dir, host.host, "from_fallback")
    glab(path_dir, host.host, "from_path")

    sources =
      sources("glab", %{"PATH" => path_dir})
      |> Map.put(:fallback_dirs, [fallback_dir])

    assert Credentials.gitlab_token(host, sources) == {:ok, "from_path"}
  end

  test "an explicit `glab` path never falls back to PATH or fallback directories", %{tmp_dir: dir} do
    host = %Host{kind: :gitlab, host: "gitlab.example.com"}
    glab(dir, host.host, "should_not_run")

    sources =
      sources("/nonexistent/glab", %{"PATH" => dir})
      |> Map.put(:fallback_dirs, [dir])

    assert Credentials.gitlab_token(host, sources) == {:error, :cli_not_found}
  end
end

defmodule Akshually.Forge.GitLabCredentialsEnvTest do
  # The process's own environment, which `glab` would answer from whatever the host: it must
  # not reach `glab`, or a gitlab.com token would be sent to another host.
  use ExUnit.Case, async: false

  alias Akshually.Forge.Credentials
  alias Akshually.Forge.Host

  @moduletag :tmp_dir

  test "glab is run without the tokens of this process's environment", %{tmp_dir: dir} do
    # Like the real one: a token in its environment is its answer, for any host.
    glab = Path.join(dir, "glab")

    File.write!(glab, """
    #!/bin/sh
    [ -n "$GITLAB_TOKEN" ] && echo "$GITLAB_TOKEN" && exit 0
    echo from_glab_config
    """)

    File.chmod!(glab, 0o755)
    System.put_env("GITLAB_TOKEN", "for_gitlab_com")
    on_exit(fn -> System.delete_env("GITLAB_TOKEN") end)

    sources = %{gh: "/nonexistent/gh", glab: glab, env: %{}, config: "/nowhere/config.toml"}
    host = %Host{kind: :gitlab, host: "gitlab.example.com"}

    assert Credentials.gitlab_token(host, sources) == {:ok, "from_glab_config"}
  end
end
