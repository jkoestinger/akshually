defmodule AkshuallyWeb.SessionLive.Searching do
  @moduledoc """
  Search in the Session's page: the state of the search field (the query, the matches, which
  one the human is on) and what it makes the file components show.

  The matches are found on the server, in the Changeset's lines, so a file that is not
  rendered yet, or is folded, still counts. Each file component is told only the marks of its
  own lines (`:match` or `:current`), and only when they changed. A file shown as Rendered is
  searched in its source lines, as its diff is covered; the others in their diff.
  """

  import Phoenix.Component, only: [assign: 3]

  alias Akshually.Search
  alias AkshuallyWeb.SessionLive.FileDiff

  @typedoc "What the page knows of a search: the query, its matches, the current one and the marks."
  @type t :: %{
          query: String.t(),
          matches: [%{path: String.t(), index: non_neg_integer(), start: non_neg_integer()}],
          current: non_neg_integer() | nil,
          marks: %{String.t() => %{non_neg_integer() => :match | :current}}
        }

  @type socket :: Phoenix.LiveView.Socket.t()

  @doc "Opens the search field, with what was searched for last."
  @spec open(socket()) :: socket()
  def open(socket) do
    case socket.assigns.search do
      nil -> socket |> assign(:search, new("")) |> refresh()
      _open -> socket
    end
  end

  @doc "Closes the search field and clears every mark."
  @spec close(socket()) :: socket()
  def close(socket) do
    search = socket.assigns.search

    socket
    |> assign(:search, nil)
    |> tell_files(search && search.marks, %{})
  end

  @doc "Searches for `query`, going to its first match."
  @spec query(socket(), String.t()) :: socket()
  def query(socket, query) do
    socket |> assign(:search, %{(socket.assigns.search || new("")) | query: query}) |> refresh()
  end

  @doc "Goes to the next or previous match."
  @spec step(socket(), :next | :previous) :: socket()
  def step(%{assigns: %{search: %{matches: matches} = search}} = socket, direction) do
    current = Search.step(length(matches), search.current, direction)
    update_marks(socket, %{search | current: current})
  end

  def step(socket, _direction), do: socket

  @doc "Finds the matches again, after the query or what is searched changed."
  @spec refresh(socket()) :: socket()
  def refresh(%{assigns: %{search: nil}} = socket), do: socket

  def refresh(%{assigns: %{search: search}} = socket) do
    matches = Search.find(searched(socket), search.query)
    current = if matches == [], do: nil, else: 0
    update_marks(socket, %{search | matches: matches, current: current})
  end

  @doc "The path of the file the current match is in, if there is one."
  @spec current_path(socket()) :: String.t() | nil
  def current_path(%{assigns: %{search: %{matches: matches, current: current}}})
      when is_integer(current),
      do: Enum.at(matches, current).path

  def current_path(_socket), do: nil

  @doc "What the search field says about the matches."
  @spec count_label(t()) :: String.t() | nil
  def count_label(%{query: ""}), do: nil
  def count_label(%{matches: []}), do: "No matches"

  def count_label(%{matches: matches, current: current}),
    do: "#{current + 1} of #{length(matches)}"

  defp new(query), do: %{query: query, matches: [], current: nil, marks: %{}}

  defp update_marks(socket, search) do
    marks = marks(search)

    socket
    |> assign(:search, %{search | marks: marks})
    |> tell_files(socket.assigns.search.marks, marks)
  end

  defp marks(%{matches: matches, current: current}) do
    matches
    |> Enum.with_index()
    |> Enum.reduce(%{}, fn {match, at}, marks ->
      kind = if at == current, do: :current, else: :match
      Map.update(marks, match.path, %{match.index => kind}, &put_mark(&1, match.index, kind))
    end)
  end

  # A line holding the current match is current, whatever else matches on it.
  defp put_mark(lines, index, :match), do: Map.put_new(lines, index, :match)
  defp put_mark(lines, index, :current), do: Map.put(lines, index, :current)

  defp tell_files(socket, before, now) do
    before = before || %{}

    for path <- Enum.uniq(Map.keys(before) ++ Map.keys(now)),
        Map.get(before, path) != Map.get(now, path) do
      Phoenix.LiveView.send_update(FileDiff, id: "file-" <> path, marks: Map.get(now, path, %{}))
    end

    socket
  end

  # The files whose lines are searched, as `%{path, lines}`: each in the order of the
  # Changeset, a Rendered one by its source lines, the others by their diff.
  defp searched(%{assigns: %{rendered: rendered, changeset: %{ok?: true, result: changeset}}}) do
    for file <- changeset.files do
      case Map.fetch(rendered, file.path) do
        {:ok, %{lines: lines}} ->
          %{path: file.path, lines: Enum.map(lines, &%{kind: :context, text: &1})}

        :error ->
          file
      end
    end
  end

  defp searched(_socket), do: []
end
