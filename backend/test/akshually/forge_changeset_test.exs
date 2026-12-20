defmodule Akshually.ForgeChangesetTest do
  # A Changeset that is not in a repository: a Forge's, with the lines of its patches and a
  # function to read each side's whole text.
  use ExUnit.Case, async: true

  alias Akshually.Changeset
  alias Akshually.Changeset.FileDiff
  alias Akshually.Forge.Fake
  alias Akshually.Reviewing.Anchor

  @patch Fake.lib_patch()

  defp forge_changeset(files) do
    texts = %{
      {:old, "lib.rs"} => "fn a() {}\nfn b() {}\n",
      {:new, "lib.rs"} => "fn a() {}\nfn b() { 1 }\nfn c() {}\n",
      {:new, "README.md"} => "# Title\n\nSome *words*.\n"
    }

    %Changeset{files: files, read: fn side, path -> Map.get(texts, {side, path}, "") end}
  end

  test "a warning git printed before the first file of a diff is not a file" do
    diff = "warning: something git wants said\ndiff --git a/a.txt b/a.txt\n@@ -1 +1 @@\n-x\n+y\n"

    parsed = Changeset.parse(diff)

    assert %Changeset{files: [%FileDiff{path: "a.txt"}]} = parsed
  end

  test "a patch is parsed into the lines of a diff" do
    lines = Changeset.parse_patch(@patch)

    assert Enum.map(lines, &{&1.kind, &1.old, &1.new}) == [
             {:hunk, nil, nil},
             {:context, 1, 1},
             {:removed, 2, nil},
             {:added, nil, 2},
             {:added, nil, 3}
           ]
  end

  test "a malformed hunk header skips lines until the next valid hunk header" do
    patch =
      Enum.join(
        [
          "@@ -1,1 +1,1 @@",
          "+first",
          "@@ -bad +bad @@",
          "+skipped",
          "@@ -10,1 +10,1 @@",
          "+second"
        ],
        "\n"
      )

    lines = Changeset.parse_patch(patch)

    assert Enum.map(lines, &{&1.kind, &1.text, &1.new}) == [
             {:hunk, "@@ -1,1 +1,1 @@", nil},
             {:added, "first", 1},
             {:hunk, "@@ -10,1 +10,1 @@", nil},
             {:added, "second", 10}
           ]
  end

  test "a unified diff hunk header is parsed into old and new start lines and counts" do
    result = Changeset.hunk_header("@@ -3,4 +5,6 @@ fn foo()")

    assert result == {:ok, %{old_start: 3, old_count: 4, new_start: 5, new_count: 6}}
  end

  test "a unified diff hunk header defaults omitted counts to 1" do
    result = Changeset.hunk_header("@@ -1 +2 @@")

    assert result == {:ok, %{old_start: 1, old_count: 1, new_start: 2, new_count: 1}}
  end

  test "a unified diff hunk header preserves explicit 0 counts" do
    added_result = Changeset.hunk_header("@@ -0,0 +1,3 @@")
    deleted_result = Changeset.hunk_header("@@ -1 +0,0 @@")

    assert added_result == {:ok, %{old_start: 0, old_count: 0, new_start: 1, new_count: 3}}
    assert deleted_result == {:ok, %{old_start: 1, old_count: 1, new_start: 0, new_count: 0}}
  end

  test "a line that is not a hunk header fails to parse" do
    result = Changeset.hunk_header("not a hunk")

    assert result == :error
  end

  test "a file the Forge can't give is an error when coloured" do
    file = %FileDiff{path: "lib.rs", status: :modified, lines: Changeset.parse_patch(@patch)}
    failing = %Changeset{files: [file], read: fn _side, _path -> {:error, "lib.rs is gone"} end}

    result = Changeset.colour(failing, "lib.rs")

    assert result == {:error, "lib.rs is gone"}
  end

  test "a file the Forge can't give is an error when rendered" do
    file = %FileDiff{path: "lib.rs", status: :modified, lines: Changeset.parse_patch(@patch)}
    failing = %Changeset{files: [file], read: fn _side, _path -> {:error, "lib.rs is gone"} end}

    result = Changeset.rendered(failing, "lib.rs")

    assert result == {:error, "lib.rs is gone"}
  end

  test "a file is coloured from the whole text of each side, read when asked" do
    file = %FileDiff{path: "lib.rs", lines: Changeset.parse_patch(@patch)}

    {:ok, coloured} = Changeset.colour(forge_changeset([file]), "lib.rs")

    htmls = for line <- coloured.lines, line.kind != :hunk, do: line.html
    assert length(htmls) == 4
    assert Enum.any?(htmls, &(&1 =~ "<span" and &1 =~ "fn"))
    assert Enum.all?(htmls, &(not String.contains?(&1, "\n")))
  end

  test "a Changeset with a Forge reader is recognised as a Forge Changeset" do
    changeset = forge_changeset([])

    assert Changeset.forge?(changeset)
  end

  test "a Changeset without a Forge reader is not a Forge Changeset" do
    local_changeset = %Changeset{}

    refute Changeset.forge?(local_changeset)
  end

  test "a side's whole text is read from the Forge reader" do
    file = %FileDiff{path: "lib.rs", lines: Changeset.parse_patch(@patch)}
    changeset = forge_changeset([file])

    result = Changeset.side_text(changeset, file, :old)

    assert result == {:ok, "fn a() {}\nfn b() {}\n"}
  end

  test "asking for the old side of an added file reports that the side does not exist" do
    added = %FileDiff{path: "new.rs", status: :added, lines: []}
    changeset = forge_changeset([added])

    result = Changeset.side_text(changeset, added, :old)

    assert result == {:error, {:no_side, "new.rs has no old side"}}
  end

  test "asking for the new side of a deleted file reports that the side does not exist" do
    deleted = %FileDiff{path: "old.rs", status: :deleted, lines: []}
    changeset = forge_changeset([deleted])

    result = Changeset.side_text(changeset, deleted, :new)

    assert result == {:error, {:no_side, "old.rs has no new side"}}
  end

  test "a Forge read failure is returned directly from side_text/3" do
    file = %FileDiff{path: "lib.rs", lines: Changeset.parse_patch(@patch)}
    failing = %Changeset{files: [file], read: fn _side, _path -> {:error, "lib.rs is gone"} end}

    result = Changeset.side_text(failing, file, :old)

    assert result == {:error, "lib.rs is gone"}
  end

  test "an Anchor's excerpt is read from the Forge Changeset's whole text" do
    file = %FileDiff{path: "lib.rs", lines: Changeset.parse_patch(@patch)}
    changeset = forge_changeset([file])

    result =
      Anchor.excerpt_in(
        changeset,
        %{kind: :lines, path: "lib.rs", side: :new, start: 2, end: 3}
      )

    assert result == {:ok, "fn b() { 1 }\nfn c() {}\n"}
  end

  test "anchoring on a missing side returns a plain error message" do
    added = %FileDiff{path: "new.rs", status: :added, lines: []}
    changeset = forge_changeset([added])

    result =
      Anchor.excerpt_in(
        changeset,
        %{kind: :lines, path: "new.rs", side: :old, start: 1, end: 1}
      )

    assert result == {:error, "new.rs has no old side"}
  end

  test "a malformed hunk header in a Forge Changeset does not allow line comments" do
    file = %FileDiff{
      path: "lib.rs",
      lines: [%{kind: :hunk, text: "@@ -bad +bad @@", old: nil, new: nil}]
    }

    changeset = forge_changeset([file])

    result =
      Anchor.excerpt_in(
        changeset,
        %{kind: :lines, path: "lib.rs", side: :new, start: 1, end: 1}
      )

    assert {:error, message} = result
    assert message =~ "aren't within one hunk"
  end

  test "a markdown file has a Rendered view from its new text" do
    file = %FileDiff{
      path: "README.md",
      status: :added,
      lines: Changeset.parse_patch("@@ -0,0 +1,3 @@\n+# Title\n+\n+Some *words*.\n")
    }

    {:ok, rendered} = Changeset.rendered(forge_changeset([file]), "README.md")

    assert Enum.map_join(rendered.blocks, & &1.html) =~ "<em>words</em>"
  end
end
