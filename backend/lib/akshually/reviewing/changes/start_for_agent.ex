defmodule Akshually.Reviewing.Changes.StartForAgent do
  @moduledoc """
  A Session an agent opens has the agent in its role, and starts in the agent's Turn, so the
  human isn't asked before the agent calls `review`.
  """

  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, _context) do
    case Ash.Changeset.get_argument(changeset, :agent) do
      nil ->
        changeset

      role ->
        changeset
        |> Ash.Changeset.force_change_attribute(:agent, role)
        |> Ash.Changeset.force_change_attribute(:turn, :agent)
    end
  end
end
