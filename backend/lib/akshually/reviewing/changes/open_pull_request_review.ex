defmodule Akshually.Reviewing.Changes.OpenPullRequestReview do
  @moduledoc """
  Gives a Session newly opened on a Pull Request its Review, in the same transaction, pinned
  to the head and base commits the Forge had when the Pull Request was fetched.
  """

  use Ash.Resource.Change

  alias Akshually.Reviewing.Review

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.after_action(changeset, fn changeset, session ->
      params = %{
        session_id: session.id,
        head_sha: Ash.Changeset.get_argument(changeset, :head_sha),
        base_sha: Ash.Changeset.get_argument(changeset, :base_sha)
      }

      case Ash.create(Review, params, action: :open_pull_request) do
        {:ok, _review} -> {:ok, session}
        {:error, error} -> {:error, error}
      end
    end)
  end
end
