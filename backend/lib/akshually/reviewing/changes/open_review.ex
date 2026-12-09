defmodule Akshually.Reviewing.Changes.OpenReview do
  @moduledoc """
  Gives a newly opened Session its Review, in the same transaction, with the options the
  `review` call asked for (see `Akshually.Reviewing.Review`).
  """

  use Ash.Resource.Change

  alias Akshually.Reviewing.Changes
  alias Akshually.Reviewing.Review

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.after_action(changeset, fn changeset, session ->
      params = Map.put(Changes.options(changeset), :session_id, session.id)

      case Ash.create(Review, params, action: :open) do
        {:ok, _review} -> {:ok, session}
        {:error, error} -> {:error, error}
      end
    end)
  end
end
