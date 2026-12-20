defmodule AkshuallyWeb.SessionLive.ThreadsTest do
  use ExUnit.Case, async: true

  alias Akshually.Changeset
  alias Akshually.Changeset.FileDiff
  alias Akshually.Forge.RemoteThread
  alias Akshually.Reviewing.Session
  alias AkshuallyWeb.SessionLive.Threads
  alias Phoenix.LiveView.AsyncResult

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
    test "orders unresolved file Threads before line Threads of the same file" do
      cs = changeset(["a.ex", "b.ex"])

      threads = [
        line_thread("b-line", "b.ex", 5, number: 1),
        line_thread("a-line-2", "a.ex", 10, number: 2),
        file_thread("a-file-2", "a.ex", number: 4),
        line_thread("a-line-1", "a.ex", 2, number: 3),
        file_thread("a-file-1", "a.ex", number: 1),
        %RemoteThread{id: "b-remote-file", kind: :file, path: "b.ex"}
      ]

      result = Threads.visitable(threads, cs)

      assert Enum.map(result, & &1.id) == [
               "a-file-1",
               "a-file-2",
               "a-line-1",
               "a-line-2",
               "b-remote-file",
               "b-line"
             ]
    end

    test "excludes review Threads, resolved or outdated Threads, and files absent from the Changeset" do
      cs = changeset(["a.ex"])

      threads = [
        %{id: "review", kind: :review, path: nil, outdated: false, resolved_by: nil, number: 1},
        file_thread("resolved", "a.ex", resolved_by: :human),
        file_thread("outdated", "a.ex", outdated: true),
        file_thread("absent", "gone.ex"),
        file_thread("kept", "a.ex")
      ]

      result = Threads.visitable(threads, cs)

      assert Enum.map(result, & &1.id) == ["kept"]
    end
  end

  describe "dom_id/1" do
    test "formats a local Thread DOM id" do
      assert Threads.dom_id(%{id: "abc"}) == "thread-abc"
    end

    test "formats a remote Thread DOM id" do
      assert Threads.dom_id(%RemoteThread{id: "PRT_1"}) == "remote-thread-PRT_1"
    end
  end

  describe "thread_to_visit/4" do
    test "returns nil when there are no Threads" do
      assert Threads.thread_to_visit([], :next, nil, nil) == nil
    end

    test "visits the first Thread when moving forward with no starting point" do
      first = file_thread("local-1", "a.ex")
      second = %RemoteThread{id: "PRT_2", kind: :file, path: "b.ex"}

      result = Threads.thread_to_visit([first, second], :next, nil, nil)

      assert result == first
    end

    test "visits the starting Thread when moving forward and not already visiting it" do
      first = file_thread("local-1", "a.ex")
      second = %RemoteThread{id: "PRT_2", kind: :file, path: "b.ex"}

      result = Threads.thread_to_visit([first, second], :next, "thread-local-1", nil)

      assert result == first
    end

    test "advances to the next Thread when already visiting the starting Thread" do
      first = file_thread("local-1", "a.ex")
      second = %RemoteThread{id: "PRT_2", kind: :file, path: "b.ex"}

      result = Threads.thread_to_visit([first, second], :next, "thread-local-1", "thread-local-1")

      assert result == second
    end

    test "wraps to the first Thread when advancing past the last" do
      first = file_thread("local-1", "a.ex")
      second = %RemoteThread{id: "PRT_2", kind: :file, path: "b.ex"}

      result =
        Threads.thread_to_visit(
          [first, second],
          :next,
          "remote-thread-PRT_2",
          "remote-thread-PRT_2"
        )

      assert result == first
    end

    test "visits the last Thread when moving backward with no starting point" do
      first = file_thread("local-1", "a.ex")
      second = %RemoteThread{id: "PRT_2", kind: :file, path: "b.ex"}

      result = Threads.thread_to_visit([first, second], :previous, nil, nil)

      assert result == second
    end

    test "wraps to the last Thread when moving backward from the first" do
      first = file_thread("local-1", "a.ex")
      second = %RemoteThread{id: "PRT_2", kind: :file, path: "b.ex"}

      result = Threads.thread_to_visit([first, second], :previous, "thread-local-1", nil)

      assert result == second
    end

    test "steps to the preceding Thread when moving backward" do
      first = file_thread("local-1", "a.ex")
      second = %RemoteThread{id: "PRT_2", kind: :file, path: "b.ex"}

      result = Threads.thread_to_visit([first, second], :previous, "remote-thread-PRT_2", nil)

      assert result == first
    end
  end

  describe "editing_in/2" do
    test "returns nil when no Comment is being edited" do
      local = Map.put(file_thread("t1", "a.ex"), :comments, [%{id: "c1"}])

      assert Threads.editing_in(nil, [local]) == nil
    end

    test "returns the editing id when present in a local Thread's Comments" do
      local = Map.put(file_thread("t1", "a.ex"), :comments, [%{id: "c1"}])

      assert Threads.editing_in("c1", [local]) == "c1"
    end

    test "returns the editing id when present in a remote Thread's Drafts" do
      remote = %RemoteThread{id: "PRT_1", kind: :file, path: "a.ex", drafts: [%{id: "d1"}]}

      assert Threads.editing_in("d1", [remote]) == "d1"
    end

    test "returns nil when the editing id is absent from the Threads" do
      local = Map.put(file_thread("t1", "a.ex"), :comments, [%{id: "c1"}])
      remote = %RemoteThread{id: "PRT_1", kind: :file, path: "a.ex", drafts: [%{id: "d1"}]}

      assert Threads.editing_in("other", [local, remote]) == nil
    end
  end

  describe "project/1" do
    test "joins remote Threads with replies and partitions into general, outdated, and by_file" do
      session = %Session{source: :pull_request, ending: nil}
      draft_1 = %{id: "d1", body: "reply 1"}
      draft_2 = %{id: "d2", body: "reply 2"}

      replies = [
        %{forge_id: "PRT_1", comments: [draft_1], forge_resolution: :resolve},
        %{forge_id: "PRT_1", comments: [draft_2], forge_resolution: nil}
      ]

      remote_file = %RemoteThread{id: "PRT_1", kind: :file, path: "a.ex"}

      remote_outdated = %RemoteThread{
        id: "PRT_2",
        kind: :lines,
        path: "a.ex",
        side: :old,
        outdated: true
      }

      local_general = %{id: "g1", kind: :review, path: nil, side: nil, outdated: false}
      local_file = file_thread("f1", "a.ex", side: nil)
      local_b = line_thread("b1", "b.ex", 5, side: :new)
      local_outdated = line_thread("o1", "a.ex", 2, side: :old, outdated: true)

      projected =
        Threads.project(%{
          threads: [local_general, local_file, local_b, local_outdated],
          remote_threads: AsyncResult.ok([remote_file, remote_outdated]),
          replies: replies,
          replying: "PRT_1",
          session: session,
          view: :full
        })

      assert Enum.map(projected.general, & &1.id) == ["g1"]
      assert Enum.map(projected.outdated, & &1.id) == ["PRT_2", "o1"]
      assert Enum.map(projected.by_file["a.ex"], & &1.id) == ["PRT_1", "f1"]
      assert Enum.map(projected.by_file["b.ex"], & &1.id) == ["b1"]

      [joined_remote | _] = projected.by_file["a.ex"]
      assert joined_remote.drafts == [draft_1, draft_2]
      assert joined_remote.replying? == true
      assert joined_remote.repliable? == true
      assert joined_remote.resolution == :resolve
    end

    test "keeps old-side diff Threads in :full view" do
      session = %Session{source: :local, ending: nil}
      old_active = line_thread("old-active", "a.ex", 3, side: :old)
      new_active = line_thread("new-active", "a.ex", 4, side: :new)
      whole_file = file_thread("file", "a.ex", side: nil)

      projected =
        Threads.project(%{
          threads: [old_active, new_active, whole_file],
          remote_threads: AsyncResult.loading(),
          replies: [],
          replying: nil,
          session: session,
          view: :full
        })

      assert Enum.map(projected.by_file["a.ex"], & &1.id) == ["old-active", "new-active", "file"]
    end

    test "drops old-side diff Threads in :since_last_round view while keeping Outdated Threads" do
      session = %Session{source: :local, ending: nil}
      old_active = line_thread("old-active", "a.ex", 3, side: :old)
      new_active = line_thread("new-active", "a.ex", 4, side: :new)
      whole_file = file_thread("file", "a.ex", side: nil)
      old_outdated = line_thread("old-outdated", "a.ex", 2, side: :old, outdated: true)
      general = %{id: "g1", kind: :review, path: nil, side: nil, outdated: false}

      projected =
        Threads.project(%{
          threads: [old_active, new_active, whole_file, old_outdated, general],
          remote_threads: AsyncResult.loading(),
          replies: [],
          replying: nil,
          session: session,
          view: :since_last_round
        })

      assert Enum.map(projected.general, & &1.id) == ["g1"]
      assert Enum.map(projected.outdated, & &1.id) == ["old-outdated"]
      assert Enum.map(projected.by_file["a.ex"], & &1.id) == ["new-active", "file"]
    end

    test "drops old-side diff Threads in :whole_branch view while keeping new-side and file Threads" do
      session = %Session{source: :local, ending: nil}
      old_active = line_thread("old-active", "a.ex", 3, side: :old)
      new_active = line_thread("new-active", "a.ex", 4, side: :new)
      whole_file = file_thread("file", "a.ex", side: nil)

      projected =
        Threads.project(%{
          threads: [old_active, new_active, whole_file],
          remote_threads: AsyncResult.loading(),
          replies: [],
          replying: nil,
          session: session,
          view: :whole_branch
        })

      assert Enum.map(projected.by_file["a.ex"], & &1.id) == ["new-active", "file"]
    end

    test "marks remote Threads not repliable when the Session has ended" do
      session = %Session{source: :pull_request, ending: :closed}
      remote = %RemoteThread{id: "PRT_1", kind: :file, path: "a.ex"}

      projected =
        Threads.project(%{
          threads: [],
          remote_threads: AsyncResult.ok([remote]),
          replies: [],
          replying: nil,
          session: session,
          view: :full
        })

      assert [%{id: "PRT_1", repliable?: false, replying?: false}] = projected.by_file["a.ex"]
    end
  end
end
