defmodule AkshuallyWeb.SessionLive.Threads do
  @moduledoc """
  The Session and its Threads as the page holds them, for `AkshuallyWeb.SessionLive.Show` and
  the pieces that change them.
  """

  import Phoenix.Component, only: [assign: 3]

  alias Akshually.Reviewing
  alias AkshuallyWeb.SessionLive.Reloading

  @doc """
  Reads the Threads of `session` again and holds both. The replies in Threads already on the
  Forge are held apart from the Threads: they are shown inside those.
  """
  @spec load(Phoenix.LiveView.Socket.t(), Reviewing.Session.t()) :: Phoenix.LiveView.Socket.t()
  def load(socket, session) do
    {replies, threads} = Enum.split_with(Reviewing.threads(session), & &1.forge_id)

    socket
    |> assign(:session, session)
    |> assign(:threads, threads)
    |> assign(:replies, replies)
    |> Reloading.settle()
  end
end
