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

  import Bitwise, only: [band: 2]

  @gitlab_token_variables ["GITLAB_TOKEN", "GITLAB_ACCESS_TOKEN", "OAUTH_TOKEN"]

  # Standard install directories checked when a bare CLI name (`gh`, `glab`) isn't on `PATH`,
  # as happens when Akshually is launched from a GUI launcher with a minimal `PATH` (#118).
  @default_fallback_dirs ["/opt/homebrew/bin", "/usr/local/bin", "~/.local/bin"]

  # How long `gh` or `glab` may take to give a token, in milliseconds.
  @cli_timeout 10_000

  @type sources :: %{
          required(:gh) => Path.t(),
          required(:glab) => Path.t(),
          required(:env) => %{optional(String.t()) => String.t()},
          required(:config) => Path.t(),
          optional(:fallback_dirs) => [Path.t()],
          optional(:timeout) => pos_integer()
        }

  @doc "The standard install directories checked when a bare CLI name isn't on `PATH`."
  @spec default_fallback_dirs() :: [Path.t()]
  def default_fallback_dirs, do: @default_fallback_dirs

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

  Returns `{:error, :cli_not_found}` when `glab` cannot be found and no other source has a
  token, and `{:error, :none}` when `glab` was found but yielded no token.
  """
  @spec gitlab_token(Host.t(), sources()) :: {:ok, String.t()} | {:error, :none | :cli_not_found}
  def gitlab_token(%Host{} = host, sources) do
    # `glab` answers with its environment's token whatever the host: ask for its config only.
    clean = for variable <- @gitlab_token_variables, do: {variable, nil}
    env_host = bare_host(sources.env["GITLAB_HOST"] || "gitlab.com")

    fallback = fn ->
      if(String.downcase(env_host) == String.downcase(host.host),
        do: non_empty(sources.env["GITLAB_TOKEN"])
      ) ||
        non_empty(host.token)
    end

    token_from_sources(
      sources.glab,
      ["config", "get", "token", "--host", host.host],
      sources,
      [env: clean],
      fallback
    )
  end

  # `GITLAB_HOST` is taken by `glab` with or without a scheme.
  defp bare_host(value) do
    value |> String.trim() |> String.replace(~r{^[a-z]+://}i, "") |> String.trim_trailing("/")
  end

  @doc """
  A GitHub token for `host`: `gh`'s, then `GITHUB_TOKEN` for github.com (for GitHub
  Enterprise `GH_ENTERPRISE_TOKEN` or `GITHUB_ENTERPRISE_TOKEN`, as `gh` reads them), then
  the one pasted into the host's `[[hosts]]` entry.

  Returns `{:error, :cli_not_found}` when `gh` cannot be found and no other source has a
  token, and `{:error, :none}` when `gh` was found but yielded no token.
  """
  @spec github_token(Host.t(), sources()) :: {:ok, String.t()} | {:error, :none | :cli_not_found}
  def github_token(%Host{} = host, sources) do
    variables =
      if String.downcase(host.host) == "github.com",
        do: ["GITHUB_TOKEN"],
        else: ["GH_ENTERPRISE_TOKEN", "GITHUB_ENTERPRISE_TOKEN"]

    fallback = fn ->
      Enum.find_value(variables, &non_empty(sources.env[&1])) ||
        non_empty(host.token)
    end

    token_from_sources(
      sources.gh,
      ["auth", "token", "--hostname", host.host],
      sources,
      [],
      fallback
    )
  end

  defp token_from_sources(program, args, sources, options, fallback) do
    case try_candidates(candidate_programs(program, sources), args, sources, options) do
      {:ok, token} -> {:ok, token}
      :no_token -> fallback_or_error(fallback, :none)
      :not_found -> fallback_or_error(fallback, :cli_not_found)
    end
  end

  defp fallback_or_error(fallback, reason) do
    case fallback.() do
      nil -> {:error, reason}
      token -> {:ok, token}
    end
  end

  defp try_candidates([], _args, _sources, _options), do: :not_found

  defp try_candidates([candidate | rest], args, sources, options) do
    case cli_token(candidate, args, sources, options) do
      {:ok, token} -> {:ok, token}
      :no_token -> :no_token
      :unrunnable -> try_candidates(rest, args, sources, options)
    end
  end

  defp candidate_programs(program, sources) do
    if String.contains?(program, "/") do
      if executable?(program), do: [program], else: []
    else
      dirs = path_dirs(sources.env) ++ fallback_dirs(sources)

      dirs
      |> Enum.map(&Path.join(&1, program))
      |> Enum.filter(&executable?/1)
    end
  end

  defp fallback_dirs(sources) do
    sources
    |> Map.get(:fallback_dirs, @default_fallback_dirs)
    |> Enum.flat_map(&expand_dir(&1, sources.env))
  end

  defp expand_dir("~/" <> rest, env) do
    case non_empty(env["HOME"]) do
      nil -> []
      home -> [Path.join(home, rest)]
    end
  end

  defp expand_dir(dir, _env), do: [dir]

  defp path_dirs(env) do
    case Map.get(env, "PATH") do
      nil -> []
      path -> path |> String.split(":") |> Enum.reject(&(&1 == ""))
    end
  end

  defp executable?(path) do
    case File.stat(path) do
      {:ok, %File.Stat{type: :regular, mode: mode}} -> band(mode, 0o111) != 0
      _not_executable -> false
    end
  end

  # What the program prints, if it succeeds with some output. A timeout is `:no_token` (the CLI
  # was found and ran, e.g. `gh` waiting on a keyring prompt); an unrunnable binary is
  # `:unrunnable` so candidate search can try later directories.
  defp cli_token(program, args, sources, options) do
    task = Task.async(fn -> run_cli(program, args, options) end)

    case Task.yield(task, Map.get(sources, :timeout, @cli_timeout)) || Task.shutdown(task) do
      {:ok, result} -> result
      _no_answer -> :no_token
    end
  end

  defp run_cli(program, args, options) do
    case System.cmd(program, args, options) do
      {output, 0} ->
        case non_empty(output) do
          nil -> :no_token
          token -> {:ok, token}
        end

      {_output, _failed} ->
        :no_token
    end
  rescue
    # Candidate couldn't execute (e.g. mode 0o641, bad format, or vanished between stat and exec).
    error in [ErlangError] ->
      if error.original in [:eacces, :enoexec, :enoent], do: :unrunnable, else: :no_token
  end

  defp non_empty(nil), do: nil

  defp non_empty(token) do
    case String.trim(token) do
      "" -> nil
      trimmed -> trimmed
    end
  end
end
