defmodule Akshually.Reviewing.Changes.EditDraft do
  @moduledoc """
  Lets the human rewrite their own Draft: refused once a Round carries it, once its Session
  ended, or when it says nothing, or proposes code where it can't.
  """

  use Ash.Resource.Change

  alias Akshually.Reviewing.Anchor
  alias Akshually.Reviewing.CommentRules
  alias Akshually.Reviewing.Drafts
  alias Akshually.Reviewing.Thread

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.before_action(changeset, fn changeset ->
      comment = changeset.data
      thread = Ash.get!(Thread, comment.thread_id, load: :comments)
      body = Ash.Changeset.get_attribute(changeset, :body)
      suggestion = Ash.Changeset.get_attribute(changeset, :suggestion)

      with :ok <- Drafts.check_editable(comment),
           :ok <- CommentRules.check(anchor_of(thread, comment), body, suggestion) do
        changeset
      else
        {:error, message} -> Ash.Changeset.add_error(changeset, message)
      end
    end)
  end

  # The Comment that opens a Thread is written against its lines. A reply answers in the
  # Thread, not on its lines: it takes no suggestion. Every local Comment in a Forge's Thread
  # is a reply, because the Forge already holds the Comment that opened it.
  defp anchor_of(%Thread{forge_id: nil, comments: [%{id: id} | _]} = thread, %{id: id}),
    do: Anchor.of(thread)

  defp anchor_of(_thread, _reply), do: %{kind: :review}
end
