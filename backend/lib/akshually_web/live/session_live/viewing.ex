defmodule AkshuallyWeb.SessionLive.Viewing do
  @moduledoc """
  Ticking files as viewed in a Session's page, for `AkshuallyWeb.SessionLive.Show`.

  Which files are ticked is read with the Changeset (a tick of a file that changed is dropped
  then), and kept in `:viewed`, an async result of the set of paths. Ticking a file folds it,
  unticking unfolds it; the fold itself belongs to the file's component, so the human can
  fold and unfold a file by hand without touching its tick.
  """

  import Phoenix.Component, only: [assign: 3]

  alias Akshually.Reviewing
  alias AkshuallyWeb.SessionLive.FileDiff
  alias Phoenix.LiveView.AsyncResult

  @doc "Whether `path` is ticked, once the ticks are read."
  @spec viewed?(AsyncResult.t(), String.t()) :: boolean()
  def viewed?(%AsyncResult{ok?: true, result: paths}, path), do: MapSet.member?(paths, path)
  def viewed?(_loading_or_failed, _path), do: false

  @doc "Ticks `path` as viewed, or unticks it, and tells its component."
  @spec toggle(Phoenix.LiveView.Socket.t(), String.t()) :: Phoenix.LiveView.Socket.t()
  def toggle(socket, path) do
    case socket.assigns do
      %{changeset: %{ok?: true, loading: nil, result: changeset}, viewed: %{ok?: true} = viewed} ->
        if Enum.any?(changeset.files, &(&1.path == path)),
          do: toggle(socket, changeset, viewed, path),
          else: socket

      # While a Changeset loads, the ticks being read would overwrite this one.
      _not_loaded ->
        socket
    end
  end

  defp toggle(socket, changeset, viewed, path) do
    now = not MapSet.member?(viewed.result, path)

    paths =
      if now,
        do: mark(socket, changeset, path, viewed.result),
        else: unmark(socket, path, viewed.result)

    send_update(path, now)
    assign(socket, :viewed, AsyncResult.ok(viewed, paths))
  end

  defp mark(socket, changeset, path, paths) do
    :ok = Reviewing.mark_viewed(socket.assigns.session, changeset, path)
    MapSet.put(paths, path)
  end

  defp unmark(socket, path, paths) do
    :ok = Reviewing.unmark_viewed(socket.assigns.session, path)
    MapSet.delete(paths, path)
  end

  defp send_update(path, viewed?),
    do:
      Phoenix.LiveView.send_update(FileDiff,
        id: "file-" <> path,
        viewed?: viewed?,
        folded: viewed?
      )
end
