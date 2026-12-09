defmodule AkshuallyWeb.LiveSocket do
  @moduledoc """
  The LiveView socket, which only the Window's session may connect (`AkshuallyWeb.WindowToken`).

  Phoenix answers a socket handshake before the endpoint's plugs run, so the pages' guard
  doesn't see it; this connect check does.
  """

  use Phoenix.LiveView.Socket

  alias AkshuallyWeb.WindowToken

  @doc "Lets only the Window, which carries the token's session, open the socket."
  @spec connect(map(), Phoenix.Socket.t(), map()) ::
          {:ok, Phoenix.Socket.t()} | {:error, :unauthorized}
  def connect(_params, socket, connect_info) do
    if WindowToken.authorized_session?(connect_info[:session]),
      do: {:ok, socket},
      else: {:error, :unauthorized}
  end
end
