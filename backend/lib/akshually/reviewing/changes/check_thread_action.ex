defmodule Akshually.Reviewing.Changes.CheckThreadAction do
  @moduledoc """
  Refuses a change of a Thread that the rules don't offer the party (`Akshually.Reviewing.ConversationRules`).
  The party is the action's `by` argument, or the human when it has none.
  """

  use Ash.Resource.Change

  alias Akshually.Reviewing.ConversationRules

  @impl true
  def change(changeset, opts, _context) do
    Ash.Changeset.before_action(changeset, fn changeset ->
      party = Ash.Changeset.get_argument(changeset, :by) || :human

      case ConversationRules.check_thread(changeset.data, party, Keyword.fetch!(opts, :action)) do
        :ok -> changeset
        {:error, message} -> Ash.Changeset.add_error(changeset, message)
      end
    end)
  end
end
