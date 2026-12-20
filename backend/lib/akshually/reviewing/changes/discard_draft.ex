defmodule Akshually.Reviewing.Changes.DiscardDraft do
  @moduledoc """
  Lets the human discard their own Draft, or a co-Reviewer's. The Draft that opens a Thread
  takes the Thread along, with whatever Drafts follow it (a question on the co-Reviewer's
  Draft, say); a Draft reply leaves the Thread as it was.
  """

  use Ash.Resource.Change

  alias Akshually.Reviewing.ConversationRules
  alias Akshually.Reviewing.Thread

  @impl true
  def change(changeset, _opts, _context) do
    changeset
    |> Ash.Changeset.before_action(fn changeset ->
      case ConversationRules.check_editable(changeset.data) do
        :ok -> changeset
        {:error, message} -> Ash.Changeset.add_error(changeset, message)
      end
    end)
    |> Ash.Changeset.after_action(fn _changeset, comment ->
      with :ok <- remove_thread_it_opened(comment), do: {:ok, comment}
    end)
  end

  defp remove_thread_it_opened(comment) do
    thread = Ash.get!(Thread, comment.thread_id, load: :comments)
    opened? = Enum.all?(thread.comments, &(&1.inserted_at >= comment.inserted_at))

    # A Forge Thread asked to be Resolved or reopened stays for Publish to do that.
    if opened? and thread.forge_resolution == nil do
      with :ok <- destroy_all(thread.comments), do: Ash.destroy(thread, action: :discard)
    else
      :ok
    end
  end

  defp destroy_all(comments) do
    Enum.reduce_while(comments, :ok, fn comment, :ok ->
      case Ash.destroy(comment, action: :remove) do
        :ok -> {:cont, :ok}
        {:error, error} -> {:halt, {:error, error}}
      end
    end)
  end
end
