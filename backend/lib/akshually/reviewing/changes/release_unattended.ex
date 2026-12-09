defmodule Akshually.Reviewing.Changes.ReleaseUnattended do
  @moduledoc """
  An ended Pull Request Session that no agent was in has nobody to tell its outcome to, so a
  later agent's call on the Pull Request must not be told how it ended: it is acknowledged,
  and the call starts a Session of its own. A Session an agent was in is never released
  this way.
  """

  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, _context) do
    case changeset.data do
      %{source: :pull_request, agent: nil} ->
        Ash.Changeset.force_change_attribute(changeset, :acknowledged_at, DateTime.utc_now())

      _attended ->
        Ash.Changeset.add_error(changeset, "an agent is still to be told how this Session ended")
    end
  end
end
