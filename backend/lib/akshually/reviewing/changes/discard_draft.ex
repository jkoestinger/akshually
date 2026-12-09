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
      thread = Ash.get!(Thread, comment.thread_id, load: :comments)

      case thread.comments do
        [] -> with :ok <- Ash.destroy(thread), do: {:ok, comment}
        _replies -> {:ok, comment}
      end
    end)
  end
end
