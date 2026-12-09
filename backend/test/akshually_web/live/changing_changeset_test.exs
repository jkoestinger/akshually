defmodule AkshuallyWeb.ChangingChangesetTest do
  # The Window while the agent keeps working: it notices changes on disk and offers a reload,
  # Threads follow their code or become Outdated, and the human can see what changed since the
  # last Round. The behaviour is the Rust core's (`reload.rs`, `review_service.rs`).
  use AkshuallyWeb.ConnCase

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
  end

  test "the page checks the disk by itself while it is the human's Turn",
       %{repo: repo} = context do
    TestRepo.write!(repo, "other.rs", "y\n")
    Application.put_env(:akshually, :disk_check_ms, 20)
    on_exit(fn -> Application.delete_env(:akshually, :disk_check_ms) end)
    {:ok, view, _html} = live(context.conn, ~p"/sessions/#{context.session.id}")
    render_async(view)
    TestRepo.write!(repo, "other.rs", "z\n")

    Akshually.Poll.until("the change on disk to be offered", fn ->
      render_async(view)
      has_element?(view, "[data-reload-offer]")
    end)
  end
end
