defmodule AkshuallyWeb.SessionLive.ReadingAidsTest do
  use ExUnit.Case, async: true

  alias Akshually.Changeset
  alias Akshually.Changeset.FileDiff
  alias Akshually.Forge.RemoteThread
  alias AkshuallyWeb.SessionLive.ReadingAids

  defp changeset(paths) do
    %Changeset{files: Enum.map(paths, &%FileDiff{path: &1})}
  end

  defp line_thread(id, path, line, attrs) do
    Map.merge(
      %{
        id: id,
        kind: :lines,
        path: path,
        start_line: line,
        end_line: line,
        outdated: false,
        resolved_by: nil,
        number: 1
      },
      Map.new(attrs)
    )
  end

  defp file_thread(id, path, attrs \\ []) do
    Map.merge(
      %{
        id: id,
        kind: :file,
        path: path,
        start_line: nil,
        end_line: nil,
        outdated: false,
        resolved_by: nil,
        number: 1
      },
      Map.new(attrs)
    )
  end

  describe "visitable/2" do
    test "includes unresolved file Threads before line Threads of the same file" do
      cs = changeset(["a.ex", "b.ex"])

      threads = [
        line_thread("b-line", "b.ex", 5, number: 1),
        line_thread("a-line-2", "a.ex", 10, number: 2),
        file_thread("a-file-2", "a.ex", number: 4),
        line_thread("a-line-1", "a.ex", 2, number: 3),
        file_thread("a-file-1", "a.ex", number: 1),
        %RemoteThread{id: "b-remote-file", kind: :file, path: "b.ex"}
      ]

      result = ReadingAids.visitable(threads, cs)

      assert Enum.map(result, & &1.id) == [
               "a-file-1",
               "a-file-2",
               "a-line-1",
               "a-line-2",
               "b-remote-file",
               "b-line"
             ]
    end

    test "excludes review Threads, resolved or outdated file Threads, and files absent from the Changeset" do
      cs = changeset(["a.ex"])

      threads = [
        %{id: "review", kind: :review, path: nil, outdated: false, resolved_by: nil, number: 1},
        file_thread("resolved", "a.ex", resolved_by: :human),
        file_thread("outdated", "a.ex", outdated: true),
        file_thread("absent", "gone.ex"),
        file_thread("kept", "a.ex")
      ]

      result = ReadingAids.visitable(threads, cs)

      assert Enum.map(result, & &1.id) == ["kept"]
    end
  end
end
