defmodule AkshuallyWeb.SessionLive.FileDiff.LayoutTest do
  use ExUnit.Case, async: true

  alias Akshually.Changeset.FileDiff
  alias AkshuallyWeb.SessionLive.FileDiff.Layout

  defp line(kind, text \\ "x", old \\ nil, new \\ nil) do
    %{kind: kind, text: text, old: old, new: new}
  end

  describe "large?/1" do
    test "is false at exactly 2,000 changed lines and true at 2,001" do
      at_limit = %FileDiff{path: "a.ex", lines: List.duplicate(line(:added), 2_000)}
      over_limit = %FileDiff{path: "a.ex", lines: List.duplicate(line(:removed), 2_001)}

      refute Layout.large?(at_limit)
      assert Layout.large?(over_limit)
    end

    test "does not count context or hunk lines towards the changed-line limit" do
      lines =
        List.duplicate(line(:added), 2_000) ++
          List.duplicate(line(:context), 500) ++
          [line(:hunk, "@@ -1,1 +1,1 @@")]

      refute Layout.large?(%FileDiff{path: "a.ex", lines: lines})
    end

    test "is false at exactly 1 MiB of line text and true at 1 MiB + 1 byte" do
      mib = 1024 * 1024
      at_limit = %FileDiff{path: "a.ex", lines: [line(:context, String.duplicate("a", mib))]}

      over_limit = %FileDiff{
        path: "a.ex",
        lines: [line(:context, String.duplicate("a", mib + 1))]
      }

      refute Layout.large?(at_limit)
      assert Layout.large?(over_limit)
    end
  end

  describe "start_folded?/2" do
    test "starts folded when generated, viewed, or large, and unfolded otherwise" do
      normal = %FileDiff{path: "a.ex", lines: [line(:added)]}
      generated = %FileDiff{path: "mix.lock", generated?: true, lines: [line(:added)]}
      large = %FileDiff{path: "big.ex", lines: List.duplicate(line(:added), 2_001)}

      refute Layout.start_folded?(normal, false)
      assert Layout.start_folded?(normal, true)
      assert Layout.start_folded?(generated, false)
      assert Layout.start_folded?(large, false)
    end
  end

  describe "state/3" do
    test "follows binary > rendered > waiting > shown precedence" do
      binary = %FileDiff{path: "img.png", binary?: true}
      text = %FileDiff{path: "doc.md", binary?: false}
      coloured = %{lines: []}
      rendered = %{blocks: [], removed: 0}

      assert Layout.state(binary, coloured, rendered) == "binary"
      assert Layout.state(text, nil, rendered) == "rendered"
      assert Layout.state(text, coloured, rendered) == "rendered"
      assert Layout.state(text, nil, nil) == "waiting"
      assert Layout.state(text, coloured, nil) == "shown"
    end
  end

  describe "markdown?/1" do
    test "recognises .md and .markdown case-insensitively and rejects binary files" do
      assert Layout.markdown?(%FileDiff{path: "README.md"})
      assert Layout.markdown?(%FileDiff{path: "NOTES.MD"})
      assert Layout.markdown?(%FileDiff{path: "docs/guide.Markdown"})
      refute Layout.markdown?(%FileDiff{path: "lib/app.ex"})
      refute Layout.markdown?(%FileDiff{path: "fake.md", binary?: true})
    end
  end

  describe "line_counts/1" do
    test "counts added and removed lines and ignores other line kinds" do
      file = %FileDiff{
        path: "a.ex",
        lines: [
          line(:hunk, "@@ -1,3 +1,4 @@"),
          line(:context, "keep", 1, 1),
          line(:removed, "old", 2, nil),
          line(:added, "new 1", nil, 2),
          line(:added, "new 2", nil, 3),
          line(:note, "\\ No newline at end of file"),
          line(:expand, "")
        ]
      }

      assert Layout.line_counts(file) == %{added: 2, removed: 1}
    end

    test "returns nil for binary files and files with no added or removed lines" do
      assert Layout.line_counts(%FileDiff{path: "img.png", binary?: true, lines: [line(:added)]}) ==
               nil

      assert Layout.line_counts(%FileDiff{path: "empty.txt", lines: []}) == nil

      assert Layout.line_counts(%FileDiff{
               path: "renamed.ex",
               lines: [line(:context, "same", 1, 1)]
             }) == nil
    end

    test "returns counts when only one side changed" do
      added_only = %FileDiff{path: "new.ex", status: :added, lines: [line(:added), line(:added)]}
      removed_only = %FileDiff{path: "old.ex", status: :deleted, lines: [line(:removed)]}

      assert Layout.line_counts(added_only) == %{added: 2, removed: 0}
      assert Layout.line_counts(removed_only) == %{added: 0, removed: 1}
    end
  end

  describe "marked/2" do
    test "attaches each line's 0-based Search mark or nil" do
      lines = [line(:context, "a", 1, 1), line(:added, "b", nil, 2), line(:removed, "c", 2, nil)]
      marks = %{0 => :match, 2 => :current}

      assert Enum.map(Layout.marked(lines, marks), & &1.mark) == [:match, nil, :current]
    end
  end

  describe "current/1" do
    test "returns the index holding :current, or nil when absent" do
      assert Layout.current(%{1 => :match, 4 => :current, 7 => :match}) == 4
      assert Layout.current(%{1 => :match, 7 => :match}) == nil
      assert Layout.current(%{}) == nil
    end
  end

  describe "block_mark/2" do
    test "maps 1-based block ranges to 0-based Search marks with current taking precedence over match" do
      block = %{first: 2, last: 4}

      assert Layout.block_mark(block, %{0 => :current, 4 => :current}) == nil
      assert Layout.block_mark(block, %{1 => :match}) == "match"
      assert Layout.block_mark(block, %{3 => :match}) == "match"
      assert Layout.block_mark(block, %{1 => :match, 2 => :current, 3 => :match}) == "current"
    end
  end

  describe "hits/2" do
    test "is false when the Session is closed" do
      assert Layout.hits(false, :full) == false
      assert Layout.hits(false, :since_last_round) == false
    end

    test "is :new_only when open in :since_last_round view" do
      assert Layout.hits(true, :since_last_round) == :new_only
    end

    test "is true when open in :full view" do
      assert Layout.hits(true, :full) == true
    end
  end

  describe "hit?/2" do
    test "is false for both sides when hits are disabled" do
      refute Layout.hit?(false, "old")
      refute Layout.hit?(false, "new")
    end

    test "allows only the new side when hits are :new_only" do
      refute Layout.hit?(:new_only, "old")
      assert Layout.hit?(:new_only, "new")
    end

    test "allows both sides when hits are enabled" do
      assert Layout.hit?(true, "old")
      assert Layout.hit?(true, "new")
    end
  end

  describe "side/1" do
    test "maps removed lines to old" do
      assert Layout.side(line(:removed, "a", 12, nil)) == "old"
    end

    test "maps added and context lines to new" do
      assert Layout.side(line(:added, "b", nil, 15)) == "new"
      assert Layout.side(line(:context, "c", 13, 16)) == "new"
    end

    test "returns nil for hunks and notes" do
      assert Layout.side(line(:hunk, "@@ -12,1 +15,1 @@")) == nil
      assert Layout.side(line(:note, "\\ No newline at end of file")) == nil
    end
  end

  describe "number/1" do
    test "returns the old line number for removed lines" do
      assert Layout.number(line(:removed, "a", 12, nil)) == 12
    end

    test "returns the new line number for added and context lines" do
      assert Layout.number(line(:added, "b", nil, 15)) == 15
      assert Layout.number(line(:context, "c", 13, 16)) == 16
    end

    test "returns nil for hunks and notes" do
      assert Layout.number(line(:hunk, "@@ -12,1 +15,1 @@")) == nil
      assert Layout.number(line(:note, "\\ No newline at end of file")) == nil
    end
  end

  describe "gutter/1" do
    test "formats 4-character padded line numbers and markers for diff lines" do
      assert Layout.gutter(line(:added, "a", nil, 7)) == "        7 +"
      assert Layout.gutter(line(:removed, "a", 42, nil)) == "  42      -"
      assert Layout.gutter(line(:context, "a", 100, 105)) == " 100  105  "
    end

    test "returns an empty string for hunk lines" do
      assert Layout.gutter(line(:hunk, "@@")) == ""
    end
  end

  describe "cell_gutter/2" do
    test "formats the single-side line number and marker for a side-by-side cell" do
      assert Layout.cell_gutter(line(:removed, "a", 42, nil), "old") == "  42 -"
      assert Layout.cell_gutter(line(:added, "a", nil, 7), "new") == "   7 +"
      assert Layout.cell_gutter(line(:context, "a", 100, 105), "old") == " 100  "
      assert Layout.cell_gutter(line(:context, "a", 100, 105), "new") == " 105  "
    end
  end

  describe "row_old/1" do
    test "returns the left cell's old line number" do
      left = line(:removed, "a", 4, nil)
      right = line(:added, "b", nil, 9)

      assert Layout.row_old({left, right}) == 4
    end

    test "returns nil for full rows or an empty left cell" do
      right = line(:added, "b", nil, 9)

      assert Layout.row_old({:full, line(:hunk, "@@")}) == nil
      assert Layout.row_old({nil, right}) == nil
    end
  end

  describe "row_new/1" do
    test "returns the right cell's new line number" do
      left = line(:removed, "a", 4, nil)
      right = line(:added, "b", nil, 9)

      assert Layout.row_new({left, right}) == 9
    end

    test "returns nil for full rows or an empty right cell" do
      left = line(:removed, "a", 4, nil)

      assert Layout.row_new({:full, line(:hunk, "@@")}) == nil
      assert Layout.row_new({left, nil}) == nil
    end
  end

  describe "whole_file_threads/1 and line_threads/1" do
    test "splits file Threads from line Threads" do
      threads = [
        %{id: "f1", kind: :file},
        %{id: "l1", kind: :lines, side: :new, end_line: 3},
        %{id: "r1", kind: :review},
        %{id: "f2", kind: :file}
      ]

      assert Enum.map(Layout.whole_file_threads(threads), & &1.id) == ["f1", "f2"]
      assert Enum.map(Layout.line_threads(threads), & &1.id) == ["l1"]
    end
  end

  describe "file_composer?/1" do
    test "is true only for a composer anchored to a whole file" do
      assert Layout.file_composer?(%{anchor: %{kind: :file, path: "a.ex"}})

      refute Layout.file_composer?(%{
               anchor: %{kind: :lines, path: "a.ex", side: :new, start: 1, end: 1}
             })

      refute Layout.file_composer?(nil)
    end
  end

  describe "after_numbers/3" do
    test "returns line Threads whose end_line matches the old or new number on their side" do
      threads = [
        %{id: "file", kind: :file, side: nil, end_line: nil},
        %{id: "old-5", kind: :lines, side: :old, end_line: 5},
        %{id: "new-5", kind: :lines, side: :new, end_line: 5},
        %{id: "new-8", kind: :lines, side: :new, end_line: 8}
      ]

      assert Enum.map(Layout.after_numbers(threads, 5, 8), & &1.id) == ["old-5", "new-8"]
      assert Layout.after_numbers(threads, nil, nil) == []
    end
  end

  describe "shown_above/3" do
    test "hides line Threads in Rendered view, shows all before lines load, and shows unplaced Threads otherwise" do
      threads = [
        %{id: "file", kind: :file, side: nil, end_line: nil},
        %{id: "placed-old", kind: :lines, side: :old, end_line: 2},
        %{id: "placed-new", kind: :lines, side: :new, end_line: 4},
        %{id: "unplaced", kind: :lines, side: :new, end_line: 99}
      ]

      coloured = %{
        lines: [
          line(:removed, "a", 2, nil),
          line(:added, "b", nil, 4)
        ]
      }

      assert Layout.shown_above(threads, coloured, %{blocks: []}) == []

      assert Enum.map(Layout.shown_above(threads, nil, nil), & &1.id) == [
               "placed-old",
               "placed-new",
               "unplaced"
             ]

      assert Enum.map(Layout.shown_above(threads, coloured, nil), & &1.id) == ["unplaced"]
    end
  end

  describe "composer_after?/2" do
    test "matches a line composer's end line on its side" do
      old_composer = %{anchor: %{path: "a.ex", side: :old, start: 3, end: 5}}
      new_composer = %{anchor: %{path: "a.ex", side: :new, start: 10, end: 12}}
      file_composer = %{anchor: %{kind: :file, path: "a.ex"}}

      assert Layout.composer_after?(old_composer, {5, 10})
      refute Layout.composer_after?(old_composer, {4, 5})
      assert Layout.composer_after?(new_composer, {5, 12})
      refute Layout.composer_after?(new_composer, {12, 11})
      refute Layout.composer_after?(file_composer, {5, 12})
      refute Layout.composer_after?(nil, {5, 12})
    end
  end

  describe "selected?/4" do
    test "is true for lines inside the composer's inclusive range on the matching path and side" do
      composer = %{anchor: %{path: "a.ex", side: :new, start: 10, end: 12}}

      refute Layout.selected?(composer, "a.ex", "new", 9)
      assert Layout.selected?(composer, "a.ex", "new", 10)
      assert Layout.selected?(composer, "a.ex", "new", 11)
      assert Layout.selected?(composer, "a.ex", "new", 12)
      refute Layout.selected?(composer, "a.ex", "new", 13)
    end

    test "is false for a different side, different path, nil line number, or nil composer" do
      composer = %{anchor: %{path: "a.ex", side: :new, start: 10, end: 12}}

      refute Layout.selected?(composer, "a.ex", "old", 11)
      refute Layout.selected?(composer, "other.ex", "new", 11)
      refute Layout.selected?(composer, "a.ex", "new", nil)
      refute Layout.selected?(nil, "a.ex", "new", 11)
    end
  end

  describe "line_selected?/3" do
    test "matches a diff line whose side and number fall within the composer's range" do
      composer = %{anchor: %{path: "a.ex", side: :new, start: 10, end: 12}}

      assert Layout.line_selected?(composer, "a.ex", line(:context, "x", 5, 11))
    end

    test "rejects a diff line on the wrong side or wrong path" do
      composer = %{anchor: %{path: "a.ex", side: :new, start: 10, end: 12}}

      refute Layout.line_selected?(composer, "a.ex", line(:removed, "x", 11, nil))
      refute Layout.line_selected?(composer, "other.ex", line(:added, "x", nil, 11))
    end
  end
end
