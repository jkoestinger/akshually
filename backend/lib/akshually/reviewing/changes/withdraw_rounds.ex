defmodule Akshually.Reviewing.Changes.WithdrawRounds do
  @moduledoc """
  Takes back the Rounds the agent never got, in the same transaction as the Session's change
  of Turn: their Comments are the human's Drafts again, the Threads they reopened need
  telling again (unless the human resolved them since), and the Rounds are gone, so the next
  one takes their number.
  """

  use Ash.Resource.Change

  alias Akshually.Reviewing.Comment
  alias Akshually.Reviewing.Round
  alias Akshually.Reviewing.Thread

  require Ash.Query

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.after_action(changeset, fn _changeset, session ->
      rounds =
        Round
        |> Ash.Query.filter(session_id == ^session.id and is_nil(acknowledged_at))
        |> Ash.read!()

      case Enum.flat_map(rounds, &withdraw/1) do
        [] -> {:ok, session}
        errors -> {:error, errors}
      end
    end)
  end

  defp withdraw(round) do
    comments = Comment |> Ash.Query.filter(round_id == ^round.id) |> Ash.read!()
    threads = Thread |> Ash.Query.filter(reopened_round_id == ^round.id) |> Ash.read!()

    results =
      Enum.map(comments, &Ash.update(&1, %{}, action: :withdraw)) ++
        Enum.map(threads, &Ash.update(&1, %{}, action: :withdraw_reopening)) ++
        [Ash.destroy(round, action: :withdraw)]

    for {:error, error} <- results, do: error
  end
end
