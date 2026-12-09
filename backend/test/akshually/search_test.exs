defmodule Akshually.SearchTest do
  use ExUnit.Case, async: true

  alias Akshually.Search

  defp file(path, texts) do
    %{path: path, lines: Enum.map(texts, &%{kind: :context, text: &1, old: 1, new: 1})}
  end

  test "finds each occurrence in the code, in file and line order, ignoring case" do
    files = [file("a.rs", ["let Foo = foo;", "bar"]), file("b.rs", ["FOO"])]

    assert Search.find(files, "foo") == [
             %{path: "a.rs", index: 0, start: 4},
             %{path: "a.rs", index: 0, start: 10},
             %{path: "b.rs", index: 0, start: 0}
           ]
  end

  test "does not look in hunk headers or notes" do
    files = [
      %{
        path: "a.rs",
        lines: [
          %{kind: :hunk, text: "@@ -1 +1 @@ foo", old: nil, new: nil},
          %{kind: :note, text: "\\ foo", old: nil, new: nil},
          %{kind: :added, text: "foo", old: nil, new: 1}
        ]
      }
    ]

    assert [%{index: 2}] = Search.find(files, "foo")
  end

  test "an empty query finds nothing" do
    assert Search.find([file("a", ["x"])], "") == []
  end

  describe "step/3" do
    test "moves to the next and previous match, wrapping" do
      assert Search.step(3, 0, :next) == 1
      assert Search.step(3, 2, :next) == 0
      assert Search.step(3, 0, :previous) == 2
    end

    test "has nowhere to go without matches" do
      assert Search.step(0, nil, :next) == nil
    end
  end
end
