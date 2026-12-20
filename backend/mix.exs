defmodule Akshually.MixProject do
  use Mix.Project

  def project do
    [
      app: :akshually,
      version: "0.2.1",
      elixir: "~> 1.17",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      aliases: aliases(),
      deps: deps(),
      releases: releases(),
      compilers: [:boundary, :phoenix_live_view] ++ Mix.compilers(),
      listeners: [Phoenix.CodeReloader],
      consolidate_protocols: Mix.env() != :dev
    ]
  end

  # Configuration for the OTP application.
  #
  # Type `mix help compile.app` for more information.
  def application do
    [
      mod: {Akshually.Application, []},
      # `:inets` and `:ssl` are the Forge adapters' HTTP client (`Akshually.Forge.Http`).
      extra_applications: [:logger, :runtime_tools, :inets, :ssl]
    ]
  end

  def cli do
    [
      preferred_envs: [precommit: :test, check: :test, muex: :test]
    ]
  end

  # A plain release for the Tauri shell to embed: no mix at runtime, and the exqlite NIF
  # ships inside it because it is a dependency of the application.
  defp releases do
    [akshually: [include_executables_for: [:unix]]]
  end

  # Specifies which paths to compile per environment.
  # Custom Credo checks live under `credo/` so they are compiled only in `:dev` and `:test`
  # and never shipped in `:prod` releases.
  defp elixirc_paths(:test), do: ["lib", "test/support", "credo"]
  defp elixirc_paths(:dev), do: ["lib", "credo"]
  defp elixirc_paths(_), do: ["lib"]

  # Specifies your project dependencies.
  #
  # Type `mix help deps` for examples and options.
  defp deps do
    [
      {:boundary, "~> 0.12.1", runtime: false},
      {:sourceror, "~> 1.8", only: [:dev, :test]},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      # On-demand mutation testing for spotting gaps in ExUnit suites; not part of `mix check` or CI.
      {:muex, "~> 0.13.2", only: [:dev, :test], runtime: false},
      {:ash_phoenix, "~> 2.0"},
      {:ash_sqlite, "~> 0.3"},
      {:ash, "~> 3.0"},
      {:toml_elixir, "~> 3.3"},
      {:igniter, "~> 0.6", only: [:dev, :test]},
      {:phoenix, "~> 1.8.16"},
      {:phoenix_ecto, "~> 4.5"},
      {:ecto_sql, "~> 3.13"},
      {:ecto_sqlite3, ">= 0.0.0"},
      {:phoenix_html, "~> 4.1"},
      {:phoenix_live_reload, "~> 1.2", only: :dev},
      {:phoenix_live_view, "~> 1.2.0"},
      {:lazy_html, ">= 0.1.0", only: :test},
      {:esbuild, "~> 0.10", runtime: Mix.env() == :dev},
      {:tailwind, "~> 0.5", runtime: Mix.env() == :dev},
      {:heroicons,
       github: "tailwindlabs/heroicons",
       tag: "v2.2.0",
       sparse: "optimized",
       app: false,
       compile: false,
       depth: 1},
      {:daisyui,
       github: "saadeghi/daisyui",
       tag: "v5.5.20",
       sparse: "packages/bundle",
       app: false,
       compile: false,
       depth: 1},
      {:telemetry_metrics, "~> 1.0"},
      {:telemetry_poller, "~> 1.0"},
      {:jason, "~> 1.2"},
      {:bandit, "~> 1.5"},
      {:mdex, "~> 0.12"},
      {:lumis, "~> 0.10"},
      # One dependency per language the Window colours; a language without one is shown plain.
      # `lumis_wasm_zsh` was skipped at 6.12 MiB under the ~5 MB per-parser guardrail (#168).
      {:lumis_wasm_rust, "~> 0.26"},
      {:lumis_wasm_elixir, "~> 0.26"},
      {:lumis_wasm_heex, "~> 0.26"},
      {:lumis_wasm_typescript, "~> 0.26"},
      {:lumis_wasm_tsx, "~> 0.26"},
      {:lumis_wasm_javascript, "~> 0.26"},
      {:lumis_wasm_python, "~> 0.26"},
      {:lumis_wasm_go, "~> 0.26"},
      {:lumis_wasm_json, "~> 0.26"},
      {:lumis_wasm_toml, "~> 0.26"},
      {:lumis_wasm_yaml, "~> 0.26"},
      {:lumis_wasm_markdown, "~> 0.26"},
      {:lumis_wasm_markdown_inline, "~> 0.26"},
      {:lumis_wasm_bash, "~> 0.26"},
      {:lumis_wasm_html, "~> 0.26"},
      {:lumis_wasm_css, "~> 0.26"},
      {:lumis_wasm_scss, "~> 0.26"},
      {:lumis_wasm_c, "~> 0.26"},
      {:lumis_wasm_cpp, "~> 0.26"},
      {:lumis_wasm_java, "~> 0.26"},
      {:lumis_wasm_ruby, "~> 0.26"},
      {:lumis_wasm_dockerfile, "~> 0.26"},
      {:lumis_wasm_sql, "~> 0.26"},
      {:lumis_wasm_php, "~> 0.26"},
      {:lumis_wasm_kotlin, "~> 0.26"},
      {:lumis_wasm_swift, "~> 0.26"},
      {:lumis_wasm_lua, "~> 0.26"},
      {:lumis_wasm_csharp, "~> 0.26"},
      {:lumis_wasm_make, "~> 0.26"},
      {:lumis_wasm_vue, "~> 0.26"},
      {:lumis_wasm_svelte, "~> 0.26"},
      {:lumis_wasm_astro, "~> 0.26"},
      {:lumis_wasm_xml, "~> 0.26"},
      {:lumis_wasm_graphql, "~> 0.26"},
      {:lumis_wasm_prisma, "~> 0.26"},
      {:lumis_wasm_nix, "~> 0.26"},
      {:lumis_wasm_hcl, "~> 0.26"},
      {:lumis_wasm_terraform, "~> 0.26"},
      {:lumis_wasm_cmake, "~> 0.26"},
      {:lumis_wasm_ini, "~> 0.26"},
      {:lumis_wasm_protobuf, "~> 0.26"},
      {:lumis_wasm_nginx, "~> 0.26"},
      {:lumis_wasm_diff, "~> 0.26"},
      {:lumis_wasm_fish, "~> 0.26"},
      {:lumis_wasm_powershell, "~> 0.26"},
      {:lumis_wasm_just, "~> 0.26"},
      {:lumis_wasm_gitignore, "~> 0.26"},
      {:lumis_wasm_editorconfig, "~> 0.26"}
    ]
  end

  # Aliases are shortcuts or tasks specific to the current project.
  # For example, to install project dependencies and perform other setup tasks, run:
  #
  #     $ mix setup
  #
  # See the documentation for `Mix` for more info on aliases.
  defp aliases do
    [
      setup: ["deps.get", "assets.setup", "assets.build", &configure_git_hooks/1],
      "assets.setup": [
        "tailwind.install --if-missing",
        "esbuild.install --if-missing",
        "mermaid.install --if-missing"
      ],
      "assets.build": [
        "compile",
        "tailwind akshually",
        "mermaid.install --if-missing",
        &copy_mermaid_bundle/1,
        "esbuild akshually"
      ],
      "assets.deploy": [
        "tailwind akshually --minify",
        "mermaid.install --if-missing",
        &copy_mermaid_bundle/1,
        "esbuild akshually --minify",
        "phx.digest"
      ],
      # Fast, static-only gate suitable for a git pre-commit hook.
      precommit: [
        "deps.unlock --check-unused",
        "format --check-formatted",
        "compile --warnings-as-errors",
        "ash.codegen --check",
        "credo --strict"
      ],
      # Full pre-push verification: static checks followed by the ExUnit suite.
      check: [
        "precommit",
        "test --warnings-as-errors"
      ]
    ]
  end

  defp copy_mermaid_bundle(_args) do
    src = Path.join(Path.dirname(Mix.Project.build_path()), "mermaid.min.js")
    dest = Path.expand("priv/static/assets/js/mermaid.min.js")
    File.mkdir_p!(Path.dirname(dest))
    File.cp!(src, dest)
  end

  # Configures git to use the repository's tracked hooks in `.githooks/`.
  # Skips when `git` is unavailable or when not inside a git worktree (such as an exported source archive).
  defp configure_git_hooks(_args) do
    case System.find_executable("git") do
      nil ->
        :ok

      git ->
        case System.cmd(git, ["rev-parse", "--git-dir"], stderr_to_stdout: true) do
          {_, 0} ->
            {_out, 0} = System.cmd(git, ["config", "core.hooksPath", ".githooks"])
            :ok

          _ ->
            :ok
        end
    end
  end
end
