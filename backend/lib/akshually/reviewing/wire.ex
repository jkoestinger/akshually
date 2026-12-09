defmodule Akshually.Reviewing.Wire do
  @moduledoc """
  The shapes the agent's `review` call receives over the socket: how a Session ended, or the
  Round the human handed over, as the CLI reads them (`akshually-core`'s `Outcome`).

  `Akshually.Reviewing` delegates here.
  """

  alias Akshually.Reviewing
  alias Akshually.Reviewing.Comment
  alias Akshually.Reviewing.Round
  alias Akshually.Reviewing.Session

  @doc """
  The ending of `session` as the agent's `review` call receives it: its outcome, and for a
  Published one the Verdict and the review's page (`akshually-core`'s `Outcome::Published`).
  """
  @spec ending(Session.t(), Reviewing.outcome()) :: map()
  def ending(%Session{} = session, :published) do
    %{verdict: verdict, url: url} = Reviewing.publication(session)
    %{outcome: :published, verdict: verdict, url: url}
  end

  def ending(%Session{}, outcome), do: %{outcome: outcome}

  @doc """
  `round` as the agent's `review` call receives it: the outcome `round` with its number and
  Threads, in the shape the CLI reads (`akshually-core`'s `Outcome::Round`).
  """
  @spec round(Round.t()) :: map()
  def round(%Round{number: number} = round) do
    threads =
      for {thread, comments} <- Reviewing.round_threads(round) do
        base = %{
          id: Reviewing.thread_id(thread),
          anchor: Reviewing.anchor(thread),
          excerpt: thread.excerpt,
          comments: Enum.map(comments, &comment(&1, number))
        }

        # The CLI reads what is missing as unset: not Resolved, not Outdated, not Reopened.
        base
        |> put_if(:resolved, thread.resolved_by)
        |> put_if(:reopened, thread.reopened_round_id == round.id || nil)
        |> put_if(:outdated, thread.outdated || nil)
      end

    %{outcome: :round, number: number, threads: threads}
  end

  defp comment(%Comment{} = comment, round) do
    %{author: comment.author, body: comment.body, round: round}
    |> put_if(:suggestion, comment.suggestion)
  end

  # What the CLI reads as absent when it is left out.
  defp put_if(map, _key, nil), do: map
  defp put_if(map, key, value), do: Map.put(map, key, value)
end
