defmodule Akshually.Reviewing.Turns do
  @moduledoc """
  Remembering whose Turn each Session was, so a process that follows the Sessions can tell
  which ones just became the human's. `Akshually.Notifications` and `Akshually.WindowState`
  both do.
  """

  alias Akshually.Reviewing.Session

  @typedoc "Whose Turn each Session was, by its id."
  @type t :: %{String.t() => :human | :agent}

  @doc "Whose Turn each of `sessions` is."
  @spec snapshot([Session.t()]) :: t()
  def snapshot(sessions), do: Map.new(sessions, &{&1.id, &1.turn})

  @doc """
  The open Sessions of `sessions` whose Turn is the human's now and wasn't in `previous`: a
  new Session counts.
  """
  @spec flipped_to_human([Session.t()], t()) :: [Session.t()]
  def flipped_to_human(sessions, previous) do
    Enum.filter(sessions, fn session ->
      session.ending == nil and session.turn == :human and Map.get(previous, session.id) != :human
    end)
  end
end
