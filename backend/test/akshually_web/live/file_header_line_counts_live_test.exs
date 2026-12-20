defmodule AkshuallyWeb.FileHeaderLineCountsLiveTest do
  # Per-file added and removed line counts displayed on each Changeset file header.
  use AkshuallyWeb.ConnCase

  alias Akshually.Reviewing
  alias Akshually.TestRepo

  setup do
    repo = TestRepo.init!()
    TestRepo.write!(repo, "doc.md", "# Title\n\nOld text\n")
    TestRepo.write!(repo, "gone.txt", "bye\n")
    TestRepo.commit!(repo, "the files")
    TestRepo.write!(repo, "doc.md", "# Title\n\nNew text\n")
    File.rm!(Path.join(repo, "gone.txt"))
    TestRepo.write!(repo, "new.txt", "hello\n")
    {:ok, session} = Reviewing.request_review(repo)
    {:ok, repo: repo, session: session}
  end

  defp open(conn, session) do
    {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
    render_async(view)
    view
  end

  defp file(path), do: ~s([data-file="#{path}"])
  defp header(path), do: file(path) <> " > h2[data-file-header]"
  defp fold_button(path), do: ~s(h2 button[data-fold-toggle="#{path}"])

  describe "File header line counts" do
    test "shows added and removed counts on the left side for a modified file", %{
      conn: conn,
      session: session
    } do
      view = open(conn, session)

      assert has_element?(
               view,
               header("doc.md") <> " [data-line-counts].font-mono .text-success",
               "+1"
             )

      assert has_element?(
               view,
               header("doc.md") <> " [data-line-counts].font-mono .text-error",
               "-1"
             )

      header_html = view |> element(header("doc.md")) |> render()
      {path_at, _} = :binary.match(header_html, "doc.md")
      {counts_at, _} = :binary.match(header_html, "data-line-counts")
      {actions_at, _} = :binary.match(header_html, "ml-auto")
      assert path_at < counts_at and counts_at < actions_at
    end

    test "shows only the added count after the status badge for an added file", %{
      conn: conn,
      session: session
    } do
      view = open(conn, session)

      assert has_element?(view, header("new.txt") <> " [data-line-counts] .text-success", "+1")
      refute has_element?(view, header("new.txt") <> " [data-line-counts] .text-error")

      header_html = view |> element(header("new.txt")) |> render()
      {badge_at, _} = :binary.match(header_html, "added")
      {counts_at, _} = :binary.match(header_html, "data-line-counts")
      assert badge_at < counts_at
    end

    test "shows only the removed count for a deleted file", %{conn: conn, session: session} do
      view = open(conn, session)

      assert has_element?(view, header("gone.txt") <> " [data-line-counts] .text-error", "-1")
      refute has_element?(view, header("gone.txt") <> " [data-line-counts] .text-success")
    end

    test "omits line counts for a binary file", %{conn: conn, repo: repo} do
      File.write!(Path.join(repo, "logo.bin"), <<0, 1, 2, 255, 0, 0>>)
      {:ok, session} = Reviewing.request_review(repo)

      view = open(conn, session)

      assert has_element?(view, header("logo.bin"))
      refute has_element?(view, file("logo.bin") <> " [data-line-counts]")
    end

    test "omits line counts for a non-binary file with zero changed lines", %{
      conn: conn,
      repo: repo
    } do
      TestRepo.write!(repo, "empty.txt", "")
      {:ok, session} = Reviewing.request_review(repo)

      view = open(conn, session)

      assert has_element?(view, header("empty.txt"))
      refute has_element?(view, file("empty.txt") <> " [data-line-counts]")
    end

    test "keeps line counts visible when a file is manually folded", %{
      conn: conn,
      session: session
    } do
      view = open(conn, session)

      view |> element(fold_button("doc.md")) |> render_click()

      assert has_element?(view, file("doc.md") <> ~s([data-folded="true"]))
      assert has_element?(view, file("doc.md") <> " [data-line-counts] .text-success", "+1")
      assert has_element?(view, file("doc.md") <> " [data-line-counts] .text-error", "-1")
    end

    test "keeps line counts visible on a folded generated file", %{conn: conn, repo: repo} do
      TestRepo.write!(repo, "Cargo.lock", "# lock\n")
      {:ok, session} = Reviewing.request_review(repo)

      view = open(conn, session)

      assert has_element?(view, file("Cargo.lock") <> ~s([data-folded="true"]))
      assert has_element?(view, file("Cargo.lock") <> " [data-line-counts] .text-success", "+1")
    end

    test "keeps line counts visible on a folded large file", %{conn: conn, repo: repo} do
      TestRepo.write!(repo, "many.txt", String.duplicate("x\n", 2_001))
      {:ok, session} = Reviewing.request_review(repo)

      view = open(conn, session)

      assert has_element?(view, file("many.txt") <> ~s([data-folded="true"]))
      assert has_element?(view, file("many.txt") <> " [data-line-counts] .text-success", "+2001")
    end

    test "keeps line counts visible on a folded viewed file", %{conn: conn, session: session} do
      view = open(conn, session)

      view |> element(~s([data-viewed-toggle="doc.md"])) |> render_click()

      assert has_element?(view, file("doc.md") <> ~s([data-folded="true"]))
      assert has_element?(view, file("doc.md") <> " [data-line-counts] .text-success", "+1")
      assert has_element?(view, file("doc.md") <> " [data-line-counts] .text-error", "-1")
    end

    test "keeps line counts visible when a markdown file is in Rendered view", %{
      conn: conn,
      session: session
    } do
      view = open(conn, session)

      view |> element(file("doc.md") <> ~s( h2 [phx-click="toggle_rendered"])) |> render_click()
      render_async(view)

      assert has_element?(view, file("doc.md") <> " [data-rendered]")
      assert has_element?(view, file("doc.md") <> " [data-line-counts] .text-success", "+1")
      assert has_element?(view, file("doc.md") <> " [data-line-counts] .text-error", "-1")
    end

    test "updates line counts when switching Changeset view", %{
      conn: conn,
      repo: repo,
      session: session
    } do
      {:ok, _} = Reviewing.start_thread(session, %{kind: :review}, "More lines please")
      {:ok, _} = Reviewing.hand_over_round(session)
      TestRepo.write!(repo, "doc.md", "# Title\n\nNew text\nextra 1\nextra 2\n")
      view = open(conn, session)

      assert has_element?(view, file("doc.md") <> " [data-line-counts] .text-success", "+2")
      refute has_element?(view, file("doc.md") <> " [data-line-counts] .text-error")

      view |> element(~s(button[phx-value-view="full"])) |> render_click()
      render_async(view)

      assert has_element?(view, file("doc.md") <> " [data-line-counts] .text-success", "+3")
      assert has_element?(view, file("doc.md") <> " [data-line-counts] .text-error", "-1")
    end

    test "updates line counts when reloading the Changeset", %{
      conn: conn,
      repo: repo,
      session: session
    } do
      view = open(conn, session)
      TestRepo.write!(repo, "doc.md", "# Title\n\nNew text\nextra 1\nextra 2\n")

      render_click(view, "reload", %{})
      render_async(view)
      render_async(view)

      assert has_element?(view, file("doc.md") <> " [data-line-counts] .text-success", "+3")
      assert has_element?(view, file("doc.md") <> " [data-line-counts] .text-error", "-1")
    end
  end
end
