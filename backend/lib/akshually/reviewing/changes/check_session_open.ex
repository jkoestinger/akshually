defmodule Akshually.Reviewing.Changes.CheckSessionOpen do
  @moduledoc """
  Refuses a change on a resource whose Session has ended
  (`Akshually.Reviewing.ConversationRules.check_open/1`).
  """

  use Ash.Resource.Change

  alias Akshually.Reviewing.ConversationRules

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.before_action(changeset, fn changeset ->
      case ConversationRules.check_open(changeset.data.session_id) do
        :ok -> changeset
        {:error, message} -> Ash.Changeset.add_error(changeset, message)
      end
    end)
  end
end
