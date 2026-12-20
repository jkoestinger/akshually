defmodule AkshuallyWeb.SessionLive.Threads do
  @moduledoc """
  Thread loading (local and remote), single-pass local/remote projection and section
  partitioning, view placement, DOM ids, and Thread navigation for
  `AkshuallyWeb.SessionLive.Show`.
  """

  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView, only: [assign_async: 3, push_event: 3]

  alias Akshually.Changeset
  alias Akshually.Forge.RemoteThread
  alias Akshually.Reviewing
  alias Akshually.Reviewing.Session
  alias AkshuallyWeb.SessionLive.FileViewer
  alias AkshuallyWeb.SessionLive.Reloading
  alias Phoenix.LiveView.AsyncResult

  @typedoc "LiveView socket for the Session page."
  @type socket :: Phoenix.LiveView.Socket.t()

  @typedoc "Changeset view controlling whether old-side Threads are placed in the diff."
  @type view :: :full | :since_last_round | :whole_branch

  @typedoc "Inputs required to project local and remote Threads for a render or navigation step."
  @type projection_input :: %{
          required(:threads) => [map()],
          required(:remote_threads) => AsyncResult.t(),
          required(:replies) => [map()],
          required(:replying) => String.t() | nil,
          required(:session) => Session.t(),
          required(:view) => view(),
          optional(atom()) => term()
        }

  @typedoc "Single-pass Thread projection partitioned into General, Outdated, and per-file lists."
  @type projection :: %{
          general: [map()],
          outdated: [map()],
          by_file: %{optional(String.t()) => [map()]}
        }

  @doc """
  Reads the Threads of `session` again and holds both. The replies in Threads already on the
  Forge are held apart from the Threads: they are shown inside those.
  """
  @spec load(socket(), Session.t()) :: socket()
  def load(socket, session) do
    {replies, threads} = Enum.split_with(Reviewing.threads(session), & &1.forge_id)

    socket
    |> assign(:session, session)
    |> assign(:threads, threads)
    |> assign(:replies, replies)
    |> Reloading.settle()
  end

  @doc "Fetches the Forge's remote Threads for `session` in the format `assign_async/3` expects."
  @spec load_remote(Session.t()) ::
          {:ok, %{remote_threads: [RemoteThread.t()]}} | {:error, String.t()}
  def load_remote(session) do
    case Reviewing.remote_threads(session) do
      {:ok, threads} -> {:ok, %{remote_threads: threads}}
      {:error, message} -> {:error, message}
    end
  end

  @doc "Starts reloading remote Threads for a Pull Request Session; no-op for local Sessions."
  @spec reload_remote(socket()) :: socket()
  def reload_remote(%{assigns: %{session: %{source: :pull_request} = session}} = socket),
    do: assign_async(socket, :remote_threads, fn -> load_remote(session) end)

  def reload_remote(socket), do: socket

  @doc """
  Moves focus to the next or previous unresolved Thread from `from`, unfolding and colouring
  its file when it is a line Thread.
  """
  @spec visit(socket(), :next | :previous, String.t() | nil) :: socket()
  def visit(socket, direction, from) do
    %{changeset: changeset, visiting: visiting} = socket.assigns

    with true <- changeset.ok?,
         %{by_file: by_file} = project(socket.assigns),
         diff_threads = Enum.flat_map(changeset.result.files, &Map.get(by_file, &1.path, [])),
         visitable = visitable(diff_threads, changeset.result),
         %{} = thread <- thread_to_visit(visitable, direction, from, visiting) do
      id = dom_id(thread)

      socket
      |> assign(:visiting, id)
      |> reveal_thread(thread)
      |> push_event("visit_thread", %{id: id})
    else
      _nothing_to_visit -> socket
    end
  end

  defp reveal_thread(socket, %{kind: :lines, path: path}), do: FileViewer.reveal(socket, path)
  defp reveal_thread(socket, _file_thread), do: socket

  @doc """
  The Thread to go to from `from`, in `direction`, among `threads` (the ones the diff shows,
  in the order of the diff): `from` is the DOM id (`thread-<id>` or `remote-thread-<id>`) of
  the first unresolved Thread the human can see, at or below the top of the view, or `nil`.
  Going forward goes to it, unless it is where the last visit went (`visiting`), and then to
  the one after; going backward goes to the one before it. Both wrap round. `nil` when there
  is no Thread to go to.
  """
  @spec thread_to_visit([map()], :next | :previous, String.t() | nil, String.t() | nil) ::
          map() | nil
  def thread_to_visit([], _direction, _from, _visiting), do: nil

  def thread_to_visit(threads, direction, from, visiting) do
    at = if from, do: Enum.find_index(threads, &(dom_id(&1) == from))
    last = length(threads) - 1

    index =
      case {direction, at} do
        {:next, nil} -> 0
        {:next, at} -> if from == visiting, do: rem(at + 1, last + 1), else: at
        {:previous, nil} -> last
        {:previous, 0} -> last
        {:previous, at} -> at - 1
      end

    Enum.at(threads, index)
  end

  @doc """
  The unresolved Threads on files and lines of `changeset`, in the order of the diff: by file,
  whole-file Threads first, then by line. An Outdated Thread has no place in it, nor does a
  General one.
  """
  @spec visitable([map()], Changeset.t()) :: [map()]
  def visitable(threads, changeset) do
    order = changeset.files |> Enum.with_index() |> Map.new(fn {file, at} -> {file.path, at} end)

    threads
    |> Enum.filter(
      &(&1.kind in [:file, :lines] and not &1.outdated and is_nil(&1.resolved_by) and
          Map.has_key?(order, &1.path))
    )
    |> Enum.sort_by(&visit_order(&1, order))
  end

  defp visit_order(%{kind: :file} = thread, order),
    do: {order[thread.path], 0, 0, Map.get(thread, :number, 0)}

  defp visit_order(%{kind: :lines} = thread, order),
    do: {order[thread.path], 1, thread.start_line, Map.get(thread, :number, 0)}

  @doc "The id of the element a Thread is drawn in, which the browser scrolls to."
  @spec dom_id(map()) :: String.t()
  def dom_id(%RemoteThread{id: id}), do: "remote-thread-" <> id
  def dom_id(%{id: id}), do: "thread-" <> id

  @doc """
  Joins local Threads, reply Drafts, and loaded remote Threads once, then partitions them in
  a single pass into `:general`, `:outdated`, and `:by_file` (with view placement applied to
  diff Threads while General and Outdated stay unplaced).
  """
  @spec project(projection_input()) :: projection()
  def project(%{
        threads: threads,
        remote_threads: remote_threads,
        replies: replies,
        replying: replying,
        session: session,
        view: view
      }) do
    all = join_remote(remote_threads, replies, replying, session) ++ threads

    %{general: general, outdated: outdated, by_file: by_file} =
      Enum.reduce(all, %{general: [], outdated: [], by_file: %{}}, fn thread, acc ->
        partition_thread(thread, view, acc)
      end)

    %{
      general: Enum.reverse(general),
      outdated: Enum.reverse(outdated),
      by_file: Map.new(by_file, fn {path, list} -> {path, Enum.reverse(list)} end)
    }
  end

  @doc """
  The Threads the view shows in the diff. Threads are anchored in the Changeset since the
  Session base (or the whole of the work), so only their new-side lines are the same in the
  changes since the last Round and in the whole branch, whose old side is not the same code.
  """
  @spec placed([map()], view()) :: [map()]
  def placed(threads, :full), do: threads
  def placed(threads, view), do: Enum.filter(threads, &placed?(&1, view))

  @doc """
  Returns `editing` when one of `threads` holds the Comment being edited, or `nil` otherwise,
  so editing one Comment does not redraw every file.
  """
  @spec editing_in(String.t() | nil, [map()]) :: String.t() | nil
  def editing_in(nil, _threads), do: nil

  def editing_in(editing, threads) do
    if Enum.any?(threads, fn thread ->
         Enum.any?(editable_comments(thread), &(&1.id == editing))
       end),
       do: editing
  end

  defp join_remote(%{ok?: true, result: threads}, replies, replying, session) do
    replies_by_forge_id = Enum.group_by(replies, & &1.forge_id)
    repliable? = Reviewing.outcome(session) == nil

    for thread <- threads do
      thread_replies = Map.get(replies_by_forge_id, thread.id, [])
      drafts = Enum.flat_map(thread_replies, & &1.comments)
      resolution = Enum.find_value(thread_replies, & &1.forge_resolution)

      %{
        thread
        | drafts: drafts,
          replying?: thread.id == replying,
          repliable?: repliable?,
          resolution: resolution
      }
    end
  end

  defp join_remote(_loading_or_failed, _replies, _replying, _session), do: []

  defp partition_thread(%{outdated: true} = thread, _view, acc),
    do: %{acc | outdated: [thread | acc.outdated]}

  defp partition_thread(%{kind: :review} = thread, _view, acc),
    do: %{acc | general: [thread | acc.general]}

  defp partition_thread(%{kind: kind, path: path} = thread, view, acc)
       when kind in [:file, :lines] do
    if placed?(thread, view) do
      %{acc | by_file: Map.update(acc.by_file, path, [thread], &[thread | &1])}
    else
      acc
    end
  end

  defp partition_thread(_thread, _view, acc), do: acc

  defp placed?(_thread, :full), do: true
  defp placed?(thread, _other_view), do: thread.side != :old

  # A Thread already on the Forge holds the human's reply Drafts; the Forge's own Comments
  # can't be edited and have no id.
  defp editable_comments(%RemoteThread{drafts: drafts}), do: drafts
  defp editable_comments(thread), do: thread.comments
end
