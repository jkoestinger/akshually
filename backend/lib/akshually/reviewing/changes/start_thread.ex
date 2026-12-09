defmodule Akshually.Reviewing.Changes.StartThread do
  @moduledoc """
  Starts a Thread: reads the code at its Anchor (git, outside the transaction), numbers it
  within its Session and writes its opening Comment as a Draft.
  """

  use Ash.Resource.Change

  alias Akshually.Reviewing.Anchor
  alias Akshually.Reviewing.Comment
  alias Akshually.Reviewing.CommentRules
  alias Akshually.Reviewing.Session

  @impl true
  def change(changeset, _opts, _context) do
    changeset
    |> Ash.Changeset.before_transaction(&anchor/1)
    |> Ash.Changeset.before_action(&number/1)
    |> Ash.Changeset.after_action(&write_comment/2)
  end

  defp anchor(changeset) do
    %{session_id: session_id, anchor: anchor, body: body} = changeset.arguments
    suggestion = changeset.arguments[:suggestion]

    with :ok <- CommentRules.check(anchor, body, suggestion),
         {:ok, session} <- Ash.get(Session, session_id),
         :ok <- local_only(session),
         {:ok, shown} <- Akshually.Reviewing.changeset(session),
         {:ok, excerpt} <- Anchor.excerpt_in(shown, anchor) do
      changeset
      |> Ash.Changeset.force_change_attribute(:session_id, session_id)
      |> Ash.Changeset.force_change_attribute(:kind, anchor.kind)
      |> Ash.Changeset.force_change_attribute(:path, anchor[:path])
      |> Ash.Changeset.force_change_attribute(:side, anchor[:side])
      |> Ash.Changeset.force_change_attribute(:start_line, anchor[:start])
      |> Ash.Changeset.force_change_attribute(:end_line, anchor[:end])
      |> Ash.Changeset.force_change_attribute(:excerpt, excerpt)
    else
      {:error, error} -> Ash.Changeset.add_error(changeset, error)
    end
  end

  # A Pull Request's Changeset is not in a repository to read the anchored code from; Drafts on
  # a Pull Request come with Publish.
  defp local_only(%Session{source: :local}), do: :ok
  defp local_only(_session), do: {:error, "Threads can't be started on a Pull Request yet"}

  # In the transaction, so two Threads started at once can't share a number.
  defp number(changeset) do
    session = Ash.get!(Session, changeset.arguments.session_id)

    if session.ending do
      Ash.Changeset.add_error(changeset, "this Session has ended")
    else
      session = Ash.update!(session, %{}, action: :count_thread)
      Ash.Changeset.force_change_attribute(changeset, :number, session.threads_opened)
    end
  end

  defp write_comment(changeset, thread) do
    params = %{
      thread_id: thread.id,
      session_id: thread.session_id,
      author: :human,
      body: changeset.arguments.body,
      suggestion: changeset.arguments[:suggestion]
    }

    case Ash.create(Comment, params, action: :write) do
      {:ok, _comment} -> {:ok, thread}
      {:error, error} -> {:error, error}
    end
  end
end
