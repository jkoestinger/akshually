defmodule Akshually.Reviewing.Changes.DiscardSessionBase do
  @moduledoc """
  Drops the Session base of the branch when the agent has the Session's outcome, in the same
  transaction: the next Session on the branch starts from the whole of the work again.
  """

  use Ash.Resource.Change

  alias Akshually.Reviewing

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.after_action(changeset, fn _changeset, session ->
      discard_for_session(session)
    end)
  end

  defp discard_for_session(%{source: :local} = session) do
    case Reviewing.get_session_base(session.repo, session.branch) do
      {:ok, nil} -> {:ok, session}
      {:ok, base} -> discarded(Reviewing.discard_session_base(base), session)
      {:error, error} -> {:error, error}
    end
  end

  defp discard_for_session(session), do: {:ok, session}

  defp discarded(:ok, session), do: {:ok, session}
  defp discarded({:error, error}, _session), do: {:error, error}
end
