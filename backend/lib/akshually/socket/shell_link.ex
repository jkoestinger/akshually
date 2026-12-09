defmodule Akshually.Socket.ShellLink do
  @moduledoc """
  The shell's connection to the backend (ADR 0005): the `shell` op attaches it, and the
  connection then stays open for the backend to write one line per request of the shell
  (`Akshually.Shell`), each `{"v":<`Akshually.Socket.version/0`>,"event":"notify" | "install" | "restart" | "show", ...}`.

  When `AKSHUALLY_TOKEN` is set (the shell sets it for its backend), the `shell` request must
  carry it as `"token"`: only the shell that launched this backend may drive it.
  """

  alias Akshually.Shell
  alias Akshually.Socket
  alias Akshually.Updates

  @doc "Serves the `shell` op on `socket`; returns when the shell hangs up."
  @spec serve(map(), :gen_tcp.socket()) :: :ok
  def serve(request, socket) do
    with :ok <- check_token(request["token"]),
         :ok <- Shell.attach(self()) do
      write(socket, %{v: Socket.version(), ok: %{}})
      :ok = :inet.setopts(socket, active: :once)
      relay(socket)
    else
      {:error, :forbidden} ->
        write(socket, error(:forbidden, "that is not the shell of this launch"))

      {:error, :busy} ->
        write(socket, error(:busy, "a shell is already attached"))
    end

    :ok
  end

  @doc "Answers what the shell (or `akshually update`) reports about the Update."
  @spec report(map()) :: {:ok, map()} | {:error, atom(), String.t()}
  def report(%{"op" => "update_available", "version" => version}) when is_binary(version),
    do: ok(Updates.available(version))

  def report(%{"op" => "update_installed", "version" => version}) when is_binary(version),
    do: ok(Updates.installed(version))

  def report(%{"op" => "update_failed", "message" => message}) when is_binary(message),
    do: ok(Updates.failed(message))

  def report(%{"op" => op}),
    do: {:error, :bad_request, "`#{op}` needs a `version` (`update_failed`: a `message`)"}

  defp ok(:ok), do: {:ok, %{}}

  defp relay(socket) do
    receive do
      {:shell_request, request} ->
        write(socket, Map.put(request, :v, Socket.version()))
        relay(socket)

      # The shell has nothing to say on this connection.
      {:tcp, ^socket, _data} ->
        :ok = :inet.setopts(socket, active: :once)
        relay(socket)

      {:tcp_closed, ^socket} ->
        :ok

      {:tcp_error, ^socket, _reason} ->
        :ok
    end
  end

  defp check_token(presented) do
    case System.get_env("AKSHUALLY_TOKEN") do
      nil -> :ok
      token when token == presented -> :ok
      _other -> {:error, :forbidden}
    end
  end

  defp error(code, message), do: %{v: Socket.version(), err: %{code: code, message: message}}

  defp write(socket, map), do: :gen_tcp.send(socket, [Jason.encode_to_iodata!(map), "\n"])
end
