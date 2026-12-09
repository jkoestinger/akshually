defmodule Akshually.Reviewing.Changes.SetReviewOptions do
  @moduledoc """
  Gives each Review of the Session the options of the agent's latest `review` call, in the
  same transaction: a call without options goes back to the defaults.
  """

  use Ash.Resource.Change

  alias Akshually.Reviewing.Changes

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.after_action(changeset, fn changeset, session ->
      options = Changes.options(changeset)
      reviews = Map.fetch!(Ash.load!(session, :reviews), :reviews)

      case Enum.flat_map(reviews, &set_options(&1, options)) do
        [] -> {:ok, session}
        errors -> {:error, errors}
      end
    end)
  end

  defp set_options(review, options) do
    case review |> Ash.Changeset.for_update(:set_options, options) |> Ash.update() do
      {:ok, _review} -> []
      {:error, error} -> [error]
    end
  end
end
