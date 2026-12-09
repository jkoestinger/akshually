defmodule Akshually.ForgeChangesetTest do
  # A Changeset that is not in a repository: a Forge's, with the lines of its patches and a
  # function to read each side's whole text.
  use ExUnit.Case, async: true

  alias Akshually.Changeset
  alias Akshually.Changeset.FileDiff
  alias Akshually.Reviewing.Anchor

  @patch "@@ -1,2 +1,3 @@\n fn a() {}\n-fn b() {}\n+fn b() { 1 }\n+fn c() {}\n"

  defp changeset(files) do
    texts = %{
      {:old, "lib.rs"} => "fn a() {}\nfn b() {}\n",
      {:new, "lib.rs"} => "fn a() {}\nfn b() { 1 }\nfn c() {}\n",
      {:new, "README.md"} => "# Title\n\nSome *words*.\n"
    }

    %Changeset{files: files, read: fn side, path -> Map.get(texts, {side, path}, "") end}
  end

  test "a warning git printed before the first file of a diff is not a file" do
    diff = "warning: something git wants said\ndiff --git a/a.txt b/a.txt\n@@ -1 +1 @@\n-x\n+y\n"

    assert %Changeset{files: [%FileDiff{path: "a.txt"}]} = Changeset.parse(diff)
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

  test "a file the Forge can't give is an error when coloured or rendered, not a crash" do
    file = %FileDiff{path: "lib.rs", status: :modified, lines: Changeset.parse_patch(@patch)}
    failing = %Changeset{files: [file], read: fn _side, _path -> {:error, "lib.rs is gone"} end}

    assert Changeset.colour(failing, "lib.rs") == {:error, "lib.rs is gone"}
    assert Changeset.rendered(failing, "lib.rs") == {:error, "lib.rs is gone"}
  end

  test "a file is coloured from the whole text of each side, read when asked" do
    file = %FileDiff{path: "lib.rs", lines: Changeset.parse_patch(@patch)}

    {:ok, coloured} = Changeset.colour(changeset([file]), "lib.rs")

    htmls = for line <- coloured.lines, line.kind != :hunk, do: line.html
    assert length(htmls) == 4
    assert Enum.any?(htmls, &(&1 =~ "<span" and &1 =~ "fn"))
    assert Enum.all?(htmls, &(not String.contains?(&1, "\n")))
  end

  test "the whole text of a side is what the Forge gives, for anchoring code to" do
    file = %FileDiff{path: "lib.rs", lines: Changeset.parse_patch(@patch)}

    assert Anchor.side_text(changeset([file]), file, :old) ==
             {:ok, "fn a() {}\nfn b() {}\n"}

    assert {:ok, "fn b() { 1 }\nfn c() {}\n"} =
             Anchor.excerpt_in(
               changeset([file]),
               %{kind: :lines, path: "lib.rs", side: :new, start: 2, end: 3}
             )
  end

  test "a markdown file has a Rendered view from its new text" do
    file = %FileDiff{
      path: "README.md",
      status: :added,
      lines: Changeset.parse_patch("@@ -0,0 +1,3 @@\n+# Title\n+\n+Some *words*.\n")
    }

    {:ok, rendered} = Changeset.rendered(changeset([file]), "README.md")

    assert Enum.map_join(rendered.blocks, & &1.html) =~ "<em>words</em>"
  end
end
