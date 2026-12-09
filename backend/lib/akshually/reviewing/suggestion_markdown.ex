defmodule Akshually.Reviewing.SuggestionMarkdown do
  @moduledoc """
  A Comment's markdown and the code suggestion it may hold, as on GitHub: the first closed
  ```` ```suggestion ```` fence is the suggestion, and the rest is the body. Ported from the
  Rust core's `NewComment::from_markdown` and `to_markdown`.
  """

  @doc """
  Reads what someone wrote: `{body, suggestion}`, with `suggestion` `nil` when there is no
  closed suggestion fence (the markdown is then the body, whole).
  """
  @spec read(String.t()) :: {String.t(), String.t() | nil}
  def read(text) do
    lines = String.split(text, ~r/(?<=\n)/, trim: true)

    case find_fence(lines) do
      nil ->
        {text, nil}

      {open, close} ->
        before = lines |> Enum.take(open) |> Enum.join() |> String.trim_trailing()
        after_fence = lines |> Enum.drop(close + 1) |> Enum.join() |> String.trim_leading()
        code = lines |> Enum.slice((open + 1)..(close - 1)//1) |> Enum.join()
        body = [before, after_fence] |> Enum.reject(&(&1 == "")) |> Enum.join("\n\n")
        {body, code}
    end
  end

  @doc "The markdown its author would have written, which `read/1` reads back."
  @spec write(String.t(), String.t() | nil) :: String.t()
  def write(body, nil), do: body

  def write(body, code) do
    code = if code == "" or String.ends_with?(code, "\n"), do: code, else: code <> "\n"
    fence = String.duplicate("`", max(longest_run(code), 2) + 1)
    "#{String.trim_trailing(body)}\n\n#{fence}suggestion\n#{code}#{fence}\n"
  end

  # The indices of the first suggestion fence line and the line that closes it, if it closes.
  defp find_fence(lines) do
    indexed = Enum.with_index(lines)

    Enum.find_value(indexed, fn {line, open} ->
      with {ticks, "suggestion"} <- fence(line),
           {_line, close} <- Enum.find(indexed, &closes?(&1, open, ticks)) do
        {open, close}
      else
        _no_fence_here -> nil
      end
    end)
  end

  # Whether the line at `at` closes the fence of `ticks` opened at `open`: as many ticks, no info.
  defp closes?({line, at}, open, ticks) do
    case fence(line) do
      {closing, ""} -> at > open and byte_size(closing) >= byte_size(ticks)
      _other -> false
    end
  end

  # A backtick fence line's ticks and info string.
  defp fence(line) do
    line = String.trim(line)
    rest = String.trim_leading(line, "`")
    ticks = String.slice(line, 0, byte_size(line) - byte_size(rest))
    if byte_size(ticks) >= 3, do: {ticks, String.trim(rest)}, else: nil
  end

  defp longest_run(code) do
    ~r/`+/
    |> Regex.scan(code)
    |> Enum.map(fn [run] -> byte_size(run) end)
    |> Enum.max(fn -> 0 end)
  end
end
