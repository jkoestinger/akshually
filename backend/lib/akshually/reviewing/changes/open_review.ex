defmodule Akshually.Reviewing.Changes.OpenReview do
  @moduledoc "Gives a newly opened Session its Review, in the same transaction."

  use Ash.Resource.Change

  alias Akshually.Reviewing.Review

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.after_action(changeset, fn _changeset, session ->
      case Ash.create(Review, %{session_id: session.id}, action: :open) do
        {:ok, _review} -> {:ok, session}
        {:error, error} -> {:error, error}
      end
    end)
  end
end
