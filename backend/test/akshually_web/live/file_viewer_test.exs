defmodule AkshuallyWeb.SessionLive.FileViewerTest do
  use ExUnit.Case, async: true

  alias Akshually.Changeset
  alias Akshually.Changeset.FileDiff
  alias AkshuallyWeb.SessionLive.FileViewer
  alias Phoenix.LiveView.AsyncResult
  alias Phoenix.LiveView.Socket

  defp changeset(paths) do
    %Changeset{files: Enum.map(paths, &%FileDiff{path: &1})}
  end

  defp socket(assigns) do
    base = %{__changed__: %{}, flash: %{}, generation: 2, requested: MapSet.new(), rendered: %{}}
    %Socket{assigns: Map.merge(base, Map.new(assigns))}
  end

  describe "component_id/1" do
    test "returns the canonical FileDiff LiveComponent id for a path" do
      assert FileViewer.component_id("lib/app.ex") == "file-lib/app.ex"
      assert FileViewer.component_id("README.md") == "file-README.md"
    end
  end

  describe "listed?/2" do
    test "returns true when the path is among the Changeset's files" do
      cs = changeset(["a.ex", "b.ex"])

      assert FileViewer.listed?(cs, "a.ex")
      assert FileViewer.listed?(cs, "b.ex")
      refute FileViewer.listed?(cs, "c.ex")
    end
  end

  describe "viewed?/2" do
    test "returns true only when viewed ticks have loaded and include the path" do
      loaded = AsyncResult.ok(AsyncResult.loading(), MapSet.new(["a.ex"]))

      assert FileViewer.viewed?(loaded, "a.ex")
      refute FileViewer.viewed?(loaded, "b.ex")
      refute FileViewer.viewed?(AsyncResult.loading(), "a.ex")
      refute FileViewer.viewed?(AsyncResult.failed(AsyncResult.loading(), :error), "a.ex")
    end
  end

  describe "rendered_lines/2" do
    test "returns source lines when a path is in its Rendered view, or nil otherwise" do
      s = %{assigns: %{rendered: %{"doc.md" => %{lines: ["# Title", "Body"]}}}}

      assert FileViewer.rendered_lines(s, "doc.md") == ["# Title", "Body"]
      assert FileViewer.rendered_lines(s, "other.md") == nil
    end
  end

  describe "init/1" do
    test "initialises requested and rendered per-file assigns on a socket" do
      s = FileViewer.init(%Socket{})

      assert s.assigns.requested == MapSet.new()
      assert s.assigns.rendered == %{}
    end
  end

  describe "reset/1" do
    test "clears requested and rendered assigns" do
      s =
        socket(
          requested: MapSet.new(["a.ex"]),
          rendered: %{"doc.md" => %{lines: ["# Hi"]}}
        )

      result = FileViewer.reset(s)

      assert result.assigns.requested == MapSet.new()
      assert result.assigns.rendered == %{}
    end
  end

  describe "coloured/3" do
    test "ignores a stale-generation success" do
      s = socket(generation: 2, requested: MapSet.new(["a.ex"]))

      result = FileViewer.coloured(s, "a.ex", {:ok, {1, {:ok, %{lines: []}}}})

      assert result == s
      refute_received {:phoenix, :send_update, _}
    end

    test "ignores a stale-generation failure without mutating requested or flashing" do
      s = socket(generation: 2, requested: MapSet.new(["a.ex"]))

      result = FileViewer.coloured(s, "a.ex", {:ok, {1, {:error, :boom}}})

      assert result == s
      assert MapSet.member?(result.assigns.requested, "a.ex")
      assert result.assigns.flash == %{}
    end

    test "drops requested and flashes on a current-generation failure" do
      s = socket(generation: 2, requested: MapSet.new(["a.ex"]))

      result = FileViewer.coloured(s, "a.ex", {:ok, {2, {:error, :boom}}})

      refute MapSet.member?(result.assigns.requested, "a.ex")
      assert result.assigns.flash == %{"error" => "can't colour a.ex"}
    end
  end

  describe "rendered/3" do
    test "ignores a stale-generation success" do
      s = socket(generation: 2, rendered: %{})

      result = FileViewer.rendered(s, "doc.md", {:ok, {1, {:ok, %{lines: ["# Hi"]}}}})

      assert result == s
      assert result.assigns.rendered == %{}
      refute_received {:phoenix, :send_update, _}
    end

    test "ignores a stale-generation failure without flashing" do
      s = socket(generation: 2)

      result = FileViewer.rendered(s, "doc.md", {:ok, {1, {:error, :boom}}})

      assert result == s
      assert result.assigns.flash == %{}
    end

    test "flashes on a current-generation failure" do
      s = socket(generation: 2)

      result = FileViewer.rendered(s, "doc.md", {:ok, {2, {:error, :boom}}})

      assert result.assigns.flash == %{"error" => "can't render doc.md"}
    end
  end

  describe "toggle_viewed/2" do
    test "is a no-op while changeset is loading" do
      s =
        socket(
          changeset: AsyncResult.loading(changeset(["a.ex"])),
          viewed: AsyncResult.ok(AsyncResult.loading(), MapSet.new())
        )

      result = FileViewer.toggle_viewed(s, "a.ex")

      assert result == s
    end
  end
end
