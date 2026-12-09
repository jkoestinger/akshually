defmodule AkshuallyWeb.SessionLive.Messages do
  @moduledoc """
  The words the Session's page shows for something that went wrong, for the pieces of
  `AkshuallyWeb.SessionLive.Show`.
  """

  @doc "An error from the domain (or a message already written) as the text of a flash."
  @spec error(term()) :: String.t()
  def error(message) when is_binary(message), do: message

  def error(%{errors: errors}),
    do: Enum.map_join(errors, "; ", &(Map.get(&1, :message) || Exception.message(&1)))

  def error(error), do: Exception.message(error)
end
