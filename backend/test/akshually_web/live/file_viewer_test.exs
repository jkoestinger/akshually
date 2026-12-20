defmodule AkshuallyWeb.SessionLive.FileViewerTest do
  use ExUnit.Case, async: true

  alias Akshually.Changeset
  alias Akshually.Changeset.FileDiff
  alias AkshuallyWeb.SessionLive.FileViewer
  alias Phoenix.LiveView.AsyncResult

  defp changeset(paths) do
    %Changeset{files: Enum.map(paths, &%FileDiff{path: &1})}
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
      socket = %{assigns: %{rendered: %{"doc.md" => %{lines: ["# Title", "Body"]}}}}

      assert FileViewer.rendered_lines(socket, "doc.md") == ["# Title", "Body"]
      assert FileViewer.rendered_lines(socket, "other.md") == nil
    end
  end

  describe "init/1" do
    test "initialises requested and rendered per-file assigns on a socket" do
      socket = FileViewer.init(%Phoenix.LiveView.Socket{})

      assert socket.assigns.requested == MapSet.new()
      assert socket.assigns.rendered == %{}
    end
  end
end
