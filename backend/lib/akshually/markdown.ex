defmodule Akshually.Markdown do
  @moduledoc """
  Markdown as safe HTML, for the Rendered view and for Comments.

  The text is parsed by MDEx (comrak). Raw HTML in it is left out, every image is replaced by
  its alt text, and what is left is sanitized again (no scripts, event handlers or
  `javascript:` links), so what comes out never runs a script or loads anything from
  outside. Links stay links; the page keeps the browser from following them.
  """

  use Boundary, top_level?: true, deps: [], exports: []

  alias MDEx.Document

  @extensions [table: true, strikethrough: true, tasklist: true, autolink: true]

  @type block :: %{html: String.t(), first: pos_integer(), last: pos_integer()}

  @doc "The safe HTML of the markdown `text`."
  @spec to_html(String.t()) :: String.t()
  def to_html(text), do: text |> parse() |> render()

  @doc """
  The top-level blocks of `text` as safe HTML, each with the (1-based) source lines it covers,
  so the Rendered view can tint the blocks that hold changed lines. A list is split into one
  block per item, so one changed item doesn't tint the whole list.
  """
  @spec blocks(String.t()) :: [block()]
  def blocks(text) do
    text |> parse() |> Map.fetch!(:nodes) |> Enum.flat_map(&split/1) |> Enum.map(&block/1)
  end

  defp parse(text) do
    text
    |> MDEx.parse_document!(extension: @extensions)
    |> MDEx.traverse_and_update(&without_image/1)
  end

  defp without_image(%MDEx.Image{} = image), do: %MDEx.Text{literal: alt(image.nodes)}
  defp without_image(node), do: node

  defp alt(nodes) do
    case nodes |> Enum.map_join(&plain/1) |> String.trim() do
      "" -> "image"
      alt -> alt
    end
  end

  defp plain(%MDEx.Text{literal: literal}), do: literal
  defp plain(%{nodes: nodes}) when is_list(nodes), do: Enum.map_join(nodes, &plain/1)
  defp plain(_node), do: ""

  defp split(%MDEx.List{nodes: items, start: start} = list) do
    items
    |> Enum.with_index()
    |> Enum.map(fn {item, at} -> %{list | nodes: [item], start: (start || 1) + at} end)
  end

  defp split(node), do: [node]

  defp block(node) do
    {first, last} = lines(node)
    %{html: render(%Document{nodes: [node]}), first: first, last: last}
  end

  # A list block holds one item, which knows its own lines better than the list does.
  defp lines(%MDEx.List{nodes: [item]}), do: lines(item)
  defp lines(%{sourcepos: %MDEx.Sourcepos{start: {first, _}, end: {last, _}}}), do: {first, last}

  defp render(document) do
    MDEx.to_html!(document, sanitize: Document.default_sanitize_options())
  end
end
