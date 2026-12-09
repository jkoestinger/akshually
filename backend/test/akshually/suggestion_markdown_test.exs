defmodule Akshually.SuggestionMarkdownTest do
  # What a Comment's markdown says and what a suggestion fence in it means, ported from the
  # Rust core's `NewComment::from_markdown` and `to_markdown`.
  use ExUnit.Case, async: true

  alias Akshually.Reviewing.SuggestionMarkdown

  test "the first closed suggestion fence is the suggestion, taken out of the body" do
    written =
      "Keep the old names:\n\n```suggestion\nfn b() {}\nfn c() {}\n```\n\nThey're used elsewhere.\n"

    assert SuggestionMarkdown.read(written) ==
             {"Keep the old names:\n\nThey're used elsewhere.\n", "fn b() {}\nfn c() {}\n"}
  end

  test "markdown without a suggestion fence is kept whole" do
    written = "Use this:\n\n```rust\nfn b() {}\n```\n"
    assert SuggestionMarkdown.read(written) == {written, nil}
  end

  test "an unclosed suggestion fence is no suggestion" do
    written = "Use this:\n\n```suggestion\nfn b() {}\n"
    assert SuggestionMarkdown.read(written) == {written, nil}
  end

  test "a comment with a suggestion is written as markdown that reads back the same" do
    written = SuggestionMarkdown.write("Name it.", "    okta();\n")

    assert written == "Name it.\n\n```suggestion\n    okta();\n```\n"
    assert SuggestionMarkdown.read(written) == {"Name it.", "    okta();\n"}
  end

  test "a suggestion holding a fence is written inside a longer one" do
    code = "/// ```\n/// okta();\n/// ```\n"
    written = SuggestionMarkdown.write("Quote it.", code)

    assert written =~ "\n````suggestion\n"
    assert SuggestionMarkdown.read(written) == {"Quote it.", code}
  end

  test "a comment without a suggestion is written as its body" do
    assert SuggestionMarkdown.write("Use this.", nil) == "Use this."
  end
end
