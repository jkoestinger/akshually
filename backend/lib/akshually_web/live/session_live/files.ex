defmodule AkshuallyWeb.SessionLive.Files do
  @moduledoc """
  Per-file colouring, Rendered view toggling, and file reveal for
  `AkshuallyWeb.SessionLive.Show`.
  """

  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView, only: [put_flash: 3, send_update: 2, start_async: 3]

  alias Akshually.Changeset
  alias AkshuallyWeb.SessionLive.FileDiff
  alias AkshuallyWeb.SessionLive.Searching
  alias AkshuallyWeb.SessionLive.Sections

  @typedoc "LiveView socket for the Session page."
  @type socket :: Phoenix.LiveView.Socket.t()

  @doc "Starts async syntax colouring for `path` if it is in the settled Changeset and not yet requested."
  @spec colour_file(socket(), String.t()) :: socket()
  def colour_file(socket, path) do
    %{changeset: changeset, requested: requested, generation: generation} = socket.assigns

    if settled?(changeset) and Sections.listed?(changeset.result, path) and
         not MapSet.member?(requested, path) do
      changeset = changeset.result

      socket
      |> assign(:requested, MapSet.put(requested, path))
      |> start_async({:colour, path}, fn -> {generation, Changeset.colour(changeset, path)} end)
    else
      socket
    end
  end

  @doc "Toggles the Rendered view of markdown file `path`, or starts rendering it asynchronously."
  @spec toggle_rendered(socket(), String.t()) :: socket()
  def toggle_rendered(socket, path) do
    %{changeset: changeset, rendered: rendered} = socket.assigns

    cond do
      Map.has_key?(rendered, path) ->
        send_update(FileDiff, id: "file-" <> path, rendered: nil)
        socket |> assign(:rendered, Map.delete(rendered, path)) |> Searching.refresh()

      settled?(changeset) and Sections.listed?(changeset.result, path) ->
        %{generation: generation} = socket.assigns
        changeset = changeset.result

        start_async(socket, {:render, path}, fn ->
          {generation, Changeset.rendered(changeset, path)}
        end)

      true ->
        socket
    end
  end

  @doc "Applies a completed async syntax-colouring result for `path` if its generation is still current."
  @spec coloured(socket(), String.t(), term()) :: socket()
  def coloured(socket, path, {:ok, {generation, {:ok, file}}}) do
    if generation == socket.assigns.generation,
      do: send_update(FileDiff, id: "file-" <> path, coloured: file)

    socket
  end

  def coloured(socket, path, _failed) do
    socket
    |> assign(:requested, MapSet.delete(socket.assigns.requested, path))
    |> put_flash(:error, "can't colour #{path}")
  end

  @doc "Applies a completed async markdown-rendering result for `path` if its generation is still current."
  @spec rendered(socket(), String.t(), term()) :: socket()
  def rendered(socket, path, {:ok, {generation, {:ok, rendered}}}) do
    if generation == socket.assigns.generation do
      send_update(FileDiff, id: "file-" <> path, rendered: rendered)

      socket
      |> assign(:rendered, Map.put(socket.assigns.rendered, path, rendered))
      |> Searching.refresh()
    else
      socket
    end
  end

  def rendered(socket, path, _failed) do
    put_flash(socket, :error, "can't render #{path}")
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
    send_update(FileDiff, id: "file-" <> path, folded: false)
    if socket.assigns.rendered[path], do: socket, else: colour_file(socket, path)
  end

  # The Changeset shown is the one chosen: while a new one loads, the old one is still on
  # screen, and nothing is made from it.
  defp settled?(changeset), do: changeset.ok? and !changeset.loading
end
