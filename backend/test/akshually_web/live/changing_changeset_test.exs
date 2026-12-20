defmodule AkshuallyWeb.ChangingChangesetTest do
  # The Window while the agent keeps working: it notices changes on disk and offers a reload,
  # Threads follow their code or become Outdated, and the human can see what changed since the
  # last Round. The behaviour is the Rust core's (`reload.rs`, `review_service.rs`).
  use AkshuallyWeb.ConnCase

  alias Akshually.PubSub
  alias Akshually.Reviewing
  alias Akshually.TestRepo

  setup %{conn: conn} do
    repo = TestRepo.init!()
    TestRepo.write!(repo, "lib.rs", "fn a() {}\nfn b() {}\nfn c() {}\n")
    TestRepo.write!(repo, "other.rs", "x\n")
    {:ok, session} = Reviewing.request_review(repo)
    {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
    show(view)
    {:ok, repo: repo, session: session, view: view}
  end

  # Waits for the Changeset and has every file drawn, as the browser would when they are near.
  # The page's text with no markup and no whitespace: lines are cut into coloured tokens.
  defp code(view), do: view |> render() |> String.replace(~r/<[^>]*>|\s/, "")

  defp show(view) do
    render_async(view)
    render_async(view)
    for path <- ["lib.rs", "other.rs"], do: render_hook(view, "near", %{"path" => path})
    render_async(view)
  end

  defp check_disk(view) do
    send(view.pid, :check_disk)
    render_async(view)
  end

  defp comment_on(view, number) do
    view |> element(~s(button[data-anchor="lib.rs:new:#{number}"])) |> render_click()
    view |> element("#composer") |> render_submit(%{body: "Why?"})
  end

  defp agent_asks_again(session) do
    {:ok, session} = Reviewing.request_review(session.repo)
    :ok = Reviewing.agent_asks_for_review(session)
  end

  describe "changes on disk" do
    test "are offered as a reload, and the diff the human is reading stays as it was",
         %{repo: repo, view: view} do
      TestRepo.write!(repo, "lib.rs", "fn a() {}\nfn b3() {}\n")

      check_disk(view)

      assert has_element?(view, "[data-reload-offer]", "changed on disk")
      assert code(view) =~ "fnb(){}"
      refute code(view) =~ "fnb3(){}"
    end

    test "are not offered when nothing changed", %{view: view} do
      check_disk(view)

      refute has_element?(view, "[data-reload-offer]")
    end

    test "are not offered when nothing changed, in the changes since the last Round",
         %{session: session, view: view} do
      agent_asks_again(session)
      show(view)

      check_disk(view)

      refute has_element?(view, "[data-reload-offer]")
    end

    test "are not offered when nothing changed, in the whole branch", %{repo: repo, conn: conn} do
      :ok = Reviewing.start(repo)
      TestRepo.write!(repo, "agent.rs", "x\n")
      {:ok, session} = Reviewing.request_review(repo)
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
      show(view)
      view |> element("button", "Whole branch") |> render_click()
      show(view)

      check_disk(view)

      refute has_element?(view, "[data-reload-offer]")
    end

    test "are not offered for a new untracked file when untracked files are excluded",
         %{conn: conn, repo: repo} do
      TestRepo.commit!(repo, "track the files")
      TestRepo.write!(repo, "other.rs", "changed\n")
      {:ok, session} = Reviewing.request_review(repo, untracked: false)
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
      show(view)

      TestRepo.write!(repo, "scratch.txt", "mine\n")
      check_disk(view)

      refute has_element?(view, "[data-reload-offer]")

      TestRepo.write!(repo, "other.rs", "y\n")
      check_disk(view)

      assert has_element?(view, "[data-reload-offer]")
    end

    test "withdraw the offer when they are undone", %{repo: repo, view: view} do
      TestRepo.write!(repo, "other.rs", "y\n")
      check_disk(view)
      assert has_element?(view, "[data-reload-offer]")

      TestRepo.write!(repo, "other.rs", "x\n")
      check_disk(view)

      refute has_element?(view, "[data-reload-offer]")
    end

    test "are not offered during the agent's Turn, and handing over withdraws an offer",
         %{repo: repo, view: view} do
      comment_on(view, 2)
      TestRepo.write!(repo, "other.rs", "y\n")
      check_disk(view)
      assert has_element?(view, "[data-reload-offer]")

      view |> element("button", "Hand over") |> render_click()
      refute has_element?(view, "[data-reload-offer]")

      TestRepo.write!(repo, "other.rs", "z\n")
      check_disk(view)
      refute has_element?(view, "[data-reload-offer]")
    end

    test "are shown on reload, and the Thread whose lines moved is at its new place",
         %{repo: repo, view: view} do
      comment_on(view, 2)
      TestRepo.write!(repo, "lib.rs", "// header\nfn a() {}\nfn b() {}\nfn c() {}\n")
      check_disk(view)

      view |> element("[data-reload-offer] button", "Reload") |> render_click()
      show(view)

      refute has_element?(view, "[data-reload-offer]")
      assert code(view) =~ "//header"
      assert has_element?(view, ~s([data-thread="T1"]), "lib.rs, new line 3")
      refute has_element?(view, ~s([data-thread="T1"] [data-outdated]))
    end

    test "that remove a Thread's code leave it Outdated, with the code it was written against",
         %{repo: repo, view: view} do
      comment_on(view, 2)
      TestRepo.write!(repo, "lib.rs", "fn zzz() { unrelated() }\n")
      check_disk(view)

      view |> element("[data-reload-offer] button", "Reload") |> render_click()
      show(view)

      assert has_element?(view, ~s([data-thread="T1"] [data-outdated]), "Outdated")
      assert has_element?(view, ~s([data-thread="T1"] pre), "fn b() {}")
      assert has_element?(view, ~s([data-thread="T1"]), "Why?")
    end

    test "leave the Outdated Badge at its full colour in the Thread's muted header",
         %{repo: repo, view: view} do
      comment_on(view, 2)
      TestRepo.write!(repo, "lib.rs", "fn zzz() { unrelated() }\n")
      check_disk(view)

      view |> element("[data-reload-offer] button", "Reload") |> render_click()
      show(view)

      header = ~s([data-thread="T1"] header)
      assert has_element?(view, ~s(#{header} > span[class~="text-base-content/70"]), "lib.rs")
      assert has_element?(view, "#{header} > .badge", "Outdated")
      refute has_element?(view, ~s(.badge[class~="text-base-content/70"]))
      refute has_element?(view, ~s([class~="text-base-content/70"] .badge))
      refute has_element?(view, ~s([class*="opacity-"] .badge))
    end

    test "that remove a Thread's code show it as a Code excerpt under the header",
         %{repo: repo, view: view} do
      comment_on(view, 2)
      TestRepo.write!(repo, "lib.rs", "fn zzz() { unrelated() }\n")
      check_disk(view)

      view |> element("[data-reload-offer] button", "Reload") |> render_click()
      show(view)

      excerpt =
        ~s([data-thread="T1"] > pre.overflow-x-auto.rounded-field.bg-base-200.p-2.text-xs.mb-1)

      assert has_element?(view, excerpt, "fn b() {}")
      assert render(view) =~ ~r/<pre[^>]*>fn b\(\) \{\}\s*<\/pre>/
    end

    test "leave no Outdated section while every Thread has its code", %{view: view} do
      comment_on(view, 2)

      assert has_element?(view, ~s(#diffs [data-thread="T1"]))
      refute has_element?(view, "#outdated")
    end

    test "that remove a Thread's code move it from the diff to Outdated",
         %{repo: repo, view: view} do
      comment_on(view, 2)
      TestRepo.write!(repo, "lib.rs", "fn zzz() { unrelated() }\n")
      check_disk(view)

      view |> element("[data-reload-offer] button", "Reload") |> render_click()
      show(view)

      assert has_element?(view, "section#general + section#outdated > h2", "Outdated")
      assert has_element?(view, ~s(section#outdated > article[data-thread="T1"]), "Why?")
      refute has_element?(view, ~s(#diffs [data-thread="T1"]))
      refute has_element?(view, ~s(#general [data-thread="T1"]))
    end

    test "that remove a Thread's code leave its Draft to be edited in Outdated",
         %{repo: repo, view: view} do
      comment_on(view, 2)
      TestRepo.write!(repo, "lib.rs", "fn zzz() { unrelated() }\n")
      check_disk(view)
      view |> element("[data-reload-offer] button", "Reload") |> render_click()
      show(view)

      view |> element(~s([data-thread="T1"] button), "Edit") |> render_click()

      assert has_element?(view, ~s(#outdated [data-thread="T1"] form[id^="edit-"]))
    end

    test "that take the Thread's file out of the Changeset leave it Outdated too",
         %{repo: repo, view: view} do
      view |> element(~s(button[data-file-comment="other.rs"])) |> render_click()
      view |> element("#composer") |> render_submit(%{body: "Drop this file?"})
      File.rm!(Path.join(repo, "other.rs"))

      check_disk(view)
      view |> element("[data-reload-offer] button", "Reload") |> render_click()
      show(view)

      assert has_element?(view, ~s([data-thread="T1"] [data-outdated]), "Outdated")
    end
  end

  describe "the agent's next review" do
    test "shows the human the new Changeset without a reload, Threads moved",
         %{repo: repo, session: session, view: view} do
      comment_on(view, 2)
      view |> element("button", "Hand over") |> render_click()
      TestRepo.write!(repo, "lib.rs", "// header\nfn a() {}\nfn b() {}\nfn c() {}\n")

      agent_asks_again(session)
      show(view)

      assert code(view) =~ "//header"
      assert has_element?(view, ~s([data-thread="T1"]), "lib.rs, new line 3")
    end

    test "keeps a Comment being written on a line, even when that line is gone",
         %{repo: repo, session: session, view: view} do
      view |> element(~s(button[data-anchor="lib.rs:new:2"])) |> render_click()
      assert has_element?(view, "#composer")

      TestRepo.write!(repo, "lib.rs", "fn a() {}\nfn b() {}\nfn c() {}\nfn d() {}\n")
      agent_asks_again(session)
      show(view)
      assert has_element?(view, "#composer")

      TestRepo.write!(repo, "lib.rs", "fn z() {}\n")
      agent_asks_again(session)
      show(view)
      assert has_element?(view, "#composer")

      assert has_element?(view, "section#general > form#composer")
      refute has_element?(view, "#diffs #composer")

      view |> element("#composer") |> render_submit(%{body: "Still here?"})
      assert render(view) =~ "lib.rs has no new lines 2-2"
      assert has_element?(view, "#composer")
    end

    test "keeps a Comment being written on a file in General when that file leaves the Changeset",
         %{repo: repo, session: session, view: view} do
      view |> element(~s(button[data-file-comment="other.rs"])) |> render_click()
      assert has_element?(view, ~s([data-file="other.rs"] form#composer))

      File.rm!(Path.join(repo, "other.rs"))
      agent_asks_again(session)
      show(view)

      assert has_element?(view, "section#general > form#composer")
      refute has_element?(view, "#diffs #composer")
    end

    test "keeps a Comment being written on the Review", %{session: session, view: view} do
      view |> element("button", "Comment on the Review") |> render_click()

      agent_asks_again(session)
      show(view)

      assert has_element?(view, "#composer")
    end

    test "a Comment sent after the composer went away says so instead of crashing", %{view: view} do
      render_hook(view, "start_thread", %{"body" => "Too late"})

      assert render(view) =~ "no Comment is being written"
      assert Process.alive?(view.pid)
    end

    test "with other options shows the Changeset those options ask for",
         %{repo: repo, view: view} do
      # Every file of the Changeset is untracked, so leaving untracked files out empties it.
      {:ok, again} = Reviewing.request_review(repo, untracked: false)
      :ok = Reviewing.agent_asks_for_review(again)
      render_async(view)

      assert render(view) =~ "There are no changes to review"
    end

    test "starting a Thread does not replace the Changeset shown", %{repo: repo, view: view} do
      TestRepo.write!(repo, "lib.rs", "fn a() {}\nfn b3() {}\n")

      comment_on(view, 2)

      refute code(view) =~ "fnb3(){}"
    end
  end

  describe "a Changeset replaced while the page is open" do
    defp waiting_ids(view) do
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("[id^=waiting-]")
      |> LazyHTML.attribute("id")
    end

    test "has its placeholders made anew, so one that was near during the reload asks again",
         %{repo: repo, session: session, conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
      render_async(view)
      before = waiting_ids(view)
      assert length(before) == 2

      TestRepo.write!(repo, "lib.rs", "fn a() {}\nfn b() {}\nfn c() {}\nfn d() {}\n")
      agent_asks_again(session)
      render_async(view)

      refute waiting_ids(view) -- before == []
      assert length(waiting_ids(view)) == 2
    end

    test "is not coloured for a file that came near while it was loading", %{
      repo: repo,
      session: session,
      conn: conn
    } do
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
      render_async(view)
      TestRepo.write!(repo, "lib.rs", "fn z() {}\n")
      agent_asks_again(session)

      # The reload is on its way: the old Changeset is still shown, and nothing is made of it.
      render_hook(view, "near", %{"path" => "lib.rs"})
      render_async(view)

      assert has_element?(view, ~s([data-file="lib.rs"][data-state="waiting"]))
      refute code(view) =~ "fnb(){}"
    end

    test "moves Search to the new lines", %{repo: repo, session: session, view: view} do
      render_click(view, "search_open", %{})
      render_change(view, "search", %{"query" => "fn b"})
      assert view |> element("#search-count") |> render() =~ "1 of 1"

      TestRepo.write!(repo, "lib.rs", "fn a() {}\nfn b() {}\nfn b2() {}\n")
      agent_asks_again(session)
      show(view)

      assert view |> element("#search-count") |> render() =~ "1 of 2"
    end

    test "can be searched at once, before it has loaded", %{session: session, conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
      render_click(view, "search_open", %{})
      render_change(view, "search", %{"query" => "fn b"})
      render_async(view)

      assert view |> element("#search-count") |> render() =~ "1 of 1"
    end

    test "that can't be read is said, and the old one is not passed off as the new",
         %{repo: repo, session: session, view: view} do
      File.rm_rf!(repo)
      PubSub.broadcast("session:" <> session.id, "changeset", %{by: :human})
      render_async(view)

      assert has_element?(view, "[role=alert].alert-error")
      refute has_element?(view, "[data-file]")
    end
  end

  describe "the changes since the last Round" do
    setup %{repo: repo, view: view} do
      comment_on(view, 2)
      view |> element("button", "Hand over") |> render_click()
      TestRepo.write!(repo, "other.rs", "y\n")
      :ok
    end

    test "are on offer once a Round was handed over, and show only what the agent changed",
         %{session: session, view: view} do
      agent_asks_again(session)
      show(view)

      assert has_element?(view, ~s([data-file="other.rs"]))
      refute has_element?(view, ~s([data-file="lib.rs"]))
    end

    test "take no Thread on an old line, which is the Round's code there",
         %{session: session, view: view} do
      agent_asks_again(session)
      show(view)

      render_hook(view, "select_line", %{"path" => "other.rs", "side" => "old", "line" => "1"})

      refute has_element?(view, "#composer")
    end

    test "are what a page opened in a later Round starts on", %{
      conn: conn,
      session: session
    } do
      agent_asks_again(session)
      {:ok, _} = Reviewing.give_turn_to_human(Reviewing.get_session!(session.id))

      {:ok, fresh, _html} = live(conn, ~p"/sessions/#{session.id}")
      render_async(fresh)

      assert has_element?(fresh, ~s(button[aria-pressed="true"]), "Since last Round")
      assert has_element?(fresh, ~s([data-file="other.rs"]))
      refute has_element?(fresh, ~s([data-file="lib.rs"]))
    end

    test "start over from the Round just handed over, not stay on the one before", %{
      session: session,
      view: view
    } do
      agent_asks_again(session)
      {:ok, _} = Reviewing.give_turn_to_human(Reviewing.get_session!(session.id))
      show(view)
      assert has_element?(view, ~s([data-file="other.rs"]))

      view |> element(~s(button[data-anchor="other.rs:new:1"])) |> render_click()
      view |> element("#composer") |> render_submit(%{body: "And this?"})
      view |> element("button", "Hand over") |> render_click()
      render_async(view)

      refute has_element?(view, ~s([data-file="other.rs"]))
      assert render(view) =~ "There are no changes to review"
    end

    test "have no button to start a Thread on an old line", %{session: session, view: view} do
      agent_asks_again(session)
      show(view)

      refute has_element?(view, ~s(button[data-hit="old"]))
      assert has_element?(view, ~s(button[data-hit="new"]))
    end

    test "can be toggled off to show the full Changeset", %{session: session, view: view} do
      agent_asks_again(session)
      show(view)

      view |> element("button", "Everything") |> render_click()
      show(view)
      assert has_element?(view, ~s([data-file="lib.rs"]))

      view |> element("button", "Since last Round") |> render_click()
      show(view)
      refute has_element?(view, ~s([data-file="lib.rs"]))
    end

    test "omits a file Thread whose file was untouched since the last Round, and shows it in Everything",
         %{session: session, view: view} do
      {:ok, _} = Reviewing.start_thread(session, %{kind: :file, path: "lib.rs"}, "Split lib.")

      agent_asks_again(session)
      show(view)

      refute has_element?(view, ~s([data-thread="T2"]))

      view |> element("button", "Everything") |> render_click()
      show(view)

      assert has_element?(view, ~s([data-file="lib.rs"] [data-thread="T2"]), "Split lib.")
      refute has_element?(view, ~s(#general [data-thread="T2"]))
    end
  end

  test "the page checks the disk by itself while it is the human's Turn",
       %{repo: repo} = context do
    TestRepo.write!(repo, "other.rs", "y\n")
    # Shorter than any check, which runs git: the timer must not restart a check that is still
    # running, or LiveView drops its result and nothing is ever offered.
    Application.put_env(:akshually, :disk_check_ms, 1)
    on_exit(fn -> Application.delete_env(:akshually, :disk_check_ms) end)
    {:ok, view, _html} = live(context.conn, ~p"/sessions/#{context.session.id}")
    render_async(view)
    TestRepo.write!(repo, "other.rs", "z\n")

    Akshually.Poll.until("the change on disk to be offered", fn ->
      has_element?(view, "[data-reload-offer]")
    end)
  end
end
