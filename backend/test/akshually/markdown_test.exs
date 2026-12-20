defmodule Akshually.MarkdownTest do
  use ExUnit.Case, async: true

  alias Akshually.Markdown

  describe "to_html/1 never runs scripts or loads remote content" do
    test "drops script, iframe and style elements" do
      html =
        Markdown.to_html(
          "<script>alert(1)</script>\n\n<iframe src=\"http://evil/\"></iframe>\n\n<style>a{}</style>\n\ntext <script>x()</script>"
        )

      refute html =~ "<script"
      refute html =~ "<iframe"
      refute html =~ "<style"
    end

    test "replaces images, however written, by their alt text" do
      html =
        Markdown.to_html("""
        ![logo](http://evil/a.png) and <img src="http://evil/b.png"> and ![ref][r]

        <img src="http://evil/c.png" onerror="alert(1)">

        [r]: http://evil/d.png
        """)

      refute html =~ "<img"
      refute html =~ "evil/"
      assert html =~ "logo"
    end

    test "drops event handlers and javascript links" do
      html = Markdown.to_html(~s{[x](javascript:alert(1)) <a href="x" onclick="y()">z</a>})

      refute html =~ "javascript:"
      refute html =~ "onclick"
    end

    test "keeps ordinary markdown" do
      html = Markdown.to_html("# Title\n\n*em* and `code` and [a link](https://example.com)")

      assert html =~ "<h1>Title</h1>"
      assert html =~ "<em>em</em>"
      assert html =~ ~s(href="https://example.com")
    end

    test "renders fenced mermaid blocks as escaped language-mermaid code and drops surrounding HTML" do
      markdown = """
      <script>alert('before')</script>

      ```mermaid
      graph TD
        A["<script>alert('inside')</script>"] --> B["<img src=x onerror=alert(1)>"]
      ```

      <img src="http://evil/after.png" onerror="alert('after')">
      """

      html = Markdown.to_html(markdown)

      assert html =~ ~s(<pre><code class="language-mermaid">)
      assert html =~ "--&gt;"
      assert html =~ "&lt;script&gt;alert"
      refute html =~ "<script"
      refute html =~ "<img"
      refute html =~ "evil/"
    end
  end

  describe "blocks/1" do
    test "splits into blocks with the source lines each covers" do
      blocks =
        Markdown.blocks("# Title\n\nSome text\nover two lines\n\n```rust\nfn x() {}\n```\n")

      assert [{1, 1}, {3, 4}, {6, 8}] = Enum.map(blocks, &{&1.first, &1.last})
      assert hd(blocks).html =~ "<h1>Title</h1>"
    end

    test "gives each list item a block, numbered as it was in its list" do
      blocks = Markdown.blocks("1. one\n2. two\n3. three\n")

      assert [{1, 1}, {2, 2}, {3, 3}] = Enum.map(blocks, &{&1.first, &1.last})
      assert Enum.at(blocks, 1).html =~ ~s(start="2")
      assert Enum.at(blocks, 1).html =~ "two"
    end

    test "has no blocks for no text" do
      assert Markdown.blocks("") == []
    end
  end
end
