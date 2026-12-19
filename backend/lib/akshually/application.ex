defmodule Akshually.Application do
  @moduledoc false

  use Application

  use Boundary,
    top_level?: true,
    deps: [
      Akshually.InstallSecret,
      Akshually.Notifications,
      Akshually.PubSub,
      Akshually.PullRequestWatch,
      Akshually.RuntimeDir,
      Akshually.Shell,
      Akshually.Socket,
      Akshually.StateDir,
      Akshually.StateLock,
      Akshually.StdinWatch,
      Akshually.Storage,
      Akshually.Updates,
      Akshually.WindowState,
      AkshuallyWeb
    ],
    exports: []

  alias Akshually.{InstallSecret, StateDir, StateLock}

  @impl true
  def start(_type, _args) do
    # The secret is written into the directory before storage starts, so it must exist now.
    state_dir = StateDir.ensure!(StateDir.path())

    # Before anything touches the database: a second backend on this state directory, even
    # with another runtime directory, must not migrate or write it.
    with :ok <- StateLock.acquire(state_dir) do
      start_children(state_dir)
    end
  end

  @impl true
  def stop(_state), do: StateLock.release(StateDir.path())

  defp start_children(state_dir) do
    secret = InstallSecret.fetch!(state_dir)

    # Ash reads this when it signs keyset cursors; it is derived from the install's secret
    # at start, so it is neither in the source nor in the environment.
    Application.put_env(
      :ash,
      :keyset_signing_secret,
      InstallSecret.derive(secret, "ash keyset signing")
    )

    children =
      [
        AkshuallyWeb.Telemetry,
        {Phoenix.PubSub, name: Akshually.PubSub},
        # Migrates the database before the endpoint, which comes after it, serves anything.
        {Akshually.Storage, state_dir: state_dir}
      ] ++
        socket_children() ++
        stdin_children() ++
        watch_children() ++
        [
          Akshually.Shell,
          {Akshually.Updates, waiters: Akshually.Socket.waiters()},
          Akshually.WindowState,
          Akshually.Notifications,
          # Runtime options for the endpoint go here, not in `init/2`, which Phoenix deprecates.
          {AkshuallyWeb.Endpoint, secret_key_base: secret}
        ]

    Supervisor.start_link(children, strategy: :one_for_one, name: Akshually.Supervisor)
  end

  # Before the endpoint: a second backend on the same socket must fail before it binds a port.
  # Tests serve their own socket on a temp path, and the app's runs only when asked to.
  defp socket_children do
    if Application.get_env(:akshually, :serve_socket, true),
      do: [{Akshually.Socket, runtime_dir: Akshually.RuntimeDir.path()}],
      else: []
  end

  # Every open Pull Request is looked at on its Forge, whichever one the Window shows. Tests
  # start their own, so a Pull Request they open is not asked about behind their back.
  defp watch_children do
    if Application.get_env(:akshually, :watch_pull_requests, true),
      do: [Akshually.PullRequestWatch],
      else: []
  end

  # The shell's stdin pipe ends the backend with it (see `Akshually.StdinWatch`).
  defp stdin_children do
    if Akshually.StdinWatch.enabled?(), do: [Akshually.StdinWatch], else: []
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    AkshuallyWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
