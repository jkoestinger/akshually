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
      "Makefile" => "all:\n\techo x",
      "a.vue" => ~s|<template><div class="x">{{ msg }}</div></template>|,
      "a.svelte" => ~s|<script>let x = "a";</script><p>{x}</p>|,
      "a.astro" => ~s|---\nconst title = "x";\n---\n<h1>{title}</h1>|,
      "a.xml" => ~s|<root attr="x">y</root>|,
      "a.graphql" => ~s|type User { id: ID! }|,
      "a.prisma" => ~s|model User { id Int @id }|,
      "a.mdx" => "# Title\n\n<Alert>hello</Alert>",
      "a.nix" => ~s|{ pkgs }: pkgs.mkShell { name = "x"; }|,
      "a.hcl" => ~s|variable "x" { default = "y" }|,
      "a.tf" => ~s|resource "aws_s3_bucket" "b" { bucket = "x" }|,
      "CMakeLists.txt" => ~s|cmake_minimum_required(VERSION 3.20)|,
      "a.ini" => "[section]\nkey = value",
      "a.proto" => ~s|message User { string name = 1; }|,
      "nginx.conf" => "server { listen 80; }",
      "a.diff" => "+added line\n-removed line",
      "a.fish" => ~s|set x "hello"|,
      "a.ps1" => ~s|$x = "hello"|,
      "Justfile" => ~s|build:\n    echo "x"|,
      ".gitignore" => "*.log\n/dist/",
      ".editorconfig" => "[*.ex]\nindent_size = 2"
    }

    for {path, snippet} <- snippets do
      lines = Highlight.lines(path, snippet <> "\n")
      assert lines != []

      for {line, index} <- Enum.with_index(lines), String.trim(line) != "" do
        assert line =~ ~s(<span class="l-), "#{path} line #{index + 1} is not coloured: #{line}"
      end
    end
  end

  test "colours template, TypeScript script, and style sections in a Vue file" do
    vue = """
    <template>
      <div class="greeting">{{ message }}</div>
    </template>

    <script setup lang="ts">
    const message: string = "hello";
    </script>

    <style>
    .greeting {
      color: red;
    }
    </style>
    """

    lines = Highlight.lines("App.vue", vue)

    assert Enum.at(lines, 1) =~ ~s(<span class="l-)
    assert Enum.at(lines, 5) =~ ~s(<span class="l-keyword)
    assert Enum.at(lines, 5) =~ ~s(<span class="l-type)
    assert Enum.at(lines, 5) =~ ~s(<span class="l-string)
    assert Enum.at(lines, 10) =~ ~s(<span class="l-property)
  end

  test "shows a text too large to colour plain" do
    big = String.duplicate("let a = 1;\n", 100_000)

    assert [first | _] = Highlight.lines("a.rs", big)
    assert first == "let a = 1;"
  end
end
