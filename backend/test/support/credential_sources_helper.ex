defmodule Akshually.CredentialSourcesHelper do
  @moduledoc """
  Overrides `:credential_sources` for a test with a fake Forge CLI executable and restores the
  previous setting when the test finishes.
  """

  import ExUnit.Callbacks, only: [on_exit: 1]

  @doc """
  Creates an executable `cli` (`:gh` or `:glab`) in `dir` that exits 1, points
  `:credential_sources` at it with an empty environment, and restores the previous config on exit.
  """
  @spec put_unauthenticated_cli!(Path.t(), :gh | :glab) :: :ok
  def put_unauthenticated_cli!(dir, cli) when cli in [:gh, :glab] do
    path = Path.join(dir, Atom.to_string(cli))
    File.write!(path, "#!/bin/sh\nexit 1\n")
    File.chmod!(path, 0o755)
    previous = Application.get_env(:akshually, :credential_sources)

    sources =
      %{
        gh: "/nonexistent/gh",
        glab: "/nonexistent/glab",
        env: %{},
        config: "/nonexistent/config.toml"
      }
      |> Map.put(cli, path)

    Application.put_env(:akshually, :credential_sources, sources)
    on_exit(fn -> Application.put_env(:akshually, :credential_sources, previous) end)
    :ok
  end
end
