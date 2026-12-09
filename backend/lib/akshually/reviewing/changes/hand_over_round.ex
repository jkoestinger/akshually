defmodule Akshually.Reviewing.Changes.HandOverRound do
  @moduledoc """
  Hands over a Round: opens it and has it carry every Draft of the human's, in the same
  transaction as the Session's change of Turn. The Round is left in the Session's metadata
  as `:round`.
  """

  use Ash.Resource.Change

  alias Akshually.Reviewing.Comment
  alias Akshually.Reviewing.Round

  require Ash.Query

  @impl true
  def change(changeset, _opts, _context) do
    changeset
    |> Ash.Changeset.before_transaction(&keep_tree/1)
    |> Ash.Changeset.before_action(fn changeset ->
      if drafts(changeset.data) == [],
        do: Ash.Changeset.add_error(changeset, "there are no Drafts to hand over"),
        else: changeset
    end)
    |> Ash.Changeset.after_action(fn _changeset, session ->
      number = Round |> Ash.Query.filter(session_id == ^session.id) |> Ash.count!() |> Kernel.+(1)

      with {:ok, round} <-
             Ash.create(
               Round,
               %{session_id: session.id, number: number, tree: changeset.context[:tree]},
               action: :open
             ),
           :ok <- carry(drafts(session), round) do
        {:ok, Ash.Resource.put_metadata(session, :round, round)}
      end
    end)
  end

  # The tree of the Changeset the human was shown, or of the one on disk now when the caller
  # doesn't say (git, so outside the transaction). Without one, no "since" view is possible.
  defp keep_tree(changeset) do
    tree =
      changeset.arguments[:tree] ||
        case Akshually.Reviewing.changeset(changeset.data) do
          {:ok, current} -> current.tree
          _error -> nil
        end

    Ash.Changeset.put_context(changeset, :tree, tree)
  end

  defp drafts(session) do
    Comment
    |> Ash.Query.filter(session_id == ^session.id and author == :human and is_nil(round_id))
    |> Ash.read!()
  end

  defp carry(drafts, round) do
    Enum.reduce_while(drafts, :ok, fn draft, :ok ->
      case Ash.update(draft, %{round_id: round.id}, action: :carry) do
        {:ok, _carried} -> {:cont, :ok}
        {:error, error} -> {:halt, {:error, error}}
      end
    end)
  end
end
