defmodule AkshuallyWeb.SessionLive.FileViewer do
  @moduledoc """
  Per-file state and `AkshuallyWeb.SessionLive.FileDiff` coordination for
  `AkshuallyWeb.SessionLive.Show`.

  Owns `:requested`, `:rendered`, and `:viewed` transitions, the settled-Changeset and
  listed-file guards, and every `Phoenix.LiveView.send_update/2` sent to a `FileDiff`
  component. Ticking a file as viewed folds it and unticking unfolds it; the fold itself
  belongs to `FileDiff`, so the human can fold and unfold a file by hand without touching
  its tick.
  """

  import Phoenix.Component, only: [assign: 2, assign: 3]
  import Phoenix.LiveView, only: [put_flash: 3, send_update: 2, start_async: 3]

  alias Akshually.Changeset
  alias Akshually.Forge
  alias Akshually.Reviewing
  alias AkshuallyWeb.SessionLive.FileDiff
  alias AkshuallyWeb.SessionLive.Searching
  alias Phoenix.LiveView.AsyncResult

  @typedoc "LiveView socket for the Session page."
  @type socket :: Phoenix.LiveView.Socket.t()

  @typedoc "Search line marks for one file, keyed by line index."
  @type marks :: %{optional(non_neg_integer()) => :match | :current}

  @doc "Initialises per-file colouring, Rendered, and expanded-line commentability assigns on `socket`."
  @spec init(socket(), Reviewing.Session.t() | nil) :: socket()
  def init(socket, session \\ nil) do
    assign(socket,
      requested: MapSet.new(),
      rendered: %{},
      comment_outside_hunks?: comment_outside_hunks?(session)
    )
  end

  defp comment_outside_hunks?(%{source: :local}), do: true

  defp comment_outside_hunks?(%{source: :pull_request, forge_host: host_name})
       when is_binary(host_name) do
    case Forge.host(host_name) do
      {:ok, host} -> Forge.comments_outside_hunks?(host)
      {:error, _reason} -> false
    end
  end

  defp comment_outside_hunks?(_session), do: false

  @doc "Clears Rendered views on `FileDiff` components and resets per-file assigns before a new Changeset arrives."
  @spec reset(socket()) :: socket()
  def reset(socket) do
    for {path, _rendered} <- socket.assigns.rendered,
        do: update_component(path, rendered: nil)

    assign(socket, requested: MapSet.new(), rendered: %{})
  end

  @doc "Returns the canonical `FileDiff` LiveComponent id for `path`."
  @spec component_id(String.t()) :: String.t()
  def component_id(path), do: "file-" <> path

  @doc "Returns whether `path` is listed among the files of `changeset`."
  @spec listed?(Changeset.t(), String.t()) :: boolean()
  def listed?(changeset, path), do: Enum.any?(changeset.files, &(&1.path == path))

  @doc "Returns whether `path` is ticked as viewed, once the ticks are loaded."
  @spec viewed?(AsyncResult.t(), String.t()) :: boolean()
  def viewed?(%AsyncResult{ok?: true, result: paths}, path), do: MapSet.member?(paths, path)
  def viewed?(_loading_or_failed, _path), do: false

  @doc "Returns the source lines of `path` when it is currently in its Rendered view, or `nil`."
  @spec rendered_lines(socket() | %{assigns: %{rendered: map()}}, String.t()) ::
          [String.t()] | nil
  def rendered_lines(%{assigns: %{rendered: rendered}}, path) do
    case Map.fetch(rendered, path) do
      {:ok, %{lines: lines}} -> lines
      :error -> nil
    end
  end

  @doc "Starts async syntax colouring for `path` if it is in the settled Changeset and not yet requested."
  @spec colour(socket(), String.t()) :: socket()
  def colour(socket, path) do
    %{changeset: changeset, requested: requested, generation: generation} = socket.assigns

    with {:ok, settled} <- settled_for_path(changeset, path),
         false <- MapSet.member?(requested, path) do
      socket
      |> assign(:requested, MapSet.put(requested, path))
      |> start_async({:colour, path}, fn -> {generation, Changeset.colour(settled, path)} end)
    else
      _skip -> socket
    end
  end

  @doc "Applies a completed async syntax-colouring result for `path` if its generation is still current."
  @spec coloured(socket(), String.t(), term()) :: socket()
  def coloured(socket, path, {:ok, {generation, {:ok, file}}}) do
    if generation == socket.assigns.generation,
      do: update_component(path, coloured: file)

    socket
  end

  def coloured(
        %{assigns: %{generation: current}} = socket,
        _path,
        {:ok, {generation, {:error, _reason}}}
      )
      when generation != current,
      do: socket

  def coloured(socket, path, _failed) do
    socket
    |> assign(:requested, MapSet.delete(socket.assigns.requested, path))
    |> put_flash(:error, "can't colour #{path}")
  end

  @doc "Toggles the Rendered view of markdown file `path`, or starts rendering it asynchronously."
  @spec toggle_rendered(socket(), String.t()) :: socket()
  def toggle_rendered(socket, path) do
    %{changeset: changeset, rendered: rendered} = socket.assigns

    if Map.has_key?(rendered, path) do
      update_component(path, rendered: nil)
      socket |> assign(:rendered, Map.delete(rendered, path)) |> Searching.refresh()
    else
      start_render(socket, changeset, path)
    end
  end

  defp start_render(socket, changeset, path) do
    case settled_for_path(changeset, path) do
      {:ok, settled} ->
        generation = socket.assigns.generation

        start_async(socket, {:render, path}, fn ->
          {generation, Changeset.rendered(settled, path)}
        end)

      :error ->
        socket
    end
  end

  @doc "Applies a completed async markdown-rendering result for `path` if its generation is still current."
  @spec rendered(socket(), String.t(), term()) :: socket()
  def rendered(socket, path, {:ok, {generation, {:ok, rendered}}}) do
    if generation == socket.assigns.generation do
      update_component(path, rendered: rendered)

      socket
      |> assign(:rendered, Map.put(socket.assigns.rendered, path, rendered))
      |> Searching.refresh()
    else
      socket
    end
  end

  def rendered(
        %{assigns: %{generation: current}} = socket,
        _path,
        {:ok, {generation, {:error, _reason}}}
      )
      when generation != current,
      do: socket

  def rendered(socket, path, _failed) do
    put_flash(socket, :error, "can't render #{path}")
  end

  @doc "Ticks `path` as viewed, or unticks it, and tells its `FileDiff` component."
  @spec toggle_viewed(socket(), String.t()) :: socket()
  def toggle_viewed(socket, path) do
    with {:ok, settled} <- settled_for_path(socket.assigns.changeset, path),
         %AsyncResult{ok?: true} = viewed <- socket.assigns.viewed do
      now = not MapSet.member?(viewed.result, path)

      paths =
        if now,
          do: mark_viewed(socket, settled, path, viewed.result),
          else: unmark_viewed(socket, path, viewed.result)

      update_component(path, viewed?: now, folded: now)
      assign(socket, :viewed, AsyncResult.ok(viewed, paths))
    else
      # While a Changeset loads, the ticks being read would overwrite this one.
      _not_ready -> socket
    end
  end

  @doc "Unfolds and colours the file containing the current Search match, if any."
  @spec reveal_match(socket()) :: socket()
  def reveal_match(socket) do
    case Searching.current_path(socket) do
      nil -> socket
      path -> reveal(socket, path)
    end
  end

  @doc "Unfolds and colours `path` when it is not currently in its Rendered view."
  @spec reveal(socket(), String.t()) :: socket()
  def reveal(socket, path) do
    update_component(path, folded: false)
    if socket.assigns.rendered[path], do: socket, else: colour(socket, path)
  end

  @doc "Pushes Search line marks for `path` to its `FileDiff` component."
  @spec mark(String.t(), marks()) :: :ok
  def mark(path, marks), do: update_component(path, marks: marks)

  # The Changeset shown is the one chosen: while a new one loads, the old one is still on
  # screen, and nothing is made from it.
  defp settled_for_path(%{ok?: true, loading: loading, result: changeset}, path)
       when loading in [nil, false] do
    if listed?(changeset, path), do: {:ok, changeset}, else: :error
  end

  defp settled_for_path(_changeset, _path), do: :error

  defp mark_viewed(socket, changeset, path, paths) do
    :ok = Reviewing.mark_viewed(socket.assigns.session, changeset, path)
    MapSet.put(paths, path)
  end

  defp unmark_viewed(socket, path, paths) do
    :ok = Reviewing.unmark_viewed(socket.assigns.session, path)
    MapSet.delete(paths, path)
  end

  defp update_component(path, assigns) do
    send_update(FileDiff, [{:id, component_id(path)} | assigns])
  end
end
