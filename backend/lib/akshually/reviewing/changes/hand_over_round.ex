defmodule Akshually.Reviewing.Changes.HandOverRound do
  @moduledoc """
  Hands over a Round: opens it and has it carry every Draft of the human's and tell of every
  Thread they reopened, in the same transaction as the Session's change of Turn. The Round
  is left in the Session's metadata as `:round`.
  """

  use Ash.Resource.Change

  alias Akshually.Reviewing.Comment
  alias Akshually.Reviewing.Round
  alias Akshually.Reviewing.Thread

  require Ash.Query

  @impl true
  def change(changeset, _opts, _context) do
    changeset
    |> Ash.Changeset.before_action(fn changeset ->
      if drafts(changeset.data) == [] and reopened(changeset.data) == [],
        do: Ash.Changeset.add_error(changeset, "there are no Drafts to hand over"),
        else: changeset
    end)
    |> Ash.Changeset.after_action(fn _changeset, session ->
      number = Round |> Ash.Query.filter(session_id == ^session.id) |> Ash.count!() |> Kernel.+(1)

      with {:ok, round} <-
             Ash.create(Round, %{session_id: session.id, number: number}, action: :open),
           :ok <- each(drafts(session), &Ash.update(&1, %{round_id: round.id}, action: :carry)),
           :ok <-
             each(
               reopened(session),
               &Ash.update(&1, %{round_id: round.id}, action: :carry_reopening)
             ) do
        {:ok, Ash.Resource.put_metadata(session, :round, round)}
      end
    end)
  end

  defp drafts(session) do
    Comment
    |> Ash.Query.filter(session_id == ^session.id and author == :human and is_nil(round_id))
    |> Ash.read!()
  end

  defp reopened(session) do
    Thread |> Ash.Query.filter(session_id == ^session.id and reopened) |> Ash.read!()
  end

  defp each(records, update) do
    Enum.reduce_while(records, :ok, fn record, :ok ->
      case update.(record) do
        {:ok, _updated} -> {:cont, :ok}
        {:error, error} -> {:halt, {:error, error}}
      end
    end)
  end
end
