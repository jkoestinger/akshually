defmodule Akshually.Reviewing.ConversationRules do
  @moduledoc """
  The rules for Drafts, Threads and Comments within a Session.

  A Thread belongs to the agent once a Round carried a Comment of it. Until then it is all
  the human's Drafts and goes out whole with the next Round, so there is nothing to reply to
  or resolve yet. Whoever acts, a Session that ended takes nothing more.
  """

  alias Akshually.Reviewing.Comment
  alias Akshually.Reviewing.Session
  alias Akshually.Reviewing.Thread

  @typedoc "What a party does in a Thread."
  @type action :: :reply | :resolve | :reopen

  # --- Predicates ---

  @doc "Whether `comment` is a Draft: the human's own Comment, carried by no Round and sent by no Publish yet."
  @spec draft?(Comment.t()) :: boolean()
  def draft?(%Comment{author: author, round_id: round_id, published_at: published_at}),
    do: author == :human and is_nil(round_id) and is_nil(published_at)

  @doc "Whether `comment` is a co-Reviewer's Draft the human hasn't kept yet: proposed, in no Round, not Published."
  @spec agent_draft?(Comment.t()) :: boolean()
  def agent_draft?(%Comment{proposed: proposed, round_id: round_id, published_at: published_at}),
    do: proposed and is_nil(round_id) and is_nil(published_at)

  @doc "Whether a Round carried a Comment of `thread`, whose Comments are loaded."
  @spec carried?(Thread.t()) :: boolean()
  def carried?(%Thread{comments: comments}), do: Enum.any?(comments, &(&1.round_id != nil))

  @doc "Whether `thread`, whose Comments are loaded, is more than the human's Drafts."
  @spec sent?(Thread.t()) :: boolean()
  def sent?(%Thread{comments: comments}), do: not Enum.all?(comments, &draft?/1)

  # --- Validation checks ---

  @doc "`:ok`, or that the Session `session_id` has ended and takes no more Drafts."
  @spec check_open(Ecto.UUID.t()) :: :ok | {:error, String.t()}
  def check_open(session_id) do
    if Ash.get!(Session, session_id).ending == nil,
      do: :ok,
      else: {:error, "this Session has ended"}
  end

  @doc "`:ok`, or why `comment` isn't a Draft for the human to edit or discard: their own, or a co-Reviewer's."
  @spec check_editable(Comment.t()) :: :ok | {:error, String.t()}
  def check_editable(%Comment{} = comment) do
    cond do
      agent_draft?(comment) -> check_open(comment.session_id)
      comment.author != :human -> {:error, "this Comment isn't yours"}
      comment.round_id != nil -> {:error, "a Round carried this Comment already"}
      comment.published_at != nil -> {:error, "this Comment was Published already"}
      true -> check_open(comment.session_id)
    end
  end

  @doc """
  `:ok`, or why `party` can't take `action` in the Thread `thread`. The Thread is read
  again, so the answer is not about a stale copy.
  """
  @spec check_thread(Thread.t(), :human | :agent, action()) :: :ok | {:error, String.t()}
  def check_thread(%Thread{id: id}, party, action) do
    thread = Ash.get!(Thread, id, load: :comments)

    with :ok <- check_open(thread.session_id) do
      check_open_thread(thread, party, action)
    end
  end

  @doc "`:ok`, or why a Comment with `body` and `suggestion` can't be at `anchor`."
  @spec check_comment(map(), String.t(), String.t() | nil, keyword()) ::
          :ok | {:error, String.t()}
  def check_comment(anchor, body, suggestion, opts \\ []) do
    allow_empty? = Keyword.get(opts, :allow_empty?, false)

    cond do
      not allow_empty? and String.trim(body) == "" ->
        {:error, "a Comment can't be empty"}

      suggestion != nil and not suggestible?(anchor) ->
        {:error, "only lines of the new side take a suggestion"}

      true ->
        :ok
    end
  end

  # --- Round carry rules ---

  @doc """
  The Drafts the next Round carries to the agent from `thread` (Comments loaded, and
  `co_review?`). For an Author, every Draft of the human's. In a co-review (a Pull Request, or
  local work the agent co-reviews) the human's Drafts are theirs to keep or Publish, and only
  what they ask the co-Reviewer goes to it: their replies in a Thread the agent's Draft
  opened, Walkthrough Threads, and Threads marked `walkthrough_requested`, not the Drafts that
  open their own Pull Request comments, nor replies in a Thread the Forge already has.
  """
  @spec to_carry(Thread.t()) :: [Comment.t()]
  def to_carry(%Thread{co_review?: false, comments: comments}),
    do: Enum.filter(comments, &draft?/1)

  def to_carry(%Thread{kind: kind, comments: comments})
      when kind in [:walkthrough, :step, :step_lines],
      do: Enum.filter(comments, &draft?/1)

  def to_carry(%Thread{walkthrough_requested: true, comments: comments}),
    do: Enum.filter(comments, &draft?/1)

  def to_carry(%Thread{forge_id: forge_id}) when is_binary(forge_id), do: []

  def to_carry(%Thread{comments: [first | replies]}) do
    if agent_draft?(first), do: Enum.filter(replies, &draft?/1), else: []
  end

  def to_carry(%Thread{comments: []}), do: []

  @doc """
  Whether the next Round tells the agent that the human reopened `thread` (`co_review?`
  loaded): not for normal Drafts in a co-review (which are the human's own business), but
  Walkthrough Threads and `walkthrough_requested` Threads always reach the agent.
  """
  @spec reopening_to_carry?(Thread.t()) :: boolean()
  def reopening_to_carry?(%Thread{reopened: reopened} = thread) do
    reopened and
      (not thread.co_review? or thread.kind in [:walkthrough, :step, :step_lines] or
         thread.walkthrough_requested)
  end

  defp check_open_thread(thread, :agent, _action) do
    if carried?(thread), do: :ok, else: {:error, "no Thread T#{thread.number} in this Session"}
  end

  defp check_open_thread(thread, :human, :reopen) do
    if thread.resolved_by, do: :ok, else: {:error, "T#{thread.number} isn't Resolved"}
  end

  defp check_open_thread(thread, :human, action) do
    cond do
      not sent?(thread) ->
        {:error, "T#{thread.number} wasn't handed over yet"}

      action == :resolve and thread.resolved_by ->
        {:error, "T#{thread.number} is Resolved already"}

      true ->
        :ok
    end
  end

  defp suggestible?(%{kind: :lines, side: :new}), do: true
  defp suggestible?(_anchor), do: false
end
