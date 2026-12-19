defmodule AkshuallyWeb.SessionLive.Conversing do
  @moduledoc """
  What the human does in a Thread of the Session's page, beside starting one: reply, mark
  it Resolved, reopen it, and take the Turn back from the agent. Each takes the page's
  socket and returns it; the Window follows the change through the Session's broadcast.
  """

  import Phoenix.LiveView, only: [put_flash: 3]

  alias Akshually.Reviewing
  alias AkshuallyWeb.SessionLive.Reloading

  @doc "The human replies in the Thread `id`, a Draft that goes with the next Round."
  @spec reply(Phoenix.LiveView.Socket.t(), String.t(), String.t()) :: Phoenix.LiveView.Socket.t()
  def reply(socket, id, body) do
    {body, suggestion} = Reviewing.read_suggestion(body)
    act(socket, id, &Reviewing.reply_in_thread(&1, body, suggestion))
  end

  @doc "The human marks the Thread `id` Resolved."
  @spec resolve(Phoenix.LiveView.Socket.t(), String.t()) :: Phoenix.LiveView.Socket.t()
  def resolve(socket, id), do: act(socket, id, &Reviewing.resolve_thread/1)

  @doc "The human reopens the Thread `id`."
  @spec reopen(Phoenix.LiveView.Socket.t(), String.t()) :: Phoenix.LiveView.Socket.t()
  def reopen(socket, id), do: act(socket, id, &Reviewing.reopen_thread/1)

  @doc "The human takes the Turn back from the agent."
  @spec take_turn_back(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def take_turn_back(socket) do
    case Reviewing.take_turn_back(socket.assigns.session) do
      {:ok, _session} -> Reloading.rewound(socket)
      {:error, error} -> put_flash(socket, :error, message(error))
    end
  end

  # A Thread the page still shows may be gone: the id comes from the browser.
  defp act(socket, id, action) do
    with {:ok, thread} <- Reviewing.get_thread(id),
         {:ok, _changed} <- action.(thread) do
      socket
    else
      {:error, %Ash.Error.Invalid{errors: [%Ash.Error.Query.NotFound{}]}} ->
        put_flash(socket, :error, "that Thread is no longer there")

      {:error, error} ->
        put_flash(socket, :error, message(error))
    end
  end

  defp message(%{errors: errors}),
    do: Enum.map_join(errors, "; ", &(Map.get(&1, :message) || Exception.message(&1)))

  defp message(error), do: Exception.message(error)
end
