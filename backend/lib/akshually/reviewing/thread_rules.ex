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

  @doc "A Draft: the human's own Comment, not carried by a Round yet."
  @spec draft?(Comment.t()) :: boolean()
  def draft?(%Comment{author: author, round_id: round_id}),
    do: author == :human and is_nil(round_id)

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
    name = "T#{thread.number}"

    cond do
      Ash.get!(Session, thread.session_id).ending != nil ->
        {:error, "this Session has ended"}

      party == :agent and not carried?(thread) ->
        {:error, "no Thread #{name} in this Session"}

      party == :human and action != :reopen and not sent?(thread) ->
        {:error, "#{name} wasn't handed over yet"}

      action == :resolve and thread.resolved_by != nil and party == :human ->
        {:error, "#{name} is Resolved already"}

      action == :reopen and thread.resolved_by == nil ->
        {:error, "#{name} isn't Resolved"}

      true ->
        :ok
    end
  end
end
