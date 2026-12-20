defmodule Akshually.Reviewing.Changes.AppendForgeReply do
  @moduledoc """
  Validates adding another reply Draft to a Thread already on the Forge: the Thread must
  belong to the Forge and to the given Session, the Session must still be open, and the
  reply must be a valid Comment (non-empty and carrying no suggestion).
  """

  use Ash.Resource.Change

  alias Akshually.Reviewing.ConversationRules
  alias Akshually.Reviewing.Thread

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.before_action(changeset, fn changeset ->
      thread = Ash.get!(Thread, Ash.Changeset.get_attribute(changeset, :thread_id))
      session_id = Ash.Changeset.get_attribute(changeset, :session_id)
      body = Ash.Changeset.get_attribute(changeset, :body)
      suggestion = Map.get(changeset.arguments, :suggestion)

      with :ok <- check_forge_thread(thread),
           :ok <- check_same_session(thread, session_id),
           :ok <- ConversationRules.check_open(thread.session_id),
           :ok <- ConversationRules.check_comment(%{kind: :review}, body, suggestion) do
        changeset
      else
        {:error, message} -> Ash.Changeset.add_error(changeset, message)
      end
    end)
  end

  defp check_forge_thread(%Thread{forge_id: forge_id}) when is_binary(forge_id), do: :ok
  defp check_forge_thread(%Thread{}), do: {:error, "this Thread isn't on a Forge"}

  defp check_same_session(%Thread{session_id: session_id}, session_id), do: :ok

  defp check_same_session(%Thread{}, _other),
    do: {:error, "this Thread belongs to another Session"}
end
