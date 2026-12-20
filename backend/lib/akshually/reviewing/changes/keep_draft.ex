defmodule Akshually.Reviewing.Changes.KeepDraft do
  @moduledoc """
  The human takes over a co-Reviewer's Draft: it becomes their own, as if they had written it
  (and it is Published with the rest). Used by `keep`, which refuses anything else, and by
  `edit`, since the human then wrote what the Draft says.
  """

  use Ash.Resource.Change

  alias Akshually.Reviewing.ConversationRules

  @impl true
  def change(changeset, opts, _context) do
    Ash.Changeset.before_action(changeset, fn changeset ->
      comment = changeset.data

      cond do
        ConversationRules.agent_draft?(comment) -> take_over(changeset, comment)
        Keyword.get(opts, :only_agent_drafts?, false) -> refuse(changeset)
        true -> changeset
      end
    end)
  end

  defp take_over(changeset, comment) do
    case ConversationRules.check_open(comment.session_id) do
      :ok ->
        changeset
        |> Ash.Changeset.force_change_attribute(:author, :human)
        |> Ash.Changeset.force_change_attribute(:proposed, false)

      {:error, message} ->
        Ash.Changeset.add_error(changeset, message)
    end
  end

  defp refuse(changeset),
    do: Ash.Changeset.add_error(changeset, "only a Draft of the agent's can be kept")
end
