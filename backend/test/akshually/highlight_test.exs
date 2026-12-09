defmodule Akshually.HighlightTest do
  use ExUnit.Case, async: true

  alias Akshually.Highlight

  test "colours each line of a file by the language of its path" do
    [line] = Highlight.lines("src/main.rs", "fn main() {}\n")

    assert line =~ ~s(<span class="l-keyword-function">fn</span>)
  end

  test "colours a multi-line string on every line it spans" do
    lines = Highlight.lines("a.rs", "let s = \"one\ntwo\nthree\";\n")

    assert Enum.at(lines, 1) =~ ~s(<span class="l-string">two</span>)
  end

  test "keeps a line per line of the text, without a last empty one" do
    assert length(Highlight.lines("a.rs", "let a = 1;\n\nlet b = 2;\n")) == 3
  end

  test "shows a language it does not know plain, escaped" do
    assert Highlight.lines("notes.unknownext", "a <b> & c\n") == ["a &lt;b&gt; &amp; c"]
  end

  test "covers the languages the Window names" do
    for path <-
          ~w(a.rs a.ex a.exs a.ts a.tsx a.js a.mjs a.py a.go a.json a.toml a.yaml a.md a.sh a.html a.css) do
      assert [line] = Highlight.lines(path, "x\n")
      assert is_binary(line)
    end

    assert [html] = Highlight.lines("a.json", ~s({"a": 1}\n))
    assert html =~ "<span"
  end

  test "shows a text too large to colour plain" do
    big = String.duplicate("let a = 1;\n", 100_000)

    assert [first | _] = Highlight.lines("a.rs", big)
    assert first == "let a = 1;"
  end
end
