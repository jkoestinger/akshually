defmodule Akshually.Reviewing.Drafts do
  @moduledoc "The rules for what the human may still change: their own Comments no Round carries."

  alias Akshually.Reviewing.Comment
  alias Akshually.Reviewing.Session
  alias Akshually.Reviewing.Thread

  @doc "Whether `comment` is a Draft: the human's, with no Round carrying it and no Publish sending it."
  @spec draft?(Comment.t()) :: boolean()
  defdelegate draft?(comment), to: Akshually.Reviewing.ThreadRules

  @doc "Whether `comment` is a co-Reviewer's Draft the human hasn't kept yet: proposed, in no Round, not Published."
  @spec agent_draft?(Comment.t()) :: boolean()
  def agent_draft?(%Comment{proposed: proposed, round_id: round_id, published_at: published_at}),
    do: proposed and is_nil(round_id) and is_nil(published_at)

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

  @doc "`:ok`, or that the Session `id` has ended and takes no more Drafts."
  @spec check_open(Ecto.UUID.t()) :: :ok | {:error, String.t()}
  def check_open(session_id) do
    if Ash.get!(Session, session_id).ending == nil,
      do: :ok,
      else: {:error, "this Session has ended"}
  end

  @doc """
  The Drafts the next Round carries to the agent from `thread` (Comments loaded, and
  `co_review?`). For an Author, every Draft of the human's. In a co-review (a Pull Request, or
  local work the agent co-reviews) the human's Drafts are theirs to keep or Publish, and only
  what they ask the co-Reviewer goes to it: their replies in a Thread the agent's Draft
  opened, not the Drafts that open their own, nor replies in a Thread the Forge already has.
  """
  @spec to_carry(Thread.t()) :: [Comment.t()]
  def to_carry(%Thread{co_review?: false, comments: comments}),
    do: Enum.filter(comments, &draft?/1)

  def to_carry(%Thread{forge_id: forge_id}) when is_binary(forge_id), do: []

  def to_carry(%Thread{comments: [first | replies]}) do
    if agent_draft?(first), do: Enum.filter(replies, &draft?/1), else: []
  end

  def to_carry(%Thread{comments: []}), do: []

  @doc """
  Whether the next Round tells the agent that the human reopened `thread` (`co_review?`
  loaded): not in a co-review, where it is the human's own business.
  """
  @spec reopening_to_carry?(Thread.t()) :: boolean()
  def reopening_to_carry?(%Thread{reopened: reopened, co_review?: co_review?}),
    do: reopened and not co_review?

  @doc "The Anchor of `thread`, as a map."
  @spec anchor(Thread.t()) :: map()
  def anchor(%Thread{kind: :lines} = thread) do
    %{
      kind: :lines,
      path: thread.path,
      side: thread.side,
      start: thread.start_line,
      end: thread.end_line
    }
  end

  def anchor(%Thread{kind: :file, path: path}), do: %{kind: :file, path: path}
  def anchor(%Thread{kind: :review}), do: %{kind: :review}
end
