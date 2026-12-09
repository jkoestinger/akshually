defmodule Akshually.MockForgeServer do
  @moduledoc """
  A local HTTP server standing in for a Forge's API, for testing an adapter's own HTTP
  and mapping (the adapter is given its URL as `api_base`). Nothing leaves the machine.

  A test says what each request is answered with, by method and path (the query is kept
  apart and recorded), and reads back the requests the adapter made.
  """

  @behaviour Plug

  import Plug.Conn

  @typedoc "`{status, headers, body}`; a map or list body is sent as JSON."
  @type answer :: {pos_integer(), [{String.t(), String.t()}], term()}

  @doc """
  Starts the server, answering `routes`: a map from `{method, path}` to an answer, or to a
  function that is given the request and returns one.
  """
  @spec start!(map()) :: %{url: String.t(), agent: pid()}
  def start!(routes \\ %{}) do
    {:ok, agent} = Agent.start_link(fn -> %{routes: routes, requests: []} end)

    {:ok, server} =
      Bandit.start_link(plug: {__MODULE__, agent}, port: 0, ip: :loopback, startup_log: false)

    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)
    ExUnit.Callbacks.on_exit(fn -> stop(server, agent) end)
    %{url: "http://127.0.0.1:#{port}", agent: agent}
  end

  defp stop(server, agent) do
    for pid <- [server, agent], Process.alive?(pid), do: Process.exit(pid, :normal)
  end

  @doc "Answers `method` `path` with `answer` from now on."
  @spec route(%{agent: pid()}, String.t(), String.t(), answer() | (map() -> answer())) :: :ok
  def route(%{agent: agent}, method, path, answer),
    do: Agent.update(agent, &put_in(&1.routes[{method, path}], answer))

  @doc "The requests received, oldest first, as `%{method:, path:, query:, headers:, body:}`."
  @spec requests(%{agent: pid()}) :: [map()]
  def requests(%{agent: agent}), do: Agent.get(agent, &Enum.reverse(&1.requests))

  @impl Plug
  def init(agent), do: agent

  @impl Plug
  def call(conn, agent) do
    {:ok, body, conn} = read_body(conn)

    request = %{
      method: conn.method,
      path: conn.request_path,
      query: conn.query_string,
      headers: Map.new(conn.req_headers),
      body: body
    }

    answer =
      Agent.get_and_update(agent, fn state ->
        {Map.get(state.routes, {conn.method, conn.request_path}),
         %{state | requests: [request | state.requests]}}
      end)

    {status, headers, payload} =
      case answer do
        nil -> {404, [], %{"message" => "Not Found"}}
        fun when is_function(fun, 1) -> fun.(request)
        answer -> answer
      end

    conn =
      Enum.reduce(headers, conn, fn {name, value}, conn -> put_resp_header(conn, name, value) end)

    case payload do
      raw when is_binary(raw) ->
        send_resp(conn, status, raw)

      json ->
        conn
        |> put_resp_content_type("application/json")
        |> send_resp(status, Jason.encode!(json))
    end
  end
end
