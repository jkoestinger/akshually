defmodule Akshually.Reviewing.Changes.HandOverRound do
  @moduledoc """
  Hands over a Round: opens it and has it carry every Draft of the human's and tell of every
  Thread they reopened, in the same transaction as the Session's change of Turn. The Round
  is left in the Session's metadata as `:round`.
  """

  use Ash.Resource.Change

  alias Akshually.Changeset
  alias Akshually.Reviewing.ConversationRules
  alias Akshually.Reviewing.Round
  alias Akshually.Reviewing.Thread

  require Ash.Query

  @impl true
  def change(changeset, _opts, _context) do
    changeset
    |> Ash.Changeset.before_transaction(&keep_tree/1)
    |> Ash.Changeset.before_action(fn changeset ->
      if drafts(changeset.data) == [] and reopened(changeset.data) == [],
        do: Ash.Changeset.add_error(changeset, "there are no Drafts to hand over"),
        else: changeset
    end)
    |> Ash.Changeset.after_action(fn handing, session ->
      number = Round |> Ash.Query.filter(session_id == ^session.id) |> Ash.count!() |> Kernel.+(1)

      with {:ok, round} <-
             Ash.create(
               Round,
               %{session_id: session.id, number: number, tree: handing.context[:tree]},
               action: :open
             ),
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

  # The tree of the Changeset the human was shown, or of the one on disk now when the caller
  # doesn't say (git, so outside the transaction). Without one, no "since" view is possible.
  defp keep_tree(changeset) do
    tree =
      changeset.arguments[:tree] ||
        case Akshually.Reviewing.changeset(changeset.data) do
          {:ok, current} -> Changeset.tree(current)
          _error -> nil
        end

    Ash.Changeset.put_context(changeset, :tree, tree)
  end

  defp drafts(session) do
    Thread
    |> Ash.Query.filter(session_id == ^session.id)
    |> Ash.Query.load([:comments, :co_review?])
    |> Ash.read!()
    |> Enum.flat_map(&ConversationRules.to_carry/1)
  end

  defp reopened(session) do
    Thread
    |> Ash.Query.filter(session_id == ^session.id and reopened)
    |> Ash.Query.load(:co_review?)
    |> Ash.read!()
    |> Enum.filter(&ConversationRules.reopening_to_carry?/1)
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
