defmodule Akshually.Highlight do
  @moduledoc """
  Syntax colours for the text of a file, one line of HTML markup per line of the text.

  The whole text of a side of a file is coloured at once, so a string or comment that
  starts above the lines the diff shows is still coloured where it continues. A token that
  spans lines is closed and reopened on each, so every line stands alone.

  The language comes from the path. A path with no language, a language whose parser is not
  a dependency, and a text too large to colour all come back plain. Every line is HTML-safe:
  either escaped text or Lumis's markup (`<span class="l-…">`), which the page styles with
  its own colours.
  """

  use Boundary, top_level?: true, deps: [], exports: []

  # Beyond these the colouring costs more than it is worth to the page.
  @max_bytes 512 * 1024
  @max_line_bytes 4096

  @doc """
  The lines of `text`, coloured by the language of `path`, as HTML.

  The last empty "line" after a final newline is not one.
  """
  @spec lines(Path.t(), String.t()) :: [String.t()]
  def lines(path, text) do
    text = String.replace(text, "\r\n", "\n")
    plain = text |> split() |> Enum.map(&escape/1)

    if colourable?(text) do
      coloured(path, text, length(plain)) || plain
    else
      plain
    end
  end

  defp split(""), do: []

  defp split(text) do
    text |> String.split("\n") |> drop_last_empty()
  end

  defp drop_last_empty(lines) do
    case List.last(lines) do
      "" -> Enum.drop(lines, -1)
      _ -> lines
    end
  end

  defp colourable?(text) do
    byte_size(text) <= @max_bytes and
      text |> :binary.split("\n", [:global]) |> Enum.all?(&(byte_size(&1) <= @max_line_bytes))
  end

  defp coloured(path, text, count) do
    case Lumis.Languages.guess(path, text) do
      "plaintext" -> nil
      language -> highlight(language, text, count)
    end
  end

  defp highlight(language, text, count) do
    with {:ok, html} <- Lumis.highlight(text, formatter: {:html_linked, language: language}),
         lines when length(lines) == count <- extract(html) do
      lines
    else
      _failed -> nil
    end
  end

  # Lumis wraps the lines as `<pre><code>` of `<span class="l-line" data-line="N">…</span>`
  # joined by newlines: the text of a line never holds a raw newline.
  defp extract(html) do
    html
    |> String.split("\n")
    |> Enum.map(&unwrap/1)
    |> drop_last_empty()
  end

  defp unwrap(line) do
    line
    |> String.replace(~r/^<pre[^>]*><code[^>]*>/, "")
    |> String.replace(~r/<\/code><\/pre>$/, "")
    |> String.replace(~r/^<span class="l-line" data-line="\d+">/, "")
    |> String.replace_suffix("</span>", "")
  end

  defp escape(text), do: text |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()
end
