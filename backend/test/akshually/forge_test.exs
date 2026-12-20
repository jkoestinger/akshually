defmodule Akshually.ForgeTest do
  use ExUnit.Case, async: true

  alias Akshually.Forge
  alias Akshually.Forge.Host

  describe "error_message/1" do
    test "tells the user to log in with `gh` when credentials are missing on github.com" do
      host = %Host{kind: :github, host: "github.com"}

      message = Forge.error_message({:no_credentials, host, "/home/me/config.toml"})

      assert message =~ "gh auth login --hostname github.com"
      assert message =~ "set GITHUB_TOKEN"
      assert message =~ ~s(kind = "github")
      refute message =~ "wasn't found on PATH"
    end

    test "says `gh` wasn't found on PATH for :cli_not_found on github.com" do
      host = %Host{kind: :github, host: "github.com"}

      message = Forge.error_message({:cli_not_found, host, "/home/me/config.toml"})

      assert message =~ "`gh` wasn't found on PATH"
      assert message =~ "/opt/homebrew/bin, /usr/local/bin, ~/.local/bin"
      assert message =~ "set GITHUB_TOKEN"
      assert message =~ ~s(kind = "github")
      assert message =~ "/home/me/config.toml"
      refute message =~ "gh auth login"
    end

    test "uses GH_ENTERPRISE_TOKEN for :cli_not_found on GitHub Enterprise" do
      host = %Host{kind: :github, host: "github.example.com"}

      message = Forge.error_message({:cli_not_found, host, "/home/me/config.toml"})

      assert message =~ "`gh` wasn't found on PATH"
      assert message =~ "set GH_ENTERPRISE_TOKEN"
      assert message =~ ~s(host = "github.example.com")
    end

    test "says `glab` wasn't found on PATH for :cli_not_found on GitLab" do
      host = %Host{kind: :gitlab, host: "gitlab.example.com"}

      message = Forge.error_message({:cli_not_found, host, "/home/me/config.toml"})

      assert message =~ "`glab` wasn't found on PATH"
      assert message =~ "/opt/homebrew/bin, /usr/local/bin, ~/.local/bin"
      assert message =~ "GITLAB_TOKEN"
      assert message =~ ~s(kind = "gitlab")
      assert message =~ "/home/me/config.toml"
      refute message =~ "glab auth login"
      refute message =~ "merge request"
    end
  end
end
