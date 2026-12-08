defmodule Akshually.Application do
  @moduledoc false

  use Application

  alias Akshually.{InstallSecret, StateDir}

  @impl true
  def start(_type, _args) do
    # The secret is written into the directory before storage starts, so it must exist now.
    state_dir = StateDir.ensure!(StateDir.path())
    secret = InstallSecret.fetch!(state_dir)

    # Ash reads this when it signs keyset cursors; it is derived from the install's secret
    # at start, so it is neither in the source nor in the environment.
    Application.put_env(
      :ash,
      :keyset_signing_secret,
      InstallSecret.derive(secret, "ash keyset signing")
    )

    children = [
      AkshuallyWeb.Telemetry,
      {Phoenix.PubSub, name: Akshually.PubSub},
      # Migrates the database before the endpoint, which comes after it, serves anything.
      {Akshually.Storage, state_dir: state_dir},
      # Runtime options for the endpoint go here, not in `init/2`, which Phoenix deprecates.
      {AkshuallyWeb.Endpoint, secret_key_base: secret}
    ]

    Supervisor.start_link(children, strategy: :one_for_one, name: Akshually.Supervisor)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    AkshuallyWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
