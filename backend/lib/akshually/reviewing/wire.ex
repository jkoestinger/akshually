defmodule Akshually.Reviewing.Wire do
  @moduledoc """
  The shapes the agent's `review` call receives over the socket: how a Session ended, or the
  Round the human handed over, as the CLI reads them (`Outcome` in `crates/akshually`).

  `Akshually.Reviewing` delegates here.
  """

  alias Akshually.Reviewing
  alias Akshually.Reviewing.Comment
  alias Akshually.Reviewing.Round
  alias Akshually.Reviewing.Session

  @doc """
  The ending of `session` as the agent's `review` call receives it: its outcome, and for a
  Published one the Verdict and the review's page (`Outcome::Published`).
  """
  @spec ending(Session.t(), Reviewing.outcome()) :: map()
  def ending(%Session{} = session, :published) do
    %{verdict: verdict, url: url} = Reviewing.publication(session)
    %{outcome: :published, verdict: verdict, url: url}
  end

  def ending(%Session{source: :walkthrough, id: id}, :closed),
    do: %{outcome: :closed, session: id}

  def ending(%Session{}, outcome), do: %{outcome: outcome}

  @doc """
  `round` as the agent's `review` call receives it: the outcome `round` with its number and
  Threads, in the shape the CLI reads (`Outcome::Round`).
  """
  @spec round(Round.t()) :: map()
  def round(%Round{number: number, session_id: session_id} = round) do
    session = Reviewing.get_session!(session_id)

    walkthroughs_by_thread =
      session
      |> Reviewing.walkthroughs()
      |> Enum.filter(& &1.requested_by_thread_id)
      |> Enum.group_by(& &1.requested_by_thread_id, &Reviewing.walkthrough_id/1)

    threads =
      for {thread, comments} <- Reviewing.round_threads(round) do
        base = %{
          id: Reviewing.thread_id(thread),
          anchor: Reviewing.anchor(thread),
          excerpt: thread.excerpt,
          comments: Enum.map(comments, &comment(&1, number))
        }

        linked = Map.get(walkthroughs_by_thread, thread.id, [])

        # The CLI reads what is missing as unset: not Resolved, not Outdated, not Reopened.
        base
        |> put_if(:resolved, thread.resolved_by)
        |> put_if(:reopened, thread.reopened_round_id == round.id || nil)
        |> put_if(:outdated, thread.outdated || nil)
        |> put_if(:walkthrough_requested, thread.walkthrough_requested || nil)
        |> put_if(:walkthroughs, if(linked != [], do: linked))
      end

    %{outcome: :round, number: number, threads: threads}
    |> put_if(:session, if(session.source == :walkthrough, do: session.id))
  end

  defp comment(%Comment{} = comment, round) do
    %{author: comment.author, body: comment.body, round: round}
    |> put_if(:suggestion, comment.suggestion)
  end

  # What the CLI reads as absent when it is left out.
  defp put_if(map, _key, nil), do: map
  defp put_if(map, key, value), do: Map.put(map, key, value)
end
