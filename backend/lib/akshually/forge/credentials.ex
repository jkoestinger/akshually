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

  @gitlab_token_variables ["GITLAB_TOKEN", "GITLAB_ACCESS_TOKEN", "OAUTH_TOKEN"]

  # How long `gh` or `glab` may take to give a token, in milliseconds.
  @cli_timeout 10_000

  @type sources :: %{
          gh: Path.t(),
          glab: Path.t(),
          env: %{optional(String.t()) => String.t()},
          config: Path.t()
        }

  @doc "The `gh` and `glab` on `PATH`, this process's environment and the config file."
  @spec from_env() :: sources()
  def from_env do
    Application.get_env(:akshually, :credential_sources) ||
      %{gh: "gh", glab: "glab", env: System.get_env(), config: Settings.file()}
  end

  @doc """
  A GitLab token for `host`: `glab`'s (it has none to give while it keeps tokens in the OS
  keyring), then `GITLAB_TOKEN` if `host` is the one `GITLAB_HOST` names (gitlab.com when
  unset), as `glab` does, then the one pasted into the host's `[[hosts]]` entry.
  """
  @spec gitlab_token(Host.t(), sources()) :: {:ok, String.t()} | {:error, :none}
  def gitlab_token(%Host{} = host, sources) do
    # `glab` answers with its environment's token whatever the host: ask for its config only.
    clean = for variable <- @gitlab_token_variables, do: {variable, nil}
    env_host = bare_host(sources.env["GITLAB_HOST"] || "gitlab.com")

    found =
      cli_token(sources.glab, ["config", "get", "token", "--host", host.host], sources,
        env: clean
      ) ||
        if(String.downcase(env_host) == String.downcase(host.host),
          do: non_empty(sources.env["GITLAB_TOKEN"])
        ) ||
        non_empty(host.token)

    if found, do: {:ok, found}, else: {:error, :none}
  end

  # `GITLAB_HOST` is taken by `glab` with or without a scheme.
  defp bare_host(value) do
    value |> String.trim() |> String.replace(~r{^[a-z]+://}i, "") |> String.trim_trailing("/")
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
      cli_token(sources.gh, ["auth", "token", "--hostname", host.host], sources) ||
        Enum.find_value(variables, &non_empty(sources.env[&1])) ||
        non_empty(host.token)

    if found, do: {:ok, found}, else: {:error, :none}
  end

  # What the program prints, if it succeeds with some output. A missing program is no token,
  # and neither is one that doesn't answer in time (`gh` waiting on a keyring prompt).
  defp cli_token(program, args, sources, options \\ []) do
    task = Task.async(fn -> run_cli(program, args, options) end)

    case Task.yield(task, Map.get(sources, :timeout, @cli_timeout)) || Task.shutdown(task) do
      {:ok, token} -> token
      _no_answer -> nil
    end
  end

  defp run_cli(program, args, options) do
    case System.cmd(program, args, options) do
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
