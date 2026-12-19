defmodule Akshually.SocketClient do
  @moduledoc """
  The CLI's end of the socket, for tests: connects to a runtime directory's socket and
  speaks the line-JSON protocol.
  """

  use Boundary, top_level?: true, check: [in: false, out: false]

  alias Akshually.Poll
  alias Akshually.Reviewing

  # Long enough for a reply that is already on its way.
  @reply_timeout 5_000

  @doc "Connects to the socket in `runtime_dir`."
  @spec connect(Path.t()) :: :gen_tcp.socket()
  def connect(runtime_dir) do
    {:ok, socket} = try_connect(runtime_dir)
    socket
  end

  @doc "Connects to the socket in `runtime_dir`, or says why it can't."
  @spec try_connect(Path.t()) :: {:ok, :gen_tcp.socket()} | {:error, term()}
  def try_connect(runtime_dir) do
    path = String.to_charlist(Akshually.RuntimeDir.socket_path(runtime_dir))
    :gen_tcp.connect({:local, path}, 0, [:binary, active: false, packet: :line])
  end

  @doc "Sends `map` as one line of JSON."
  @spec send_line(:gen_tcp.socket(), map()) :: :ok | {:error, term()}
  def send_line(socket, map), do: :gen_tcp.send(socket, [Jason.encode!(map), "\n"])

  @doc "Reads one reply line, decoded."
  @spec read(:gen_tcp.socket(), timeout()) :: map()
  def read(socket, timeout \\ @reply_timeout) do
    {:ok, line} = :gen_tcp.recv(socket, 0, timeout)
    Jason.decode!(line)
  end

  @doc "Makes one request on a connection of its own and returns its reply."
  @spec call(Path.t(), map()) :: map()
  def call(runtime_dir, request) do
    socket = connect(runtime_dir)
    :ok = send_line(socket, request)
    reply = read(socket)
    :gen_tcp.close(socket)
    reply
  end

  @doc "Sends a `review` call for the repository `repo` and returns the connection it waits on."
  @spec review(Path.t(), Path.t()) :: :gen_tcp.socket()
  def review(runtime_dir, repo) do
    socket = connect(runtime_dir)
    :ok = send_line(socket, %{v: Akshually.Socket.version(), op: "review", cwd: repo})
    socket
  end

  @doc "Waits for the first Session a `review` call opens, and returns it (for `repo`, when given)."
  @spec await_session(Path.t() | nil) :: Reviewing.Session.t()
  def await_session(repo \\ nil) do
    session =
      Poll.until("the review call to open a Session", fn ->
        List.first(Reviewing.list_sessions!())
      end)

    if repo && session.repo != repo,
      do: ExUnit.Assertions.flunk("the Session is on #{session.repo}, not #{repo}")

    session
  end
end
