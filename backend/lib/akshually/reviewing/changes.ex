defmodule Akshually.Reviewing.Changes do
  @moduledoc "What the changes of the Session's actions share."

  @doc "The review options a Session action was given as arguments, as Review params."
  @spec options(Ash.Changeset.t()) :: %{atom() => term()}
  def options(changeset) do
    Map.new([:base_ref, :range, :untracked], &{&1, Ash.Changeset.get_argument(changeset, &1)})
  end
end
