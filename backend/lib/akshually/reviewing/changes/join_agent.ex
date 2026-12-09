defmodule Akshually.Reviewing.Changes.JoinAgent do
  @moduledoc "An agent joins a Session in a role, unless another agent is in it in another."

  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, _context) do
    role = Ash.Changeset.get_argument(changeset, :role)

    case changeset.data.agent do
      nil -> Ash.Changeset.force_change_attribute(changeset, :agent, role)
      ^role -> changeset
      other -> Ash.Changeset.add_error(changeset, "another agent is in this Session as #{other}")
    end
  end
end
