defmodule Akshually.Reviewing.Changes.DiscardDraft do
  @moduledoc "Lets the human discard their own Draft; the one that opened a Thread takes the Thread along."

  use Ash.Resource.Change

  alias Akshually.Reviewing.Drafts
  alias Akshually.Reviewing.Thread

  @impl true
  def change(changeset, _opts, _context) do
    changeset
    |> Ash.Changeset.before_action(fn changeset ->
      case Drafts.check_editable(changeset.data) do
        :ok -> changeset
        {:error, message} -> Ash.Changeset.add_error(changeset, message)
      end
    end)
    |> Ash.Changeset.after_action(fn _changeset, comment ->
      with :ok <- remove_empty_thread(comment.thread_id), do: {:ok, comment}
    end)
  end

  defp remove_empty_thread(thread_id) do
    thread = Ash.get!(Thread, thread_id, load: :comments)
    if thread.comments == [], do: Ash.destroy(thread, action: :discard), else: :ok
  end
end
