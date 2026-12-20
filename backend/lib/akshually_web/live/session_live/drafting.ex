defmodule AkshuallyWeb.SessionLive.Drafting do
  @moduledoc """
  What the human does to Comments of their own on the Session's page: picking lines, writing a
  new Thread's first Comment, editing, keeping and discarding Drafts, and replying in a Thread
  already on the Forge. Each takes the page's socket and returns it.
  """

  import Phoenix.Component, only: [assign: 2, assign: 3]
  import Phoenix.LiveView, only: [put_flash: 3]

  alias Akshually.Forge.RemoteThread
  alias Akshually.Reviewing
  alias AkshuallyWeb.SessionLive.Messages
  alias AkshuallyWeb.SessionLive.Threads

  @type socket :: Phoenix.LiveView.Socket.t()

  @doc """
  The human picked a line (with Shift held, extending the range from the line picked before).
  In the changes since the last Round an old line is the Round's code, which a Thread can't be
  anchored on: Threads are anchored in the full Changeset.
  """
  @spec select_line(socket(), map()) :: socket()
  def select_line(%{assigns: %{view: view}} = socket, %{"side" => "old"})
      when view in [:since_last_round, :whole_branch],
      do: socket

  # The whole branch is for reading: it has code the Threads' Changeset hasn't.
  def select_line(%{assigns: %{view: :whole_branch}} = socket, _params),
    do: put_flash(socket, :info, "Show the changes since the Session base to comment on a line")

  def select_line(socket, params) do
    %{"path" => path, "side" => side, "line" => line} = params
    side = String.to_existing_atom(side)
    line = String.to_integer(line)
    shift? = params["shiftKey"] == true

    pivot =
      case socket.assigns.composer do
        %{anchor: %{kind: :lines, path: ^path, side: ^side}, pivot: pivot} when shift? -> pivot
        _other -> line
      end

    anchor = %{
      kind: :lines,
      path: path,
      side: side,
      start: min(pivot, line),
      end: max(pivot, line)
    }

    assign(socket, composer: %{anchor: anchor, pivot: pivot}, editing: nil)
  end

  @doc "What the human wants of a Thread already on the Forge, which Publish does there."
  @spec ask_resolution(socket(), String.t(), boolean()) :: socket()
  def ask_resolution(socket, id, resolved?) do
    %{session: session, remote_threads: remote_threads} = socket.assigns
    remote = remote_threads.ok? && Enum.find(remote_threads.result, &(&1.id == id))

    with %RemoteThread{} <- remote,
         {:ok, _thread} <- Reviewing.set_forge_resolution(session, remote, resolved?) do
      Threads.load(socket, session)
    else
      {:error, error} ->
        put_flash(socket, :error, Messages.error(error))

      _gone ->
        put_flash(socket, :error, "that Thread is no longer on the Pull Request")
    end
  end

  @doc "The human starts a Comment on a Review, file, Walkthrough, or Step Anchor."
  @spec comment_on(socket(), Reviewing.Anchor.t()) :: socket()
  def comment_on(socket, anchor), do: assign(socket, composer: %{anchor: anchor, pivot: nil})

  @doc "The human picked a line inside a Walkthrough Step's code pointer (Shift extends the range)."
  @spec select_step_line(socket(), map()) :: socket()
  def select_step_line(
        socket,
        %{
          "walkthrough" => wt,
          "step" => step_id,
          "path" => path,
          "line" => line
        } = params
      ) do
    line = String.to_integer(line)
    shift? = params["shiftKey"] == true

    pivot =
      case socket.assigns.composer do
        %{
          anchor: %{kind: :step_lines, walkthrough: ^wt, step: ^step_id, path: ^path},
          pivot: pivot
        }
        when shift? ->
          pivot

        _other ->
          line
      end

    anchor = %{
      kind: :step_lines,
      walkthrough: wt,
      step: step_id,
      path: path,
      start: min(pivot, line),
      end: max(pivot, line)
    }

    assign(socket, composer: %{anchor: anchor, pivot: pivot}, editing: nil)
  end

  @doc "The human gave up the Comment being written."
  @spec cancel_composer(socket()) :: socket()
  def cancel_composer(socket), do: assign(socket, :composer, nil)

  @doc "The human sent the Comment being written, as the first of a new Thread."
  @spec start_thread(socket(), String.t()) :: socket()
  def start_thread(%{assigns: %{composer: nil}} = socket, _body),
    do: put_flash(socket, :error, "no Comment is being written: start one again")

  def start_thread(socket, body) do
    %{session: session, composer: %{anchor: anchor}} = socket.assigns
    {body, suggestion} = Reviewing.read_suggestion(body)

    case Reviewing.start_thread(session, anchor, body, suggestion) do
      {:ok, _thread} -> socket |> assign(:composer, nil) |> Threads.load(session)
      {:error, error} -> put_flash(socket, :error, Messages.error(error))
    end
  end

  @doc "The human opened the Comment `id` for editing."
  @spec edit(socket(), String.t()) :: socket()
  def edit(socket, id), do: assign(socket, editing: id, composer: nil)

  @doc "The human closed the editor without saving."
  @spec cancel_edit(socket()) :: socket()
  def cancel_edit(socket), do: assign(socket, :editing, nil)

  @doc "The human saved the edited Comment `id`."
  @spec save(socket(), String.t(), String.t()) :: socket()
  def save(socket, id, body) do
    {body, suggestion} = Reviewing.read_suggestion(body)

    case with_comment(id, &Reviewing.edit_draft(&1, body, suggestion)) do
      {:ok, _comment} -> socket |> assign(:editing, nil) |> Threads.load(socket.assigns.session)
      {:error, error} -> put_flash(socket, :error, Messages.error(error))
    end
  end

  @doc "The human kept the agent's Draft `id`."
  @spec keep(socket(), String.t()) :: socket()
  def keep(socket, id) do
    case with_comment(id, &Reviewing.keep_draft/1) do
      {:ok, _comment} -> Threads.load(socket, socket.assigns.session)
      {:error, error} -> put_flash(socket, :error, Messages.error(error))
    end
  end

  @doc "The human discarded the Draft `id`."
  @spec discard(socket(), String.t()) :: socket()
  def discard(socket, id) do
    case with_comment(id, &Reviewing.discard_draft/1) do
      :ok -> Threads.load(socket, socket.assigns.session)
      {:error, error} -> put_flash(socket, :error, Messages.error(error))
    end
  end

  @doc "The human starts a reply Draft in the Thread `id` already on the Forge."
  @spec reply_in_forge(socket(), String.t()) :: socket()
  def reply_in_forge(socket, id), do: assign(socket, replying: id, composer: nil, editing: nil)

  @doc "The human gave up the reply."
  @spec cancel_reply(socket()) :: socket()
  def cancel_reply(socket), do: assign(socket, :replying, nil)

  @doc "The human saved their reply in the Thread `id` already on the Forge."
  @spec save_reply(socket(), String.t(), String.t()) :: socket()
  def save_reply(socket, id, body) do
    %{session: session, remote_threads: remote_threads} = socket.assigns
    remote = remote_threads.ok? && Enum.find(remote_threads.result, &(&1.id == id))
    {body, suggestion} = Reviewing.read_suggestion(body)

    with %RemoteThread{} <- remote,
         {:ok, _thread} <- Reviewing.reply_in_forge_thread(session, remote, body, suggestion) do
      socket |> assign(:replying, nil) |> Threads.load(session)
    else
      {:error, error} ->
        put_flash(socket, :error, Messages.error(error))

      _gone ->
        put_flash(socket, :error, "that Thread is no longer on the Pull Request")
    end
  end

  # A Comment the page still shows may be gone (discarded in another view): the id comes from
  # the browser, so a missing one is an answer and not a crash.
  defp with_comment(id, action) do
    case Reviewing.get_comment(id) do
      {:ok, comment} -> action.(comment)
      {:error, _not_found} -> {:error, "that Comment is no longer there"}
    end
  end
end
