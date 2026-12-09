defmodule Akshually.Reviewing.Changes.EditDraft do
  @moduledoc """
  Lets the human rewrite their own Draft: refused once a Round carries it, once its Session
  ended, or when it says nothing, or proposes code where it can't.
  """

  use Ash.Resource.Change

  alias Akshually.Reviewing.CommentRules
  alias Akshually.Reviewing.Drafts
  alias Akshually.Reviewing.Thread

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.before_action(changeset, fn changeset ->
      comment = changeset.data
      thread = Ash.get!(Thread, comment.thread_id)
      body = Ash.Changeset.get_attribute(changeset, :body)
      suggestion = Ash.Changeset.get_attribute(changeset, :suggestion)

      with :ok <- Drafts.check_editable(comment),
           :ok <- CommentRules.check(Drafts.anchor(thread), body, suggestion) do
        changeset
      else
        {:error, message} -> Ash.Changeset.add_error(changeset, message)
      end
    end)
  end
end
