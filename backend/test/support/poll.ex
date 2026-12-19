defmodule Akshually.Poll do
  @moduledoc """
  Waits for a condition instead of sleeping for a guessed time: tests never sleep to
  synchronise (see `CODING_STANDARDS.md`).
  """

  use Boundary, top_level?: true, check: [in: false, out: false]

  # Often enough to be quick, rarely enough not to spin.
  @interval 10
  @timeout 15_000

  @doc """
  Calls `fun` until it returns something truthy and returns that, or fails the test saying
  that `what` never happened.
  """
  @spec until(String.t(), (-> term())) :: term()
  def until(what, fun), do: until(what, fun, System.monotonic_time(:millisecond) + @timeout)

  defp until(what, fun, deadline) do
    cond do
      result = fun.() ->
        result

      System.monotonic_time(:millisecond) > deadline ->
        ExUnit.Assertions.flunk("timed out waiting for #{what}")

      true ->
        # credo:allow-sleep: polling helper sleeps briefly between condition checks
        Process.sleep(@interval) && until(what, fun, deadline)
    end
  end
end
