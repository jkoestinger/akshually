defmodule Akshually.Forge.Credentials do
  @moduledoc """
  Finding a token for a Forge host, as the Rust app did, so an Update needs no
  reconfiguration: the Forge's CLI (`gh`), then the environment, then the token pasted into
  `config.toml`. A token meant for one host never goes to another.

  The sources are a map, `%{gh: program, env: variables, config: file}`, so tests use a
  fake `gh` and a controlled environment and never the human's own. A run's are
  `from_env/0`, which `config :akshually, :credential_sources` overrides.
  """

  alias Akshually.Config.Settings
  alias Akshually.Forge.Host

  @type sources :: %{gh: Path.t(), env: %{optional(String.t()) => String.t()}, config: Path.t()}

  @doc "The `gh` on `PATH`, this process's environment and the config file."
  @spec from_env() :: sources()
  def from_env do
    Application.get_env(:akshually, :credential_sources) ||
      %{gh: "gh", env: System.get_env(), config: Settings.file()}
  end

  @doc """
  A GitHub token for `host`: `gh`'s, then `GITHUB_TOKEN` for github.com (for GitHub
  Enterprise `GH_ENTERPRISE_TOKEN` or `GITHUB_ENTERPRISE_TOKEN`, as `gh` reads them), then
  the one pasted into the host's `[[hosts]]` entry.
  """
  @spec github_token(Host.t(), sources()) :: {:ok, String.t()} | {:error, :none}
  def github_token(%Host{} = host, sources) do
    variables =
      if String.downcase(host.host) == "github.com",
        do: ["GITHUB_TOKEN"],
        else: ["GH_ENTERPRISE_TOKEN", "GITHUB_ENTERPRISE_TOKEN"]

    found =
      cli_token(sources.gh, ["auth", "token", "--hostname", host.host]) ||
        Enum.find_value(variables, &non_empty(sources.env[&1])) ||
        non_empty(host.token)

    if found, do: {:ok, found}, else: {:error, :none}
  end

  # What the program prints, if it succeeds with some output. A missing program is no token.
  defp cli_token(program, args) do
    case System.cmd(program, args) do
      {output, 0} -> non_empty(output)
      {_output, _failed} -> nil
    end
  rescue
    # No such program, or it can't run.
    ErlangError -> nil
  end

  defp non_empty(nil), do: nil

  defp non_empty(token) do
    case String.trim(token) do
      "" -> nil
      trimmed -> trimmed
    end
  end
end
