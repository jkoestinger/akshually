defmodule Akshually.SideBySideTest do
  use ExUnit.Case, async: true

  alias Akshually.Changeset

  defp rows(diff) do
    %{files: [file]} = Changeset.parse(diff)
    Changeset.side_by_side(file.lines)
  end

  defp texts(rows) do
    Enum.map(rows, fn
      {:full, line} -> {:full, line.text}
      {left, right} -> {left && left.text, right && right.text}
    end)
  end

  test "a context line is on both sides" do
    diff = """
    diff --git a/f b/f
    --- a/f
    +++ b/f
    @@ -1,2 +1,2 @@
     same
    -old
    +new
    """

    assert [{:full, %{kind: :hunk}}, {same_l, same_r}, {old, new}] = rows(diff)
    assert same_l.old == 1 and same_r.new == 1
    assert old.kind == :removed and new.kind == :added
  end

  test "removed lines sit across from the added lines that replace them, in order" do
    diff = """
    diff --git a/f b/f
    --- a/f
    +++ b/f
    @@ -1,3 +1,2 @@
    -a
    -b
    -c
    +x
    +y
    """

    assert [{:full, "@@ -1,3 +1,2 @@"}, {"a", "x"}, {"b", "y"}, {"c", nil}] = texts(rows(diff))
  end

  test "more added lines than removed leave the old side empty" do
    diff = """
    diff --git a/f b/f
    --- a/f
    +++ b/f
    @@ -1 +1,3 @@
    -a
    +x
    +y
    +z
    """

    assert [_hunk, {"a", "x"}, {nil, "y"}, {nil, "z"}] = texts(rows(diff))
  end

  test "a purely added or removed file has one empty side" do
    added = """
    diff --git a/f b/f
    new file mode 100644
    --- /dev/null
    +++ b/f
    @@ -0,0 +1,2 @@
    +one
    +two
    """

    assert [_hunk, {nil, "one"}, {nil, "two"}] = texts(rows(added))
  end

  test "a note about the missing newline spans both sides" do
    diff = """
    diff --git a/f b/f
    --- a/f
    +++ b/f
    @@ -1 +1 @@
    -a
    \\ No newline at end of file
    +b
    """

    assert [_hunk, {"a", nil}, {:full, "\\ No newline at end of file"}, {nil, "b"}] =
             texts(rows(diff))
  end
end
