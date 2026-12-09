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
    snippets = %{
      "a.rs" => ~s|fn main() { let s = "x"; }|,
      "a.ex" => ~s|defmodule A do\n  def a, do: "x"\nend|,
      "a.exs" => ~s|IO.puts("x")|,
      "a.ts" => ~s|const a: string = "x";|,
      "a.tsx" => ~s|const a = <div className="x" />;|,
      "a.js" => ~s|const a = "x";|,
      "a.mjs" => ~s|export const a = "x";|,
      "a.py" => ~s|def a():\n    return "x"|,
      "a.go" => ~s|func main() { a := "x" }|,
      "a.json" => ~s|{"a": 1}|,
      "a.toml" => ~s|[a]\nb = "x"|,
      "a.yaml" => ~s|a: "x"|,
      "a.md" => "# Title",
      "a.sh" => ~s|echo "x"|,
      "a.html" => ~s|<div class="x">y</div>|,
      "a.css" => "a { color: red; }",
      "a.c" => ~s|int main(void) { return 0; }|,
      "a.h" => ~s|int main(void);|,
      "a.cpp" => ~s|class A { int a = 1; };|,
      "a.java" => ~s|class A { String a = "x"; }|,
      "a.rb" => ~s|def a\n  "x"\nend|,
      "Dockerfile" => ~s|FROM alpine:3|,
      "a.sql" => ~s|SELECT a FROM b WHERE c = 1;|,
      "a.php" => ~s|<?php echo "x";|,
      "a.kt" => ~s|fun main() { val a = "x" }|,
      "a.swift" => ~s|let a = "x"|,
      "a.lua" => ~s|local a = "x"|,
      "a.cs" => ~s|class A { string a = "x"; }|,
      "a.scss" => "a { b { color: red; } }",
      "Makefile" => "all:\n\techo x"
    }

    for {path, snippet} <- snippets do
      assert [first | _] = Highlight.lines(path, snippet <> "\n")
      assert first =~ ~s(<span class="l-), "#{path} is not coloured"
    end
  end

  test "shows a text too large to colour plain" do
    big = String.duplicate("let a = 1;\n", 100_000)

    assert [first | _] = Highlight.lines("a.rs", big)
    assert first == "let a = 1;"
  end
end
