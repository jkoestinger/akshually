defmodule Akshually.Reviewing.Changes.ReplyInForgeThread do
  @moduledoc """
  The first reply Draft in a Thread already on the Forge: opens the Session's Thread for the
  replies in it, anchored where the Forge's is and numbered within the Session, and writes
  the Draft in it, in the same transaction.
  """

  use Ash.Resource.Change

  alias Akshually.Reviewing.Comment
  alias Akshually.Reviewing.ConversationRules
  alias Akshually.Reviewing.Session

  @impl true
  def change(changeset, _opts, _context) do
    changeset
    |> Ash.Changeset.before_action(&open/1)
    |> Ash.Changeset.after_action(&write_comment/2)
  end

  defp open(changeset) do
    %{session_id: session_id, remote: remote} = changeset.arguments
    body = Map.get(changeset.arguments, :body)
    suggestion = Map.get(changeset.arguments, :suggestion)
    session = Ash.get!(Session, session_id)

    cond do
      session.ending != nil ->
        Ash.Changeset.add_error(changeset, "this Session has ended")

      session.source != :pull_request ->
        Ash.Changeset.add_error(changeset, "only a Pull Request has Threads on a Forge")

      # Only marking the Thread Resolved or reopened: there is no reply.
      is_nil(body) ->
        place(changeset, session, remote)

      true ->
        case ConversationRules.check_comment(%{kind: :review}, body, suggestion) do
          :ok -> place(changeset, session, remote)
          {:error, message} -> Ash.Changeset.add_error(changeset, message)
        end
    end
  end

  # Anchored where the Forge's Thread is, with the code it was written against, and numbered.
  defp place(changeset, session, remote) do
    session = Ash.update!(session, %{}, action: :count_thread)

    changeset
    |> Ash.Changeset.force_change_attribute(:session_id, session.id)
    |> Ash.Changeset.force_change_attribute(:number, session.threads_opened)
    |> Ash.Changeset.force_change_attribute(:forge_id, remote.id)
    |> Ash.Changeset.force_change_attribute(:forge_resolution, changeset.arguments[:resolution])
    |> Ash.Changeset.force_change_attribute(:kind, remote.kind)
    |> Ash.Changeset.force_change_attribute(:path, remote.path)
    |> Ash.Changeset.force_change_attribute(:side, remote.side)
    |> Ash.Changeset.force_change_attribute(:start_line, remote.start_line)
    |> Ash.Changeset.force_change_attribute(:end_line, remote.end_line)
    |> Ash.Changeset.force_change_attribute(:excerpt, remote.diff_hunk)
  end

  defp write_comment(%{arguments: arguments} = changeset, thread) do
    if Map.get(arguments, :body) == nil, do: {:ok, thread}, else: write_reply(changeset, thread)
  end

  defp write_reply(changeset, thread) do
    params = %{
      thread_id: thread.id,
      session_id: thread.session_id,
      author: :human,
      body: changeset.arguments.body
    }

    case Ash.create(Comment, params, action: :write) do
      {:ok, _comment} -> {:ok, thread}
      {:error, error} -> {:error, error}
    end
  end
end
