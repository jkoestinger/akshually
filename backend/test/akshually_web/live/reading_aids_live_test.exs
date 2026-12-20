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

  # A page opened once a Round was handed over starts on the changes since it: this shows all.
  defp open_all(conn, session) do
    view = open(conn, session)
    view |> element("button", "Everything") |> render_click()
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
      assert has_element?(view, file("Cargo.lock") <> " .badge-outline", "Generated file")
      refute has_element?(view, file("Cargo.lock") <> " .badge-ghost")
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

  describe "large files" do
    test "start folded, with a note, when they change over 2,000 lines or take over 1 MiB",
         %{conn: conn, repo: repo} do
      TestRepo.write!(repo, "many.txt", String.duplicate("x\n", 2001))
      TestRepo.write!(repo, "edge.txt", String.duplicate("x\n", 2000))

      TestRepo.write!(
        repo,
        "wide.txt",
        String.duplicate(String.duplicate("y", 400_000) <> "\n", 3)
      )

      {:ok, session} = Reviewing.request_review(repo)
      view = open(conn, session)

      assert folded?(view, "many.txt")
      assert has_element?(view, file("many.txt") <> " .badge-outline", "Large file")
      assert folded?(view, "wide.txt")
      refute folded?(view, "edge.txt")
      refute has_element?(view, file("edge.txt"), "Large file")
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

  describe "Search" do
    test "moving to a match in a folded file unfolds it", %{conn: conn, session: session} do
      view = open(conn, session)
      assert folded?(view, "Cargo.lock")

      render_click(view, "search_open", %{})
      render_change(view, "search", %{"query" => "# lock"})
      render_async(view)

      refute folded?(view, "Cargo.lock")
      assert has_element?(view, file("Cargo.lock") <> ~s([data-state="shown"]))
    end

    test "keeps the viewed tick of the file it unfolds", %{conn: conn, session: session} do
      view = open(conn, session)
      tick(view, "notes.txt")

      render_click(view, "search_open", %{})
      render_change(view, "search", %{"query" => "another"})
      render_async(view)

      refute folded?(view, "notes.txt")
      assert has_element?(view, ~s([data-viewed-toggle="notes.txt"][checked]))
    end
  end

  describe "going from Thread to Thread" do
    setup %{session: session} do
      on = fn path, body ->
        anchor = %{kind: :lines, path: path, side: :new, start: 1, end: 1}
        {:ok, thread} = Reviewing.start_thread(session, anchor, body)
        thread
      end

      threads = [
        on.("notes.txt", "in notes"),
        on.("Cargo.lock", "in lock"),
        on.("README.md", "in readme")
      ]

      {:ok, round} = Reviewing.hand_over_round(session)
      {:ok, _} = Reviewing.acknowledge_round(round)
      {:ok, _} = Reviewing.give_turn_to_human(Reviewing.get_session!(session.id))
      [notes, lock, readme] = threads
      {:ok, threads: %{notes: notes, lock: lock, readme: readme}}
    end

    defp dom_id(thread), do: "thread-" <> thread.id

    defp visit(view, direction, from \\ nil),
      do: render_hook(view, "visit_thread", %{"direction" => direction, "from" => from})

    test "next goes through the unresolved Threads in the order of the diff, and wraps",
         %{conn: conn, session: session, threads: t} do
      view = open_all(conn, session)

      # the diff's order: Cargo.lock, README.md, notes.txt
      # each visit lands the Thread at the top of the view, where the next one starts from
      Enum.reduce([t.lock, t.readme, t.notes, t.lock], nil, fn thread, from ->
        visit(view, "next", from)
        id = dom_id(thread)
        assert_push_event(view, "visit_thread", %{id: ^id})
        id
      end)
    end

    test "previous goes backwards, from the end first", %{
      conn: conn,
      session: session,
      threads: t
    } do
      view = open_all(conn, session)

      Enum.reduce([t.notes, t.readme, t.lock, t.notes], nil, fn thread, from ->
        visit(view, "previous", from)
        id = dom_id(thread)
        assert_push_event(view, "visit_thread", %{id: ^id})
        id
      end)
    end

    test "starts from the first Thread in view when the human scrolled",
         %{conn: conn, session: session, threads: t} do
      view = open_all(conn, session)

      visit(view, "next", dom_id(t.readme))
      id = dom_id(t.readme)
      assert_push_event(view, "visit_thread", %{id: ^id})

      visit(view, "previous", dom_id(t.notes))
      id = dom_id(t.readme)
      assert_push_event(view, "visit_thread", %{id: ^id})
    end

    test "skips a Resolved Thread", %{conn: conn, session: session, threads: t} do
      {:ok, _} = Reviewing.resolve_thread(t.lock)
      view = open_all(conn, session)

      visit(view, "next")
      id = dom_id(t.readme)
      assert_push_event(view, "visit_thread", %{id: ^id})
    end

    test "unfolds the file the Thread is in, and leaves its viewed tick",
         %{conn: conn, session: session, threads: t} do
      view = open_all(conn, session)
      tick(view, "Cargo.lock")
      assert folded?(view, "Cargo.lock")

      visit(view, "next")

      id = dom_id(t.lock)
      assert_push_event(view, "visit_thread", %{id: ^id})
      refute folded?(view, "Cargo.lock")
      assert has_element?(view, ~s([data-viewed-toggle="Cargo.lock"][checked]))
    end

    test "visits a file Thread before the file's line Threads without unfolding a folded file",
         %{conn: conn, session: session, threads: t} do
      {:ok, file_thread} =
        Reviewing.start_thread(session, %{kind: :file, path: "Cargo.lock"}, "Whole lockfile.")

      view = open_all(conn, session)
      assert folded?(view, "Cargo.lock")

      visit(view, "next")

      file_id = dom_id(file_thread)
      assert_push_event(view, "visit_thread", %{id: ^file_id})
      assert folded?(view, "Cargo.lock")

      assert has_element?(
               view,
               ~s([data-file="Cargo.lock"] article[id="#{file_id}"][data-anchor-kind="file"])
             )

      visit(view, "next", file_id)

      line_id = dom_id(t.lock)
      assert_push_event(view, "visit_thread", %{id: ^line_id})
      refute folded?(view, "Cargo.lock")
    end

    test "does nothing when no Thread is unresolved", %{conn: conn, session: session, threads: t} do
      for thread <- Map.values(t), do: {:ok, _} = Reviewing.resolve_thread(thread)
      view = open_all(conn, session)

      visit(view, "next")

      refute_push_event(view, "visit_thread", %{})
    end

    test "runs its keys through the hook of its own module", %{conn: conn, session: session} do
      view = open_all(conn, session)

      assert has_element?(
               view,
               ~s(#reading-aids[phx-hook="AkshuallyWeb.SessionLive.ReadingAids.ReadingKeys"])
             )
    end

    test "has buttons for it in the header", %{conn: conn, session: session} do
      view = open_all(conn, session)

      assert has_element?(view, ~s([data-visit="next"]))
      assert has_element?(view, ~s([data-visit="previous"]))
    end
  end

  describe "the keyboard shortcuts" do
    test "are listed in the Window, every one of the Rust app's", %{conn: conn, session: session} do
      view = open(conn, session)

      assert has_element?(view, "[data-shortcuts-open]")

      for key <-
            ~w(n p j k ] [ v Enter Shift+Enter Escape ?) ++
              ["Ctrl+F or Cmd+F", "Shift+Enter or Alt+Enter", "Ctrl+C or Cmd+C"] do
        assert has_element?(view, "#shortcuts kbd", key), "#{key} is not listed"
      end
    end

    test "lists v under The diff to toggle file viewed", %{conn: conn, session: session} do
      view = open(conn, session)

      diff_group = view |> element("#shortcuts section", "The diff") |> render()
      tree = LazyHTML.from_fragment(diff_group)

      pairs =
        Enum.zip(
          tree |> LazyHTML.query("dt kbd") |> Enum.map(&(&1 |> LazyHTML.text() |> String.trim())),
          tree |> LazyHTML.query("dd") |> Enum.map(&(&1 |> LazyHTML.text() |> String.trim()))
        )

      assert {"v", "Toggle file viewed"} in pairs
    end

    test "set their own text size on each row", %{conn: conn, session: session} do
      view = open(conn, session)

      assert has_element?(view, "#shortcuts dt.text-sm kbd.kbd-sm")
      assert has_element?(view, "#shortcuts dd.text-sm")
    end

    test "are under a dialog title", %{conn: conn, session: session} do
      view = open(conn, session)

      assert has_element?(view, "#shortcuts h2.text-lg.font-semibold", "Keyboard shortcuts")
    end

    test "are in groups under section headings", %{conn: conn, session: session} do
      view = open(conn, session)

      heading = ~s(h3.text-sm.font-semibold[class~="text-base-content/70"])
      assert has_element?(view, "#shortcuts #{heading}")
      refute has_element?(view, "#shortcuts h3:not(.text-sm)")
    end

    test "are in a dialog the browser opens, which the page leaves alone", %{
      conn: conn,
      session: session
    } do
      view = open(conn, session)

      assert has_element?(view, ~s(dialog#shortcuts.modal[phx-update="ignore"]))
    end

    test "have their box as the dialog's first child", %{conn: conn, session: session} do
      view = open(conn, session)

      assert has_element?(view, "dialog#shortcuts > .modal-box:first-child")
    end

    test "have each group as a section with its heading before its list", %{
      conn: conn,
      session: session
    } do
      view = open(conn, session)

      assert has_element?(view, "#shortcuts .modal-box > section.mt-3 > h3 + dl.grid")
    end

    test "have each key in a kbd in a dt of the list", %{conn: conn, session: session} do
      view = open(conn, session)

      assert has_element?(view, "#shortcuts dl > dt > kbd.kbd", "n")
    end

    test "have each key's words in the dd next to its dt", %{conn: conn, session: session} do
      view = open(conn, session)

      assert has_element?(view, "#shortcuts dl > dt + dd", "Next unresolved Thread")
    end

    test "close with a Done button in a dialog form", %{conn: conn, session: session} do
      view = open(conn, session)

      assert has_element?(
               view,
               ~s(#shortcuts .modal-box > form[method="dialog"].modal-action > button.btn),
               "Done"
             )
    end

    test "close on a click outside the box", %{conn: conn, session: session} do
      view = open(conn, session)

      assert has_element?(view, ~s(#shortcuts > form[method="dialog"].modal-backdrop > button))
    end

    test "Enter sends a Comment: the composer's field is marked for the page's keys",
         %{conn: conn, session: session} do
      view = open(conn, session)
      render_hook(view, "select_line", %{"path" => "notes.txt", "side" => "new", "line" => "1"})
      render_hook(view, "near", %{"path" => "notes.txt"})
      render_async(view)

      assert has_element?(view, "#composer textarea[data-enter-sends]")
    end

    test "Escape discards a Comment being written, by cancelling its composer",
         %{conn: conn, session: session} do
      view = open(conn, session)
      render_hook(view, "select_line", %{"path" => "notes.txt", "side" => "new", "line" => "1"})
      render_hook(view, "near", %{"path" => "notes.txt"})
      render_async(view)
      assert has_element?(view, "#composer")

      render_hook(view, "cancel_composer", %{})

      refute has_element?(view, "#composer")
    end
  end

  describe "a Comment on the Review as a whole" do
    test "is shown in full, however long and unbroken (#119)", %{conn: conn, session: session} do
      long =
        String.duplicate("A very long line without any break ", 40) <> String.duplicate("x", 300)

      {:ok, thread} = Reviewing.start_thread(session, %{kind: :review}, long)
      {:ok, round} = Reviewing.hand_over_round(session)
      {:ok, _} = Reviewing.acknowledge_round(round)
      {:ok, _} = Reviewing.give_turn_to_human(Reviewing.get_session!(session.id))
      {:ok, _} = Reviewing.resolve_thread(thread)

      view = open(conn, session)

      assert view |> element("#general details .markdown") |> render() |> text() |> String.trim() ==
               long

      assert has_element?(view, "#general details .markdown.break-words")
      assert has_element?(view, "#general article.break-words")
    end
  end

  describe "the header" do
    test "shows the totals of the Changeset", %{conn: conn, session: session} do
      view = open(conn, session)

      assert view |> element("[data-totals]") |> render() |> text() =~ ~r/^4 files\s*\+4\s*-2$/
    end
  end
end
