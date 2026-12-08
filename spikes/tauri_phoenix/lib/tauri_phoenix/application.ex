defmodule TauriPhoenix.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children = [
      ExTauri.ShutdownManager,
      TauriPhoenixWeb.Telemetry,
      {DNSCluster, query: Application.get_env(:tauri_phoenix, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: TauriPhoenix.PubSub},
      TauriPhoenix.LiveValue,
      # Start a worker by calling: TauriPhoenix.Worker.start_link(arg)
      # {TauriPhoenix.Worker, arg},
      # Start to serve requests, typically the last entry
      TauriPhoenixWeb.Endpoint
    ]

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: TauriPhoenix.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    TauriPhoenixWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
