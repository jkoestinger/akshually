defmodule Akshually.Reviewing.Changes.Reply do
  @moduledoc """
  Writes a reply in a Thread: the party must be offered a reply there, and it must say
  something. Only `Akshually.Reviewing` calls it, with the Session the Thread is in.
  """

  use Ash.Resource.Change

  alias Akshually.Reviewing.CommentRules
  alias Akshually.Reviewing.Thread
  alias Akshually.Reviewing.ThreadRules

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.before_action(changeset, fn changeset ->
      thread = Ash.get!(Thread, Ash.Changeset.get_attribute(changeset, :thread_id))
      author = Ash.Changeset.get_attribute(changeset, :author)
      body = Ash.Changeset.get_attribute(changeset, :body)
      suggestion = Map.get(changeset.arguments, :suggestion)

      with :ok <- CommentRules.check(%{kind: :review}, body, suggestion),
           :ok <- ThreadRules.check(thread, author, :reply) do
        changeset
      else
        {:error, message} -> Ash.Changeset.add_error(changeset, message)
      end
    end)
  end
end
