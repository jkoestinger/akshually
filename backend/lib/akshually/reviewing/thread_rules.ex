defmodule Akshually.Reviewing.ThreadRules do
  @moduledoc """
  The rules for what either party may do in a Thread, once it is started.

  A Thread belongs to the agent once a Round carried a Comment of it. Until then it is all
  the human's Drafts and goes out whole with the next Round, so there is nothing to reply to
  or resolve yet. Whoever acts, a Session that ended takes nothing more.
  """

  alias Akshually.Reviewing.Comment
  alias Akshually.Reviewing.Session
  alias Akshually.Reviewing.Thread

  @typedoc "What a party does in a Thread."
  @type action :: :reply | :resolve | :reopen

  @doc "A Draft: the human's own Comment, carried by no Round and sent by no Publish yet."
  @spec draft?(Comment.t()) :: boolean()
  def draft?(%Comment{author: author, round_id: round_id, published_at: published_at}),
    do: author == :human and is_nil(round_id) and is_nil(published_at)

  @doc "Whether a Round carried a Comment of `thread`, whose Comments are loaded."
  @spec carried?(Thread.t()) :: boolean()
  def carried?(%Thread{comments: comments}), do: Enum.any?(comments, &(&1.round_id != nil))

  @doc "Whether `thread`, whose Comments are loaded, is more than the human's Drafts."
  @spec sent?(Thread.t()) :: boolean()
  def sent?(%Thread{comments: comments}), do: not Enum.all?(comments, &draft?/1)

  @doc """
  `:ok`, or why `party` can't take `action` in the Thread `thread`. The Thread is read
  again, so the answer is not about a stale copy.
  """
  @spec check(Thread.t(), :human | :agent, action()) :: :ok | {:error, String.t()}
  def check(%Thread{id: id}, party, action) do
    thread = Ash.get!(Thread, id, load: :comments)

    if Ash.get!(Session, thread.session_id).ending != nil,
      do: {:error, "this Session has ended"},
      else: check_open(thread, party, action)
  end

  defp check_open(thread, :agent, _action) do
    if carried?(thread), do: :ok, else: {:error, "no Thread T#{thread.number} in this Session"}
  end

  defp check_open(thread, :human, :reopen) do
    if thread.resolved_by, do: :ok, else: {:error, "T#{thread.number} isn't Resolved"}
  end

  defp check_open(thread, :human, action) do
    cond do
      not sent?(thread) ->
        {:error, "T#{thread.number} wasn't handed over yet"}

      action == :resolve and thread.resolved_by ->
        {:error, "T#{thread.number} is Resolved already"}

      true ->
        :ok
    end
  end
end
