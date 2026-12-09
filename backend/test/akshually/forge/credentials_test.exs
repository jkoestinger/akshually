defmodule Akshually.Forge.CredentialsTest do
  # The token lookup of the Rust app (`CredentialSources`): `gh`, then the environment, then
  # the token pasted into `config.toml`. Never the real `gh`, environment or config.
  use ExUnit.Case, async: true

  alias Akshually.Forge.Credentials
  alias Akshually.Forge.Host

  @moduletag :tmp_dir

  defp gh(dir, script) do
    path = Path.join(dir, "gh")
    File.write!(path, "#!/bin/sh\n" <> script)
    File.chmod!(path, 0o755)
    path
  end

  defp sources(gh, env \\ %{}), do: %{gh: gh, env: env, config: "/nowhere/config.toml"}

  test "prefers the token `gh` knows for the host", %{tmp_dir: dir} do
    gh = gh(dir, ~S|[ "$1 $2 $3 $4" = "auth token --hostname github.com" ] && echo ghp_from_gh|)
    host = %Host{kind: :github, host: "github.com", token: "pasted"}

    assert Credentials.github_token(host, sources(gh, %{"GITHUB_TOKEN" => "env"})) ==
             {:ok, "ghp_from_gh"}
  end

  test "gives up on a `gh` that doesn't answer in time and goes on to the next source", %{
    tmp_dir: dir
  } do
    gh = gh(dir, "sleep 5")
    host = %Host{kind: :github, host: "github.com"}
    sources = Map.put(sources(gh, %{"GITHUB_TOKEN" => "from_env"}), :timeout, 100)

    {microseconds, token} = :timer.tc(fn -> Credentials.github_token(host, sources) end)

    assert token == {:ok, "from_env"}
    assert microseconds < 2_000_000
  end

  test "falls back to GITHUB_TOKEN for github.com when `gh` has none", %{tmp_dir: dir} do
    gh = gh(dir, "exit 1")
    host = %Host{kind: :github, host: "github.com", token: "pasted"}

    assert Credentials.github_token(host, sources(gh, %{"GITHUB_TOKEN" => "from_env"})) ==
             {:ok, "from_env"}
  end

  test "a github.com token never goes to another host", %{tmp_dir: dir} do
    gh = gh(dir, "exit 1")
    host = %Host{kind: :github, host: "github.example.com"}
    env = %{"GITHUB_TOKEN" => "for_github_com", "GH_ENTERPRISE_TOKEN" => "for_enterprise"}

    assert Credentials.github_token(host, sources(gh, env)) == {:ok, "for_enterprise"}

    assert Credentials.github_token(host, sources(gh, %{"GITHUB_TOKEN" => "x"})) ==
             {:error, :none}
  end

  test "falls back to the token pasted into config.toml", %{tmp_dir: dir} do
    gh = gh(dir, "exit 1")
    host = %Host{kind: :github, host: "github.example.com", token: " pasted \n"}

    assert Credentials.github_token(host, sources(gh)) == {:ok, "pasted"}
  end

  test "knows no token when nothing gives one, even without a `gh` program" do
    host = %Host{kind: :github, host: "github.com", token: ""}

    assert Credentials.github_token(host, sources("/nonexistent/gh", %{"GITHUB_TOKEN" => " "})) ==
             {:error, :none}
  end
end
