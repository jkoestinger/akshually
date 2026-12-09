defmodule AkshuallyWeb.PullRequestLiveTest do
  # What the Window shows of a Session on a Pull Request, with a fake Forge.
  use AkshuallyWeb.ConnCase

  alias Akshually.Changeset
  alias Akshually.Changeset.FileDiff
  alias Akshually.Forge.Fake
  alias Akshually.Forge.RemoteThread
  alias Akshually.Reviewing

  @url "https://github.com/acme/web/pull/482"

  defp thread(overrides) do
    struct!(
      %RemoteThread{
        id: "PRT_1",
        kind: :lines,
        path: "lib.rs",
        side: :new,
        start_line: 2,
        end_line: 2,
        comments: [%RemoteThread.Comment{author: "bob", body: "Why **not** `loop`?"}]
      },
      overrides
    )
  end

  setup do
    Fake.reset()

    patch = "@@ -1,2 +1,3 @@\n fn a() {}\n-fn b() {}\n+fn b() { 1 }\n+fn c() {}\n"

    changeset = %Changeset{
      files: [%FileDiff{path: "lib.rs", lines: Changeset.parse_patch(patch)}],
      read: fn
        :old, "lib.rs" -> "fn a() {}\nfn b() {}\n"
        :new, "lib.rs" -> "fn a() {}\nfn b() { 1 }\nfn c() {}\n"
      end
    }

    threads = [
      thread(%{}),
      thread(%{id: "PRT_2", end_line: 1, start_line: 1, resolved_by: "carol"}),
      thread(%{
        id: "PRT_3",
        end_line: 40,
        start_line: 40,
        outdated: true,
        diff_hunk: "@@ -38 +38 @@\n fn long_gone() {}",
        comments: [%RemoteThread.Comment{author: "dave", body: "Gone now"}]
      }),
      thread(%{
        id: "PRT_4",
        kind: :file,
        side: nil,
        start_line: nil,
        end_line: nil,
        comments: [%RemoteThread.Comment{author: "erin", body: "Split this file"}]
      })
    ]

    Fake.put(
      repo: "acme/web",
      number: 482,
      title: "Add retries",
      head_branch: "retries",
      changeset: changeset,
      threads: threads
    )

    {:ok, session} = Reviewing.open_pull_request(@url)
    {:ok, session: session}
  end

  describe "the Window's sidebar" do
    test "names the Pull Request and its title", %{conn: conn, session: session} do
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")

      assert has_element?(view, ~s([data-session="#{session.id}"]), "acme/web #482")
      assert has_element?(view, ~s([data-session="#{session.id}"]), "Add retries")
    end
  end

  describe "the Pull Request's page" do
    test "shows its title and its Changeset", %{conn: conn, session: session} do
      {:ok, view, html} = live(conn, ~p"/sessions/#{session.id}")

      assert html =~ "Add retries"
      assert render_async(view) =~ "lib.rs"

      render_hook(view, "near", %{"path" => "lib.rs"})
      render_async(view)

      assert has_element?(view, ~s([data-file="lib.rs"][data-state="shown"]))
      assert has_element?(view, ~s([data-kind="added"]), "fn c")
    end

    test "shows the Forge's Threads after the lines they are on, in markdown", %{
      conn: conn,
      session: session
    } do
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
      render_async(view)
      render_hook(view, "near", %{"path" => "lib.rs"})
      render_async(view)

      assert has_element?(view, ~s([data-remote-thread="PRT_1"] strong), "not")
      assert has_element?(view, ~s([data-remote-thread="PRT_1"] code), "loop")
      assert has_element?(view, ~s([data-remote-thread="PRT_1"]), "bob")
    end

    test "shows a Resolved Thread as Resolved and an Outdated one as Outdated, with its code",
         %{conn: conn, session: session} do
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
      render_async(view)
      render_hook(view, "near", %{"path" => "lib.rs"})
      render_async(view)

      assert has_element?(view, ~s([data-remote-thread="PRT_2"]), "Resolved by carol")
      refute has_element?(view, ~s([data-remote-thread="PRT_1"]), "Resolved")
      assert has_element?(view, ~s([data-remote-thread="PRT_3"]), "Outdated")
      assert has_element?(view, ~s([data-remote-thread="PRT_3"]), "fn long_gone")
    end

    test "shows a Thread on a whole file among the General ones", %{conn: conn, session: session} do
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
      render_async(view)

      assert has_element?(view, ~s(#general [data-remote-thread="PRT_4"]), "Split this file")
    end

    test "says why the Forge can't be read", %{
      conn: conn,
      session: session
    } do
      Fake.put(
        repo: "acme/web",
        number: 482,
        title: "Add retries",
        head_branch: "retries",
        changeset: %Changeset{files: [%FileDiff{path: "lib.rs"}]}
      )

      Fake.fail(
        %Akshually.Forge.PullRequest{host: "github.com", repo: "acme/web", number: 482},
        {:http, %Akshually.Forge.Host{host: "github.com"}, "timeout"}
      )

      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")

      assert render_async(view) =~ "couldn&#39;t reach github.com"
    end

    test "is read-only: no composer, no Approve, no Turn", %{conn: conn, session: session} do
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
      render_async(view)
      render_hook(view, "near", %{"path" => "lib.rs"})
      render_async(view)

      refute has_element?(view, "[data-hit]")
      refute has_element?(view, "[data-file-comment]")
      refute has_element?(view, "button", "Approve")
      refute has_element?(view, "button", "Comment on the Review")
      refute has_element?(view, "[data-turn]")
      assert has_element?(view, "button", "Close")
    end

    test "is not checked against the disk: the Forge is not asked again for it", %{
      conn: conn,
      session: session
    } do
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
      render_async(view)
      asked = Enum.count(Fake.calls(), &match?({:changeset, _}, &1))

      send(view.pid, :check_disk)
      render_async(view)

      assert Enum.count(Fake.calls(), &match?({:changeset, _}, &1)) == asked
    end

    test "can be closed, which ends the Session as Abandoned", %{conn: conn, session: session} do
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")

      view |> element("button", "Close") |> render_click()

      assert render(view) =~ "Abandoned"
    end
  end
end
