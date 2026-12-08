defmodule Akshually.Reviewing.Changes.GiveVerdict do
  @moduledoc "Gives the Verdict of an approval to each Review of the Session, in the same transaction."

  use Ash.Resource.Change

  alias Akshually.Reviewing.Review

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.after_action(changeset, fn _changeset, session ->
      session
      |> Ash.load!(:reviews)
      |> Map.fetch!(:reviews)
      |> Enum.reduce_while({:ok, session}, fn review, ok ->
        case review
             |> Ash.Changeset.for_update(:give_verdict, %{verdict: :approve})
             |> Ash.update() do
          {:ok, %Review{}} -> {:cont, ok}
          {:error, error} -> {:halt, {:error, error}}
        end
      end)
    end)
  end
end
