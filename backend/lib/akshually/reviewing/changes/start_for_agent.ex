defmodule Akshually.Reviewing.Changes.StartForAgent do
  @moduledoc """
  A Session an agent opens has the agent in its role. A co-Reviewer's starts in the agent's Turn,
  so the human isn't asked before the agent calls `review`; an Author's `review` call asks at once.
  """

  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, _context) do
    case {Ash.Changeset.get_argument(changeset, :agent),
          Ash.Changeset.get_argument(changeset, :turn)} do
      {nil, :agent} ->
        Ash.Changeset.force_change_attribute(changeset, :turn, :agent)

      {nil, _turn} ->
        changeset

      {:author, _turn} ->
        Ash.Changeset.force_change_attribute(changeset, :agent, :author)

      {:co_reviewer, _turn} ->
        changeset
        |> Ash.Changeset.force_change_attribute(:agent, :co_reviewer)
        |> Ash.Changeset.force_change_attribute(:turn, :agent)
    end
  end
end
