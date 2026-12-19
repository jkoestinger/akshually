defmodule Akshually.Storage do
  @moduledoc """
  The SQLite database in the state directory, migrated and ready.

  A supervisor that opens the repo on a single connection (SQLite has one writer, and
  Ash's write transactions rely on it) and then migrates, before anything after it in the
  supervision tree starts. The migration runs inside the release, with no mix, so it is
  done here and not by a mix task.
  """

  use Supervisor

  use Boundary,
    top_level?: true,
    deps: [
      Akshually.Repo,
      Akshually.StateDir
    ],
    exports: []

  alias Akshually.Repo

  @database_file "akshually.db"

  @doc "The database file inside `state_dir`."
  @spec database_path(Path.t()) :: Path.t()
  def database_path(state_dir), do: Path.join(state_dir, @database_file)

  @doc """
  Starts the storage for `state_dir`, creating the directory and the database when
  missing. This is the one place that decides where the database is and that it runs on a
  single connection (`pool_size: 1`).

  Options: `:state_dir` (required), `:name` (the repo's name, `Akshually.Repo` by default;
  tests use another so that two can run), `:repo_opts` (more repo options).
  Fails to start when a migration fails, so nothing serves on a half-migrated database.
  """
  @spec start_link(keyword()) :: Supervisor.on_start()
  def start_link(opts), do: Supervisor.start_link(__MODULE__, opts)

  @impl Supervisor
  def init(opts) do
    state_dir = Keyword.fetch!(opts, :state_dir)
    name = Keyword.get(opts, :name, Repo)

    repo_opts =
      Keyword.merge(
        [database: database_path(state_dir), pool_size: 1, name: name],
        Keyword.get(opts, :repo_opts, [])
      )

    # Idempotent. `Akshually.Application` ensures the directory for the install secret too;
    # each is usable on its own (the tests start this one alone).
    Akshually.StateDir.ensure!(state_dir)

    children = [
      {Repo, repo_opts},
      %{id: :migrate, start: {__MODULE__, :migrate, [name]}, restart: :temporary}
    ]

    Supervisor.init(children, strategy: :rest_for_one)
  end

  @doc """
  Migrates the database through the repo started as `repo_name`, then returns `:ignore`.

  Public only because the supervisor calls it as the migration child's start function.
  Raises when a migration fails, which fails the start.
  """
  @spec migrate(atom()) :: :ignore
  def migrate(repo_name) do
    Ecto.Migrator.run(Repo, :up, all: true, dynamic_repo: repo_name)
    :ignore
  end
end
