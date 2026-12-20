defmodule Akshually.Reviewing.Changes.EndWithoutVerdict do
  @moduledoc """
  The human closes a Session without a Verdict. It ends as Abandoned, and its agent is told to
  stop, except a co-review of local work: nobody's work is dropped there, so it ends as Closed.
  """

  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, _context) do
    ending =
      case changeset.data do
        %{source: :walkthrough} -> :closed
        %{source: :local, agent: :co_reviewer} -> :closed
        _other -> :abandoned
      end

    Ash.Changeset.force_change_attribute(changeset, :ending, ending)
  end
end
