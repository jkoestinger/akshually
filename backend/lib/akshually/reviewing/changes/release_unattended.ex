defmodule Akshually.Reviewing.Changes.ReleaseUnattended do
  @moduledoc """
  A Pull Request's Session that ends with no agent in it has nobody to tell its outcome to:
  it counts as acknowledged at once, so it leaves the list and a later agent's `review --pr`
  on the Pull Request starts a Session of its own instead of being told how this one ended.
  """

  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, _context) do
    case changeset.data do
      %{source: :pull_request, agent: nil} ->
        Ash.Changeset.force_change_attribute(changeset, :acknowledged_at, DateTime.utc_now())

      _attended ->
        changeset
    end
  end
end
