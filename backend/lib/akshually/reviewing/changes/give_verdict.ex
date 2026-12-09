defmodule Akshually.Reviewing.Changes.GiveVerdict do
  @moduledoc "Gives the Verdict of an approval to each Review of the Session, in the same transaction."

  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.after_action(changeset, fn _changeset, session ->
      reviews = Map.fetch!(Ash.load!(session, :reviews), :reviews)

      case Enum.flat_map(reviews, &give_verdict/1) do
        [] -> {:ok, session}
        errors -> {:error, errors}
      end
    end)
  end

  defp give_verdict(review) do
    case review
         |> Ash.Changeset.for_update(:give_verdict, %{verdict: :approve})
         |> Ash.update() do
      {:ok, _review} -> []
      {:error, error} -> [error]
    end
  end
end
