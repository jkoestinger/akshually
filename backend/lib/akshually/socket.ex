defmodule Akshually.Socket do
  @moduledoc """
  The local channel the `akshually` CLI reaches the app through (ADR 0002): a unix socket
  speaking line-delimited JSON, one request per connection, each answered by one reply
  (possibly after a long wait).

  ```jsonc
  {"v":3,"op":"review","cwd":"/abs/repo"}   // client -> app
  {"v":3,"ok":{"outcome":"approved"}}       // app -> client
  {"v":3,"err":{"code":"version","message":"..."}}
  ```

  This supervisor owns the listener (`Akshually.Socket.Listener`), the processes that
  serve each connection (`Akshually.Socket.Connection`) and the registry that tells which
  Sessions have a `review` call waiting.

  Options: `:runtime_dir` (required), the directory the socket file is in.
  """

  use Supervisor

  use Boundary,
    top_level?: true,
    deps: [
      Akshually.PubSub,
      Akshually.Reviewing,
      Akshually.RuntimeDir,
      Akshually.Shell,
      Akshually.StateDir,
      Akshually.Updates
    ],
    exports: []

  @typedoc "The protocol's version. Bumped on any incompatible change."
  @type version :: pos_integer()

  @version 3

  @doc "The protocol version this backend speaks."
  @spec version() :: version()
  def version, do: @version

  @doc "The registry of Sessions with a `review` call waiting on them."
  @spec waiters() :: atom()
  def waiters, do: Akshually.Socket.Waiters

  @doc "Starts the socket's supervisor; fails when another backend already serves the socket."
  @spec start_link(keyword()) :: Supervisor.on_start()
  def start_link(opts), do: Supervisor.start_link(__MODULE__, opts)

  @impl Supervisor
  def init(opts) do
    runtime_dir = Keyword.fetch!(opts, :runtime_dir)

    children = [
      {Registry, keys: :unique, name: waiters()},
      {Task.Supervisor, name: Akshually.Socket.Connections},
      {Akshually.Socket.Listener, runtime_dir: runtime_dir}
    ]

    Supervisor.init(children, strategy: :rest_for_one)
  end
end
