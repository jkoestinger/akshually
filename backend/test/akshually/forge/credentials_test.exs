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

  test "reports :cli_not_found when `gh` is missing and no other source has a token" do
    host = %Host{kind: :github, host: "github.com", token: ""}

    assert Credentials.github_token(host, sources("/nonexistent/gh", %{"GITHUB_TOKEN" => " "})) ==
             {:error, :cli_not_found}
  end

  test "falls back to GITHUB_TOKEN when `gh` is missing" do
    host = %Host{kind: :github, host: "github.com", token: "pasted"}

    token =
      Credentials.github_token(
        host,
        sources("/nonexistent/gh", %{"GITHUB_TOKEN" => "from_env"})
      )

    assert token == {:ok, "from_env"}
  end

  test "falls back to the pasted token when `gh` is missing" do
    host = %Host{kind: :github, host: "github.com", token: "pasted"}

    token = Credentials.github_token(host, sources("/nonexistent/gh"))

    assert token == {:ok, "pasted"}
  end

  test "prefers `gh` on PATH over fallback directories", %{tmp_dir: dir} do
    path_dir = Path.join(dir, "path_bin")
    fallback_dir = Path.join(dir, "fallback_bin")
    File.mkdir_p!(path_dir)
    File.mkdir_p!(fallback_dir)
    gh(path_dir, "echo from_path")
    gh(fallback_dir, "echo from_fallback")

    host = %Host{kind: :github, host: "github.com"}

    sources =
      sources("gh", %{"PATH" => path_dir})
      |> Map.put(:fallback_dirs, [fallback_dir])

    assert Credentials.github_token(host, sources) == {:ok, "from_path"}
  end

  test "falls back to fallback directories in order, skipping unusable entries", %{tmp_dir: dir} do
    empty_path = Path.join(dir, "empty_path")
    missing_dir = Path.join(dir, "missing")
    dir_entry = Path.join(dir, "dir_entry")
    non_exec = Path.join(dir, "non_exec")
    first_valid = Path.join(dir, "first_valid")
    second_valid = Path.join(dir, "second_valid")

    File.mkdir_p!(empty_path)
    File.mkdir_p!(Path.join(dir_entry, "gh"))
    File.mkdir_p!(non_exec)
    File.write!(Path.join(non_exec, "gh"), "#!/bin/sh\necho non_exec\n")
    File.chmod!(Path.join(non_exec, "gh"), 0o644)
    File.mkdir_p!(first_valid)
    File.mkdir_p!(second_valid)
    gh(first_valid, "echo from_first")
    gh(second_valid, "echo from_second")

    host = %Host{kind: :github, host: "github.com"}

    sources =
      sources("gh", %{"PATH" => empty_path})
      |> Map.put(:fallback_dirs, [missing_dir, dir_entry, non_exec, first_valid, second_valid])

    assert Credentials.github_token(host, sources) == {:ok, "from_first"}
  end

  test "expands ~/.local/bin from HOME in fallback directories", %{tmp_dir: dir} do
    local_bin = Path.join(dir, ".local/bin")
    File.mkdir_p!(local_bin)
    gh(local_bin, "echo from_home")
    host = %Host{kind: :github, host: "github.com"}

    sources =
      sources("gh", %{"HOME" => dir})
      |> Map.put(:fallback_dirs, ["~/.local/bin"])

    assert Credentials.github_token(host, sources) == {:ok, "from_home"}
  end

  test "skips ~/.local/bin in fallback directories when HOME is unset", %{tmp_dir: dir} do
    local_bin = Path.join(dir, ".local/bin")
    File.mkdir_p!(local_bin)
    gh(local_bin, "echo from_home")
    host = %Host{kind: :github, host: "github.com"}

    sources =
      sources("gh", %{})
      |> Map.put(:fallback_dirs, ["~/.local/bin"])

    assert Credentials.github_token(host, sources) == {:error, :cli_not_found}
  end

  test "skips an unrunnable candidate (mode 0o641) and runs a working `gh` in a later directory",
       %{tmp_dir: dir} do
    unrunnable_dir = Path.join(dir, "unrunnable")
    valid_dir = Path.join(dir, "valid")
    File.mkdir_p!(unrunnable_dir)
    File.mkdir_p!(valid_dir)
    unrunnable = gh(unrunnable_dir, "echo should_not_run")
    File.chmod!(unrunnable, 0o641)
    gh(valid_dir, "echo from_later")
    host = %Host{kind: :github, host: "github.com"}

    sources =
      sources("gh", %{"PATH" => ""})
      |> Map.put(:fallback_dirs, [unrunnable_dir, valid_dir])

    assert Credentials.github_token(host, sources) == {:ok, "from_later"}
  end

  test "reports :cli_not_found when only an unrunnable (mode 0o641) `gh` exists and no other source has a token",
       %{tmp_dir: dir} do
    unrunnable_dir = Path.join(dir, "unrunnable")
    File.mkdir_p!(unrunnable_dir)
    unrunnable = gh(unrunnable_dir, "echo should_not_run")
    File.chmod!(unrunnable, 0o641)
    host = %Host{kind: :github, host: "github.com"}

    sources =
      sources("gh", %{"PATH" => ""})
      |> Map.put(:fallback_dirs, [unrunnable_dir])

    assert Credentials.github_token(host, sources) == {:error, :cli_not_found}
  end

  test "skips a broken symlink and follows a symlink to an executable `gh` binary", %{
    tmp_dir: dir
  } do
    broken_dir = Path.join(dir, "broken")
    cellar_dir = Path.join(dir, "cellar")
    homebrew_dir = Path.join(dir, "homebrew_bin")
    File.mkdir_p!(broken_dir)
    File.mkdir_p!(cellar_dir)
    File.mkdir_p!(homebrew_dir)
    File.ln_s!(Path.join(dir, "does_not_exist"), Path.join(broken_dir, "gh"))
    real_gh = gh(cellar_dir, "echo from_symlink")
    File.ln_s!(real_gh, Path.join(homebrew_dir, "gh"))
    host = %Host{kind: :github, host: "github.com"}

    sources =
      sources("gh", %{"PATH" => ""})
      |> Map.put(:fallback_dirs, [broken_dir, homebrew_dir])

    assert Credentials.github_token(host, sources) == {:ok, "from_symlink"}
  end

  test "an explicit path never falls back to PATH or fallback directories", %{tmp_dir: dir} do
    gh(dir, "echo should_not_run")
    host = %Host{kind: :github, host: "github.com"}

    sources =
      sources("/nonexistent/gh", %{"PATH" => dir})
      |> Map.put(:fallback_dirs, [dir])

    assert Credentials.github_token(host, sources) == {:error, :cli_not_found}
  end

  test "returns :none rather than :cli_not_found when `gh` times out and no other source has a token",
       %{tmp_dir: dir} do
    gh = gh(dir, "sleep 5")
    host = %Host{kind: :github, host: "github.com"}
    sources = Map.put(sources(gh), :timeout, 100)

    assert Credentials.github_token(host, sources) == {:error, :none}
  end
end
