defmodule AkshuallyWeb.ReadingAidsLiveTest do
  # What makes a long Review manageable: files ticked as viewed or generated fold, the header
  # has the Changeset's totals and goes from Thread to Thread, and the shortcuts are listed.
  use AkshuallyWeb.ConnCase

  alias Akshually.Reviewing
  alias Akshually.TestRepo

  setup do
    repo = TestRepo.init!()
    TestRepo.write!(repo, "gone.txt", "bye\n")
    TestRepo.commit!(repo, "a file to delete")
    File.rm!(Path.join(repo, "gone.txt"))
    TestRepo.write!(repo, "README.md", "goodbye\n")
    TestRepo.write!(repo, "notes.txt", "a new file\nand another\n")
    TestRepo.write!(repo, "Cargo.lock", "# lock\n")
    {:ok, session} = Reviewing.request_review(repo)
    {:ok, repo: repo, session: session}
  end

  defp open(conn, session) do
    {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
    render_async(view)
    view
  end

  defp file(path), do: ~s([data-file="#{path}"])
  defp folded?(view, path), do: has_element?(view, file(path) <> ~s([data-folded="true"]))
  defp tick(view, path), do: view |> element(~s([data-viewed-toggle="#{path}"])) |> render_click()

  defp fold_toggle(view, path),
    do: view |> element(~s([data-fold-toggle="#{path}"])) |> render_click()

  defp text(html) do
    html
    |> LazyHTML.from_fragment()
    |> LazyHTML.text()
    |> String.replace(~r/\s+/, " ")
    |> String.trim()
  end

  describe "generated files" do
    test "start folded, with a note, and are not rendered", %{conn: conn, session: session} do
      view = open(conn, session)

      assert folded?(view, "Cargo.lock")
      assert has_element?(view, file("Cargo.lock"), "Generated file")
      refute has_element?(view, "#waiting-Cargo\\.lock")
      refute folded?(view, "README.md")
    end

    test "can be expanded, and then are rendered when near", %{conn: conn, session: session} do
      view = open(conn, session)

      fold_toggle(view, "Cargo.lock")
      refute folded?(view, "Cargo.lock")
      render_hook(view, "near", %{"path" => "Cargo.lock"})
      render_async(view)

      assert has_element?(view, file("Cargo.lock") <> ~s([data-state="shown"]))
      assert has_element?(view, ~s([data-kind="added"]), "# lock")
    end
  end

  describe "ticking a file as viewed" do
    test "folds it, and unticking unfolds it", %{conn: conn, session: session} do
      view = open(conn, session)

      tick(view, "README.md")
      assert folded?(view, "README.md")
      assert has_element?(view, ~s([data-viewed-toggle="README.md"][checked]))

      tick(view, "README.md")
      refute folded?(view, "README.md")
      refute has_element?(view, ~s([data-viewed-toggle="README.md"][checked]))
    end

    test "survives a restart of the page", %{conn: conn, session: session} do
      view = open(conn, session)
      tick(view, "README.md")

      again = open(conn, session)

      assert folded?(again, "README.md")
      assert has_element?(again, ~s([data-viewed-toggle="README.md"][checked]))
      refute folded?(again, "notes.txt")
    end

    test "always folds, whichever way the file was shown (#117)", %{conn: conn, session: session} do
      view = open(conn, session)

      # a file never drawn, one drawn, a deleted one, one the human expanded by hand
      for path <- ["notes.txt", "README.md", "gone.txt"] do
        if path != "notes.txt", do: render_hook(view, "near", %{"path" => path})
        render_async(view)
        tick(view, path)
        assert folded?(view, path), "#{path} did not fold when ticked"
      end

      fold_toggle(view, "gone.txt")
      refute folded?(view, "gone.txt")
      tick(view, "gone.txt")
      tick(view, "gone.txt")
      assert has_element?(view, ~s([data-viewed-toggle="gone.txt"][checked]))
      fold_toggle(view, "gone.txt")
      refute folded?(view, "gone.txt")
      tick(view, "gone.txt")
      refute has_element?(view, ~s([data-viewed-toggle="gone.txt"][checked]))
      tick(view, "gone.txt")
      assert folded?(view, "gone.txt")
    end

    test "can be expanded by hand and stays ticked", %{conn: conn, session: session} do
      view = open(conn, session)
      tick(view, "README.md")

      fold_toggle(view, "README.md")

      refute folded?(view, "README.md")
      assert has_element?(view, ~s([data-viewed-toggle="README.md"][checked]))
    end

    test "is cleared when that file changes", %{conn: conn, session: session, repo: repo} do
      view = open(conn, session)
      tick(view, "README.md")
      tick(view, "notes.txt")

      TestRepo.write!(repo, "README.md", "goodbye, edited\n")
      render_click(view, "reload", %{})
      render_async(view)
      render_async(view)

      refute folded?(view, "README.md")
      refute has_element?(view, ~s([data-viewed-toggle="README.md"][checked]))
      assert folded?(view, "notes.txt")
    end
  end

  describe "the header" do
    test "shows the totals of the Changeset", %{conn: conn, session: session} do
      view = open(conn, session)

      assert view |> element("[data-totals]") |> render() |> text() =~ ~r/^4 files\s*\+4\s*-2$/
    end
  end
end
