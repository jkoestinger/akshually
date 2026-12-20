defmodule Akshually.Reviewing.Changes.EnsureAuthorAgent do
  @moduledoc "Sets `agent` to `:author` when a Session has no agent yet."

  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, _context) do
    if is_nil(changeset.data.agent) do
      Ash.Changeset.force_change_attribute(changeset, :agent, :author)
    else
      changeset
    end
  end
end
