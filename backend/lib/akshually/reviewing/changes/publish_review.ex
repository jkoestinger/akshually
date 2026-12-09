defmodule Akshually.Reviewing.Changes.PublishReview do
  @moduledoc """
  Records a Publish the Forge took, in the Session's own transaction: each Review of the
  Session gets the Verdict and the Forge's page of it, and the Drafts that were sent stop
  being Drafts.
  """

  use Ash.Resource.Change

  alias Akshually.Reviewing.Comment

  require Ash.Query

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.after_action(changeset, fn changeset, session ->
      %{verdict: verdict, url: url, comment_ids: ids} = changeset.arguments
      now = DateTime.utc_now()

      with :ok <- publish_reviews(session, verdict, url),
           :ok <- mark_published(ids, now) do
        {:ok, session}
      end
    end)
  end

  defp publish_reviews(session, verdict, url) do
    session
    |> Ash.load!(:reviews)
    |> Map.fetch!(:reviews)
    |> Enum.reduce_while(:ok, fn review, :ok ->
      case review
           |> Ash.Changeset.for_update(:publish, %{verdict: verdict, url: url})
           |> Ash.update() do
        {:ok, _review} -> {:cont, :ok}
        {:error, error} -> {:halt, {:error, error}}
      end
    end)
  end

  # The Forge has the Drafts already: one the human discarded meanwhile is simply not there to mark.
  defp mark_published(ids, now) do
    Comment
    |> Ash.Query.filter(id in ^ids)
    |> Ash.read!()
    |> Enum.reduce_while(:ok, fn comment, :ok ->
      case comment
           |> Ash.Changeset.for_update(:mark_published, %{published_at: now})
           |> Ash.update() do
        {:ok, _comment} -> {:cont, :ok}
        {:error, error} -> {:halt, {:error, error}}
      end
    end)
  end
end
