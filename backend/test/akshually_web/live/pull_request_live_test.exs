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

    changeset = Fake.lib_changeset()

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

    test "shows a Resolved Thread collapsed under who resolved it, its Comments inside", %{
      conn: conn,
      session: session
    } do
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
      render_async(view)
      render_hook(view, "near", %{"path" => "lib.rs"})
      render_async(view)

      resolved = ~s([data-remote-thread="PRT_2"])

      assert has_element?(
               view,
               "#{resolved} details:not([open]) summary .badge-success",
               "Resolved by carol"
             )

      assert has_element?(view, "#{resolved} details strong", "not")
      refute has_element?(view, "#{resolved} header", "Resolved")
    end

    test "shows an Outdated Thread open, with its code", %{conn: conn, session: session} do
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
      render_async(view)
      render_hook(view, "near", %{"path" => "lib.rs"})
      render_async(view)

      assert has_element?(view, ~s([data-remote-thread="PRT_3"]), "Outdated")
      assert has_element?(view, ~s([data-remote-thread="PRT_3"]), "fn long_gone")
      refute has_element?(view, ~s([data-remote-thread="PRT_3"] details))
    end

    test "leaves the Outdated Badge at its full colour in the Thread's muted header", %{
      conn: conn,
      session: session
    } do
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
      render_async(view)
      render_hook(view, "near", %{"path" => "lib.rs"})
      render_async(view)

      header = ~s([data-remote-thread="PRT_3"] header)
      assert has_element?(view, ~s(#{header} > span[class~="text-base-content/70"]), "lib.rs")
      assert has_element?(view, "#{header} > .badge", "Outdated")
      refute has_element?(view, ~s(.badge[class~="text-base-content/70"]))
      refute has_element?(view, ~s([class~="text-base-content/70"] .badge))
      refute has_element?(view, ~s([class*="opacity-"] .badge))
    end

    test "shows a Thread that is not Resolved open", %{conn: conn, session: session} do
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
      render_async(view)
      render_hook(view, "near", %{"path" => "lib.rs"})
      render_async(view)

      refute has_element?(view, ~s([data-remote-thread="PRT_1"] details))
    end

    test "shows a Thread on a whole file under its file header, not in General", %{
      conn: conn,
      session: session
    } do
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
      render_async(view)

      assert has_element?(
               view,
               ~s([data-file="lib.rs"] > h2 + article[data-remote-thread="PRT_4"][data-anchor-kind="file"]),
               "Split this file"
             )

      refute has_element?(view, ~s(#general [data-remote-thread="PRT_4"]))
    end

    test "shows an Outdated Thread in Outdated, not in General or the diff", %{
      conn: conn,
      session: session
    } do
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")

      render_async(view)

      assert has_element?(view, ~s(section#outdated > article[data-remote-thread="PRT_3"]))
      refute has_element?(view, ~s(#general [data-remote-thread="PRT_3"]))
      refute has_element?(view, ~s(#diffs [data-remote-thread="PRT_3"]))
    end

    test "shows a Thread on lines in the diff, not in General", %{conn: conn, session: session} do
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
      render_async(view)

      render_hook(view, "near", %{"path" => "lib.rs"})
      render_async(view)

      assert has_element?(view, ~s(#diffs [data-remote-thread="PRT_1"]))
      refute has_element?(view, ~s(#general [data-remote-thread="PRT_1"]))
      refute has_element?(view, ~s(#outdated [data-remote-thread="PRT_1"]))
    end

    test "says in General that the Threads on the Forge can't be shown, and why", %{
      conn: conn,
      session: session
    } do
      Fake.fail(
        %Akshually.Forge.PullRequest{host: "github.com", repo: "acme/web", number: 482},
        {:http, %Akshually.Forge.Host{host: "github.com"}, "timeout"}
      )

      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
      render_async(view)

      assert has_element?(
               view,
               "section#general > div[role=alert].alert.alert-warning",
               "can't show the Threads already on the Pull Request: couldn't reach github.com"
             )

      refute has_element?(view, "#general [data-remote-thread]")
    end

    @tag :capture_log
    test "stays up and falls back in General when loading the Forge's Threads crashes", %{
      conn: conn,
      session: session
    } do
      Fake.fail(
        %Akshually.Forge.PullRequest{host: "github.com", repo: "acme/web", number: 482},
        {:unrecognised, "boom"}
      )

      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
      render_async(view)

      assert Process.alive?(view.pid)

      assert has_element?(
               view,
               "section#general > div[role=alert].alert.alert-warning",
               "can't show the Threads already on the Pull Request: something went wrong"
             )

      refute has_element?(view, "#general [data-remote-thread]")
    end

    test "has the header send Publish and Close, the title above the Pull Request's name", %{
      conn: conn,
      session: session
    } do
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")

      assert has_element?(view, "h1.truncate", "Add retries")
      assert has_element?(view, "h1 + p.truncate", Reviewing.name(session))
      assert has_element?(view, "button.btn.btn-primary[phx-click=open_publish]", "Publish…")
      assert has_element?(view, "button.btn[phx-click=ask_close]", "Close")
      refute has_element?(view, "[phx-click=ask_approve]")
      refute has_element?(view, "[data-waiting]")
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

    test "has no Approve and no Turn: its Verdict is given by Publishing", %{
      conn: conn,
      session: session
    } do
      {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
      render_async(view)

      refute has_element?(view, "button", "Approve")
      refute has_element?(view, "[data-turn]")
      assert has_element?(view, "button", "Publish…")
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
      view |> element("[data-confirm-end] button", "Close Session") |> render_click()

      assert render(view) =~ "Abandoned"
    end
  end
end
