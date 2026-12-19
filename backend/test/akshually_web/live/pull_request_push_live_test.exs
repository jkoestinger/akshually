defmodule AkshuallyWeb.PullRequestPushLiveTest do
  # The Window on a Pull Request while it receives pushes: the Forge is polled, a push is
  # offered as a reload and never swapped in unasked, a merged or closed Pull Request says so,
  # and a poll that fails changes nothing. The Forge is the fake one; its timer is replaced by
  # `send(view.pid, :check_forge)`.
  use AkshuallyWeb.ConnCase

  alias Akshually.Changeset
  alias Akshually.Changeset.FileDiff
  alias Akshually.Forge.Fake
  alias Akshually.Forge.RemoteThread
  alias Akshually.Reviewing
  alias Akshually.Reviewing.Thread
  alias Akshually.TestRepo

  @url "https://github.com/acme/web/pull/482"

  defp changeset(lines) do
    patch = "@@ -0,0 +1,#{length(lines)} @@\n" <> Enum.map_join(lines, &("+" <> &1 <> "\n"))

    %Changeset{
      files: [%FileDiff{path: "lib.rs", lines: Changeset.parse_patch(patch)}],
      read: fn
        :old, "lib.rs" -> ""
        :new, "lib.rs" -> Enum.map_join(lines, &(&1 <> "\n"))
      end
    }
  end

  setup %{conn: conn} do
    Fake.reset()

    place =
      Fake.put(
        repo: "acme/web",
        number: 482,
        title: "Add retries",
        head_sha: "head1",
        changeset: changeset(["fn first() {}", "fn second() {}"]),
        threads: [
          %RemoteThread{
            id: "PRT_1",
            kind: :lines,
            path: "lib.rs",
            side: :new,
            start_line: 1,
            end_line: 1,
            comments: [%RemoteThread.Comment{author: "bob", body: "Why first?"}]
          }
        ]
      )

    {:ok, session} = Reviewing.open_pull_request(@url)
    {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
    show(view)
    {:ok, place: place, session: session, view: view}
  end

  defp code(view), do: view |> render() |> String.replace(~r/<[^>]*>|\s/, "")

  defp show(view) do
    render_async(view)
    render_async(view)
    render_hook(view, "near", %{"path" => "lib.rs"})
    render_async(view)
  end

  defp poll(view) do
    send(view.pid, :check_forge)
    render_async(view)
  end

  defp update_calls, do: Enum.filter(Fake.calls(), &match?({:update, _}, &1))

  describe "a push" do
    test "is offered as a reload, and the diff the human is reading stays as it was",
         %{place: place, view: view} do
      Fake.push(place, head_sha: "head2", changeset: changeset(["fn pushed() {}"]))

      poll(view)

      assert has_element?(view, "[data-reload-offer]", "pushed")
      assert code(view) =~ "fnfirst(){}"
      refute code(view) =~ "fnpushed(){}"
    end

    test "is offered as an alert with a Reload button, text left and button right",
         %{place: place, view: view} do
      Fake.push(place, head_sha: "head2")

      poll(view)

      assert has_element?(
               view,
               "div[data-reload-offer][role=alert].alert.alert-info.justify-between > span",
               "New commits were pushed to the Pull Request."
             )

      assert has_element?(
               view,
               "[data-reload-offer] > button.btn.btn-sm[phx-click=reload]",
               "Reload"
             )
    end

    test "that the backend saw is offered to a Window that opens later, and to one open",
         %{conn: conn, place: place, session: session, view: view} do
      start_supervised!(Akshually.PullRequestWatch)
      Fake.push(place, head_sha: "head2")

      Akshually.PullRequestWatch.check(session.id)

      Akshually.Poll.until("the push seen", fn ->
        Akshually.PullRequestWatch.status(session.id).pushed?
      end)

      {:ok, later, _html} = live(conn, ~p"/sessions/#{session.id}")

      assert has_element?(later, "[data-reload-offer]", "pushed")
      assert render(view) =~ "data-reload-offer"
    end

    test "is not offered when nothing was pushed, and costs no more than a conditional request",
         %{view: view} do
      poll(view)
      poll(view)

      refute has_element?(view, "[data-reload-offer]")
      assert length(update_calls()) == 2
    end

    test "stays on offer when the Session is read again", %{
      place: place,
      session: session,
      view: view
    } do
      Fake.push(place, head_sha: "head2")
      poll(view)

      Akshually.Reviewing.Thread
      |> Ash.Seed.seed!(%{session_id: session.id, number: 1, kind: :review})

      render(view)
      assert has_element?(view, "[data-reload-offer]")
    end

    test "is shown on Reload, which re-anchors the Threads and takes the Threads of the Forge",
         %{place: place, session: session, view: view} do
      _mine =
        Ash.Seed.seed!(Thread, %{
          session_id: session.id,
          number: 1,
          kind: :lines,
          path: "lib.rs",
          side: :new,
          start_line: 2,
          end_line: 2,
          excerpt: "fn second() {}\n"
        })

      Fake.push(place,
        head_sha: "head2",
        changeset: changeset(["fn pushed() {}", "fn first() {}", "fn second() {}"])
      )

      poll(view)
      view |> element("[data-reload-offer] button", "Reload") |> render_click()
      show(view)

      refute has_element?(view, "[data-reload-offer]")
      assert code(view) =~ "fnpushed(){}"
      assert [%{start_line: 3, outdated: false}] = Reviewing.threads(session)
    end

    test "brings the Threads the Forge has at the new head", %{place: place, view: view} do
      new = %RemoteThread{
        id: "PRT_9",
        kind: :file,
        path: "lib.rs",
        comments: [%RemoteThread.Comment{author: "carol", body: "Added after the push"}]
      }

      Fake.push(place, head_sha: "head2", threads: [new], changeset: changeset(["fn two() {}"]))
      poll(view)
      view |> element("[data-reload-offer] button", "Reload") |> render_click()
      show(view)

      assert render(view) =~ "Added after the push"
      refute render(view) =~ "Why first?"
    end

    test "is offered again once a later push follows a reload", %{place: place, view: view} do
      Fake.push(place, head_sha: "head2", changeset: changeset(["fn two() {}"]))
      poll(view)
      view |> element("[data-reload-offer] button", "Reload") |> render_click()
      show(view)

      poll(view)
      refute has_element?(view, "[data-reload-offer]")

      Fake.push(place, head_sha: "head3", changeset: changeset(["fn three() {}"]))
      poll(view)
      assert has_element?(view, "[data-reload-offer]")
    end
  end

  describe "a Pull Request merged or closed on the Forge" do
    test "is shown as such, and the Threads and Drafts stay", %{
      place: place,
      session: session,
      view: view
    } do
      draft =
        Ash.Seed.seed!(Thread, %{session_id: session.id, number: 1, kind: :review})

      Fake.push(place, state: :merged)
      poll(view)

      assert has_element?(
               view,
               "div[data-pull-request-state=merged][role=status].alert.alert-warning",
               "This Pull Request was merged on its Forge."
             )

      assert render(view) =~ "Why first?"
      assert Enum.map(Reviewing.threads(session), & &1.id) == [draft.id]

      Fake.push(place, state: :closed)
      poll(view)
      assert has_element?(view, "[data-pull-request-state=closed]", "closed")
    end

    test "is not shown while it is open", %{view: view} do
      poll(view)
      refute has_element?(view, "[data-pull-request-state]")
    end
  end

  describe "a poll that fails" do
    test "leaves the Session alone and is tried again later", %{place: place, view: view} do
      Fake.fail(place, {:http, %Akshually.Forge.Host{host: "github.com"}, "econnrefused"})
      Fake.push(place, head_sha: "head2")

      html = poll(view)

      refute has_element?(view, "[data-reload-offer]")
      refute html =~ "econnrefused"
      assert code(view) =~ "fnfirst(){}"

      Fake.heal(place)
      poll(view)
      assert has_element?(view, "[data-reload-offer]")
    end
  end

  describe "no polling" do
    test "happens in a Window on local work" do
      repo = TestRepo.init!()
      TestRepo.write!(repo, "lib.rs", "x\n")
      {:ok, session} = Reviewing.request_review(repo)
      {:ok, view, _html} = live(build_conn(), ~p"/sessions/#{session.id}")
      render_async(view)

      Fake.reset()
      poll(view)

      assert Fake.calls() == []
    end

    test "happens in a Window on a Pull Request that has ended", %{session: session, view: view} do
      {:ok, _session} = Reviewing.abandon(session)
      Fake.reset_calls()

      poll(view)

      assert update_calls() == []
    end
  end
end
