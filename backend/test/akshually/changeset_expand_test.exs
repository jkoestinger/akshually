defmodule Akshually.ChangesetExpandTest do
  use ExUnit.Case, async: true

  alias Akshually.Changeset

  defp coloured_file(diff, old_text, new_text) do
    changeset = %{
      Changeset.parse(diff)
      | read: fn
          :old, _ -> old_text
          :new, _ -> new_text
        end
    }

    [file] = changeset.files
    {:ok, coloured} = Changeset.colour(changeset, file.path)
    coloured
  end

  defp sample_two_hunk_file do
    old_lines = for n <- 1..80, do: "def line_#{n}, do: #{n}"

    # Insert 2 extra lines at line 30 so old/new line numbers diverge in the second and trailing gaps.
    new_lines =
      old_lines
      |> List.replace_at(29, "def line_30, do: :changed")
      |> List.insert_at(30, "def extra_a, do: :a")
      |> List.insert_at(31, "def extra_b, do: :b")
      |> List.replace_at(66, "def line_65, do: :changed")

    old_text = Enum.join(old_lines, "\n") <> "\n"
    new_text = Enum.join(new_lines, "\n") <> "\n"

    diff = """
    diff --git a/app.ex b/app.ex
    --- a/app.ex
    +++ b/app.ex
    @@ -27,7 +27,9 @@
     def line_27, do: 27
     def line_28, do: 28
     def line_29, do: 29
    -def line_30, do: 30
    +def line_30, do: :changed
    +def extra_a, do: :a
    +def extra_b, do: :b
     def line_31, do: 31
     def line_32, do: 32
     def line_33, do: 33
    @@ -62,7 +64,7 @@
     def line_62, do: 62
     def line_63, do: 63
     def line_64, do: 64
    -def line_65, do: 65
    +def line_65, do: :changed
     def line_66, do: 66
     def line_67, do: 67
     def line_68, do: 68
    """

    coloured_file(diff, old_text, new_text)
  end

  describe "gaps/1" do
    test "computes gaps above the first hunk, between hunks, and after the last hunk with old/new offsets" do
      file = sample_two_hunk_file()

      assert Changeset.gaps(file) == %{
               0 => %{id: 0, kind: :above, old_start: 1, new_start: 1, count: 26},
               1 => %{id: 1, kind: :between, old_start: 34, new_start: 36, count: 28},
               :trailing => %{
                 id: :trailing,
                 kind: :trailing,
                 old_start: 69,
                 new_start: 71,
                 count: 12
               }
             }
    end

    test "omits gap above first hunk when it starts at line 1 and omits 0-line gaps between hunks" do
      lines = for n <- 1..10, do: "line #{n}"
      text = Enum.join(lines, "\n") <> "\n"

      diff = """
      diff --git a/a.txt b/a.txt
      --- a/a.txt
      +++ b/a.txt
      @@ -1,5 +1,5 @@
       line 1
      -line 2
      +line 2b
       line 3
       line 4
       line 5
      @@ -6,5 +6,5 @@
       line 6
       line 7
      -line 8
      +line 8b
       line 9
       line 10
      """

      file = coloured_file(diff, text, text)

      assert Changeset.gaps(file) == %{}
    end

    test "returns no gaps for added, deleted, and binary files" do
      added_diff = """
      diff --git a/new.ex b/new.ex
      new file mode 100644
      --- /dev/null
      +++ b/new.ex
      @@ -0,0 +1,2 @@
      +one
      +two
      """

      deleted_diff = """
      diff --git a/old.ex b/old.ex
      deleted file mode 100644
      --- a/old.ex
      +++ /dev/null
      @@ -1,2 +0,0 @@
      -one
      -two
      """

      binary_diff = """
      diff --git a/img.png b/img.png
      Binary files a/img.png and b/img.png differ
      """

      assert Changeset.gaps(coloured_file(added_diff, "", "one\ntwo\n")) == %{}
      assert Changeset.gaps(coloured_file(deleted_diff, "one\ntwo\n", "")) == %{}
      assert Changeset.gaps(coloured_file(binary_diff, "", "")) == %{}
    end

    test "counts the single hidden line above a 0-count insertion after line 1 (@@ -1,0 +2 @@)" do
      old_text = "line 1\nline 2\n"
      new_text = "line 1\ninserted\nline 2\n"

      diff = """
      diff --git a/a.txt b/a.txt
      --- a/a.txt
      +++ b/a.txt
      @@ -1,0 +2 @@
      +inserted
      """

      file = coloured_file(diff, old_text, new_text)

      assert Changeset.gaps(file) == %{
               0 => %{id: 0, kind: :above, old_start: 1, new_start: 1, count: 1},
               :trailing => %{
                 id: :trailing,
                 kind: :trailing,
                 old_start: 2,
                 new_start: 3,
                 count: 1
               }
             }
    end

    test "counts all 5 hidden lines above a 0-count insertion after line 5 (@@ -5,0 +6,2 @@)" do
      old_lines = for n <- 1..8, do: "line #{n}"
      new_lines = List.insert_at(old_lines, 5, "extra 1") |> List.insert_at(6, "extra 2")
      old_text = Enum.join(old_lines, "\n") <> "\n"
      new_text = Enum.join(new_lines, "\n") <> "\n"

      diff = """
      diff --git a/a.txt b/a.txt
      --- a/a.txt
      +++ b/a.txt
      @@ -5,0 +6,2 @@
      +extra 1
      +extra 2
      """

      file = coloured_file(diff, old_text, new_text)

      assert Changeset.gaps(file) == %{
               0 => %{id: 0, kind: :above, old_start: 1, new_start: 1, count: 5},
               :trailing => %{
                 id: :trailing,
                 kind: :trailing,
                 old_start: 6,
                 new_start: 8,
                 count: 3
               }
             }
    end

    test "computes the exact gap before a 0-count second hunk" do
      old_lines = for n <- 1..12, do: "line #{n}"

      new_lines =
        old_lines
        |> List.replace_at(1, "line 2b")
        |> List.insert_at(10, "extra 1")
        |> List.insert_at(11, "extra 2")

      old_text = Enum.join(old_lines, "\n") <> "\n"
      new_text = Enum.join(new_lines, "\n") <> "\n"

      diff = """
      diff --git a/a.txt b/a.txt
      --- a/a.txt
      +++ b/a.txt
      @@ -1,3 +1,3 @@
       line 1
      -line 2
      +line 2b
       line 3
      @@ -10,0 +11,2 @@
      +extra 1
      +extra 2
      """

      file = coloured_file(diff, old_text, new_text)

      assert Changeset.gaps(file) == %{
               1 => %{id: 1, kind: :between, old_start: 4, new_start: 4, count: 7},
               :trailing => %{
                 id: :trailing,
                 kind: :trailing,
                 old_start: 11,
                 new_start: 13,
                 count: 2
               }
             }
    end
  end

  describe "expand_gap/4 and expand_lines/3" do
    test "expands 20 syntax-highlighted lines upward above the first hunk and keeps the @@ marker" do
      file = sample_two_hunk_file()

      expansions = Changeset.expand_gap(file, %{}, 0, :up)
      [first_hunk | rest] = Changeset.expand_lines(file, file.lines, expansions)

      assert first_hunk.kind == :hunk
      assert first_hunk.gap == 0
      assert first_hunk.remaining == 6
      refute first_hunk.directional?

      revealed = Enum.take(rest, 20)
      assert Enum.map(revealed, & &1.old) == Enum.to_list(7..26)
      assert Enum.map(revealed, & &1.new) == Enum.to_list(7..26)
      assert Enum.all?(revealed, &(&1.kind == :context and &1.expanded?))
      assert hd(revealed).html =~ ~s(<span class="l-keyword-function">def</span>)
    end

    test "reveals all remaining lines and removes the @@ marker when 20 or fewer remain above the first hunk" do
      file = sample_two_hunk_file()
      after_first = Changeset.expand_gap(file, %{}, 0, :up)

      expansions = Changeset.expand_gap(file, after_first, 0, :up)
      lines = Changeset.expand_lines(file, file.lines, expansions)

      refute match?(%{kind: :hunk}, hd(lines))
      top = Enum.take(lines, 26)
      assert Enum.map(top, & &1.old) == Enum.to_list(1..26)
      assert Enum.map(top, & &1.new) == Enum.to_list(1..26)
    end

    test "marks a between-hunk gap with more than 20 hidden lines as directional and expands 20 lines downward" do
      file = sample_two_hunk_file()

      initial = Changeset.expand_lines(file, file.lines, %{})
      hunk1 = Enum.find(initial, &(&1.kind == :hunk and &1.gap == 1))
      assert hunk1.remaining == 28
      assert hunk1.directional?

      expansions = Changeset.expand_gap(file, %{}, 1, :down)
      after_down = Changeset.expand_lines(file, file.lines, expansions)

      hunk1 = Enum.find(after_down, &(&1.kind == :hunk and &1.gap == 1))
      assert hunk1.remaining == 8
      refute hunk1.directional?

      expanded = Enum.filter(after_down, &Map.get(&1, :expanded?, false))
      assert Enum.map(expanded, & &1.old) == Enum.to_list(34..53)
      assert Enum.map(expanded, & &1.new) == Enum.to_list(36..55)
    end

    test "merges adjacent hunks and removes the @@ marker once a between-hunk gap reaches 0 hidden lines" do
      file = sample_two_hunk_file()
      after_down = Changeset.expand_gap(file, %{}, 1, :down)

      expansions = Changeset.expand_gap(file, after_down, 1, :up)
      merged = Changeset.expand_lines(file, file.lines, expansions)

      refute Enum.any?(merged, &(&1.kind == :hunk and Map.get(&1, :gap) == 1))
      expanded = Enum.filter(merged, &Map.get(&1, :expanded?, false))
      assert Enum.map(expanded, & &1.old) == Enum.to_list(34..61)
      assert Enum.map(expanded, & &1.new) == Enum.to_list(36..63)
    end

    test "expands trailing lines after the last hunk and removes the footer when 0 remain" do
      file = sample_two_hunk_file()

      footer = file |> Changeset.expand_lines(file.lines, %{}) |> List.last()
      assert footer.kind == :expand
      assert footer.gap == :trailing
      assert footer.remaining == 12

      expansions = Changeset.expand_gap(file, %{}, :trailing, :down)
      expanded = Changeset.expand_lines(file, file.lines, expansions)

      refute Enum.any?(expanded, &(&1.kind == :expand))
      tail = Enum.take(expanded, -12)
      assert Enum.map(tail, & &1.old) == Enum.to_list(69..80)
      assert Enum.map(tail, & &1.new) == Enum.to_list(71..82)
    end

    test "pairs expanded context lines on both sides and spans hunk and trailing bars in side_by_side/1" do
      file = sample_two_hunk_file()
      expansions = Changeset.expand_gap(file, %{}, 0, :up)

      rows = file |> Changeset.expand_lines(file.lines, expansions) |> Changeset.side_by_side()

      assert [{:full, %{kind: :hunk, gap: 0, remaining: 6}}, {left, right} | _] = rows
      assert left.kind == :context and left.expanded? and left.old == 7
      assert right.kind == :context and right.expanded? and right.new == 7
      assert {:full, %{kind: :expand, gap: :trailing, remaining: 12}} = List.last(rows)
    end
  end
end
