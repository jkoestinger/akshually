defmodule Akshually.Reviewing.Drafts do
  @moduledoc "The rules for what the human may still change: their own Comments no Round carries."

  alias Akshually.Reviewing.Comment
  alias Akshually.Reviewing.Session
  alias Akshually.Reviewing.Thread

  @doc "`:ok`, or why `comment` isn't the human's own Draft to edit or discard."
  @spec check_editable(Comment.t()) :: :ok | {:error, String.t()}
  def check_editable(%Comment{} = comment) do
    cond do
      comment.author != :human -> {:error, "this Comment isn't yours"}
      comment.round_id != nil -> {:error, "a Round carried this Comment already"}
      Ash.get!(Session, comment.session_id).ending != nil -> {:error, "this Session has ended"}
      true -> :ok
    end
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
