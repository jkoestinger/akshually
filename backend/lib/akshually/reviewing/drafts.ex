defmodule Akshually.Reviewing.Drafts do
  @moduledoc "The rules for what the human may still change: their own Comments no Round carries."

  alias Akshually.Reviewing.Comment
  alias Akshually.Reviewing.Session
  alias Akshually.Reviewing.Thread

  @doc """
  Whether `comment` is a Draft: no Round has carried it and no Publish has sent it.
  """
  @spec draft?(Comment.t()) :: boolean()
  def draft?(%Comment{round_id: round_id, published_at: published_at}),
    do: round_id == nil and published_at == nil

  @doc "`:ok`, or why `comment` isn't the human's own Draft to edit or discard."
  @spec check_editable(Comment.t()) :: :ok | {:error, String.t()}
  def check_editable(%Comment{} = comment) do
    cond do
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
