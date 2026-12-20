defmodule Akshually.Reviewing.Changes.StartThread do
  @moduledoc """
  Starts a Thread: reads the code at its Anchor (git, outside the transaction), numbers it
  within its Session and writes its opening Comment as a Draft.
  """

  use Ash.Resource.Change

  alias Akshually.Forge
  alias Akshually.Reviewing.Anchor
  alias Akshually.Reviewing.Comment
  alias Akshually.Reviewing.ConversationRules
  alias Akshually.Reviewing.Session
  alias Akshually.Reviewing.Walkthroughs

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
    walkthrough_requested = changeset.arguments[:walkthrough_requested] || false

    with :ok <-
           ConversationRules.check_comment(anchor, body, suggestion,
             allow_empty?: walkthrough_requested
           ),
         {:ok, session} <- Ash.get(Session, session_id),
         {:ok, resolved} <- resolve_anchor(session, anchor) do
      changeset
      |> Ash.Changeset.force_change_attribute(:session_id, session_id)
      |> Ash.Changeset.force_change_attribute(:kind, anchor.kind)
      |> Ash.Changeset.force_change_attribute(:path, anchor[:path])
      |> Ash.Changeset.force_change_attribute(:side, anchor[:side])
      |> Ash.Changeset.force_change_attribute(:start_line, anchor[:start])
      |> Ash.Changeset.force_change_attribute(:end_line, anchor[:end])
      |> Ash.Changeset.force_change_attribute(:walkthrough_id, resolved[:walkthrough_id])
      |> Ash.Changeset.force_change_attribute(:walkthrough_number, resolved[:walkthrough_number])
      |> Ash.Changeset.force_change_attribute(:step_id, resolved[:step_id])
      |> Ash.Changeset.force_change_attribute(:walkthrough_requested, walkthrough_requested)
      |> Ash.Changeset.force_change_attribute(:excerpt, resolved.excerpt)
    else
      {:error, error} -> Ash.Changeset.add_error(changeset, error)
    end
  end

  defp resolve_anchor(session, %{kind: kind} = anchor)
       when kind in [:walkthrough, :step, :step_lines] do
    Walkthroughs.resolve_anchor(session, anchor)
  end

  defp resolve_anchor(session, anchor) do
    opts = [comments_outside_hunks?: comments_outside_hunks?(session)]

    with {:ok, shown} <- Akshually.Reviewing.changeset(session),
         {:ok, excerpt} <- Anchor.excerpt_in(shown, anchor, opts) do
      {:ok, %{excerpt: excerpt}}
    end
  end

  defp comments_outside_hunks?(%{source: :local}), do: true

  defp comments_outside_hunks?(%{source: :pull_request, forge_host: host_name})
       when is_binary(host_name) do
    case Forge.host(host_name) do
      {:ok, host} -> Forge.comments_outside_hunks?(host)
      {:error, _reason} -> false
    end
  end

  defp comments_outside_hunks?(_session), do: false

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
    by = changeset.arguments.by

    params = %{
      thread_id: thread.id,
      session_id: thread.session_id,
      author: by,
      proposed: by == :agent,
      body: changeset.arguments.body,
      suggestion: changeset.arguments[:suggestion]
    }

    case Ash.create(Comment, params, action: :write) do
      {:ok, _comment} -> {:ok, thread}
      {:error, error} -> {:error, error}
    end
  end
end
