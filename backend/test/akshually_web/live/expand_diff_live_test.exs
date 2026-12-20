defmodule AkshuallyWeb.ExpandDiffLiveTest do
  use AkshuallyWeb.ConnCase

  alias Akshually.Changeset
  alias Akshually.Forge.Fake
  alias Akshually.Reviewing
  alias Akshually.TestRepo

  defp open_and_colour(conn, session, path) do
    {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
    render_async(view)
    render_hook(view, "near", %{"path" => path})
    render_async(view)
    view
  end

  defp setup_multi_hunk_repo do
    repo = TestRepo.init!()

    old_lines = for n <- 1..85, do: "def line_#{n}, do: #{n}"
    TestRepo.write!(repo, "app.ex", Enum.join(old_lines, "\n") <> "\n")
    TestRepo.write!(repo, "top.ex", "def first, do: 1\ndef second, do: 2\n")
    TestRepo.commit!(repo, "initial")

    new_lines =
      old_lines
      |> List.replace_at(29, "def line_30, do: :changed")
      |> List.replace_at(64, "def line_65, do: :changed")

    TestRepo.write!(repo, "app.ex", Enum.join(new_lines, "\n") <> "\n")
    TestRepo.write!(repo, "top.ex", "def first, do: :changed\ndef second, do: 2\n")
    {:ok, session} = Reviewing.request_review(repo)
    {repo, session}
  end

  defp forge_multi_hunk_changeset do
    old_lines = for n <- 1..40, do: "def line_#{n}, do: #{n}"
    new_lines = List.replace_at(old_lines, 29, "def line_30, do: :changed")
    old_text = Enum.join(old_lines, "\n") <> "\n"
    new_text = Enum.join(new_lines, "\n") <> "\n"

    diff = """
    diff --git a/app.ex b/app.ex
    --- a/app.ex
    +++ b/app.ex
    @@ -27,7 +27,7 @@
     def line_27, do: 27
     def line_28, do: 28
     def line_29, do: 29
    -def line_30, do: 30
    +def line_30, do: :changed
     def line_31, do: 31
     def line_32, do: 32
     def line_33, do: 33
    """

    %{
      Changeset.parse(diff)
      | read: fn
          :old, _ -> old_text
          :new, _ -> new_text
        end
    }
  end

  describe "expanding hidden context lines" do
    test "expands 20 lines upward above the first hunk and removes the @@ marker once 0 remain",
         %{conn: conn} do
      {_repo, session} = setup_multi_hunk_repo()
      view = open_and_colour(conn, session, "app.ex")

      assert has_element?(
               view,
               ~s([data-file="app.ex"] [data-expand-hunk="0"]),
               "26 hidden lines"
             )

      view |> element(~s([data-file="app.ex"] [data-expand-hunk="0"])) |> render_click()

      assert has_element?(view, ~s([data-file="app.ex"] [data-expand-hunk="0"]), "6 hidden lines")
      assert has_element?(view, ~s([data-file="app.ex"] [data-kind="context"][data-line="7"]))
      refute has_element?(view, ~s([data-file="app.ex"] [data-kind="context"][data-line="6"]))

      view |> element(~s([data-file="app.ex"] [data-expand-hunk="0"])) |> render_click()

      refute has_element?(view, ~s([data-file="app.ex"] [data-expand-hunk="0"]))
      assert has_element?(view, ~s([data-file="app.ex"] [data-kind="context"][data-line="1"]))
    end

    test "offers directional controls between hunks when > 20 lines remain and removes the @@ marker at 0",
         %{conn: conn} do
      {_repo, session} = setup_multi_hunk_repo()
      view = open_and_colour(conn, session, "app.ex")

      assert has_element?(
               view,
               ~s([data-file="app.ex"] [data-expand-gap="1"][data-expand-direction="down"])
             )

      assert has_element?(
               view,
               ~s([data-file="app.ex"] [data-expand-gap="1"][data-expand-direction="up"])
             )

      assert has_element?(
               view,
               ~s([data-file="app.ex"] [data-expand-hunk="1"]),
               "28 hidden lines"
             )

      view
      |> element(~s([data-file="app.ex"] [data-expand-gap="1"][data-expand-direction="down"]))
      |> render_click()

      assert has_element?(view, ~s([data-file="app.ex"] [data-kind="context"][data-line="34"]))
      assert has_element?(view, ~s([data-file="app.ex"] [data-kind="context"][data-line="53"]))
      assert has_element?(view, ~s([data-file="app.ex"] [data-expand-hunk="1"]), "8 hidden lines")

      refute has_element?(
               view,
               ~s([data-file="app.ex"] [data-expand-gap="1"][data-expand-direction="down"])
             )

      view |> element(~s([data-file="app.ex"] [data-expand-hunk="1"])) |> render_click()

      refute has_element?(view, ~s([data-file="app.ex"] [data-expand-hunk="1"]))
      assert has_element?(view, ~s([data-file="app.ex"] [data-kind="context"][data-line="61"]))
    end

    test "expands trailing hidden lines below the last hunk and removes the footer bar at 0",
         %{conn: conn} do
      {_repo, session} = setup_multi_hunk_repo()
      view = open_and_colour(conn, session, "app.ex")

      assert has_element?(
               view,
               ~s([data-file="app.ex"] [data-kind="expand"] [data-expand-gap="trailing"]),
               "17 hidden lines"
             )

      view
      |> element(~s([data-file="app.ex"] [data-kind="expand"] [data-expand-gap="trailing"]))
      |> render_click()

      refute has_element?(view, ~s([data-file="app.ex"] [data-kind="expand"]))
      assert has_element?(view, ~s([data-file="app.ex"] [data-kind="context"][data-line="85"]))
    end

    test "keeps a first hunk starting at line 1 static and non-expandable", %{conn: conn} do
      {_repo, session} = setup_multi_hunk_repo()
      view = open_and_colour(conn, session, "top.ex")

      assert has_element?(view, ~s([data-file="top.ex"] [data-kind="hunk"]))
      refute has_element?(view, ~s([data-file="top.ex"] [data-expand-hunk]))
      refute has_element?(view, ~s([data-file="top.ex"] [data-kind="expand"]))
    end

    test "renders expanded context lines and expandable controls in side-by-side layout", %{
      conn: conn
    } do
      {_repo, session} = setup_multi_hunk_repo()
      view = open_and_colour(conn, session, "app.ex")

      view
      |> element(~s(button[data-layout-choice][phx-value-layout="side_by_side"]))
      |> render_click()

      view |> element(~s([data-file="app.ex"] [data-expand-hunk="0"])) |> render_click()

      assert has_element?(
               view,
               ~s([data-file="app.ex"] [data-kind="context"][data-side="old"][data-line="7"])
             )

      assert has_element?(
               view,
               ~s([data-file="app.ex"] [data-kind="context"][data-side="new"][data-line="7"])
             )
    end
  end

  describe "commentability and inline Threads on expanded lines" do
    test "local Review allows commenting on expanded lines without duplicating the composer in General",
         %{conn: conn} do
      {_repo, session} = setup_multi_hunk_repo()
      view = open_and_colour(conn, session, "app.ex")

      view |> element(~s([data-file="app.ex"] [data-expand-hunk="0"])) |> render_click()

      view
      |> element(~s([data-file="app.ex"] button.line-hit[data-anchor="app.ex:new:10"]))
      |> render_click()

      assert has_element?(view, ~s([data-file="app.ex"] .viewer #composer))
      refute has_element?(view, ~s(#general #composer))

      view
      |> form("#composer", %{body: "Comment on expanded line"})
      |> render_submit()

      assert has_element?(
               view,
               ~s([data-file="app.ex"] .viewer article),
               "Comment on expanded line"
             )
    end

    test "existing line Thread outside a hunk moves from above the diff to inline once expanded",
         %{conn: conn} do
      {_repo, session} = setup_multi_hunk_repo()

      {:ok, thread} =
        Reviewing.start_thread(
          session,
          %{kind: :lines, path: "app.ex", side: :new, start: 10, end: 10},
          "Outside hunk note"
        )

      view = open_and_colour(conn, session, "app.ex")

      assert has_element?(
               view,
               ~s([data-file="app.ex"] #thread-#{thread.id}),
               "Outside hunk note"
             )

      refute has_element?(view, ~s([data-file="app.ex"] .viewer #thread-#{thread.id}))

      view |> element(~s([data-file="app.ex"] [data-expand-hunk="0"])) |> render_click()

      assert has_element?(view, ~s([data-file="app.ex"] .viewer #thread-#{thread.id}))
    end

    test "GitHub Pull Requests render expanded lines as read-only while keeping diff lines commentable",
         %{conn: conn} do
      Fake.reset()

      Fake.put(
        repo: "acme/web",
        number: 501,
        title: "Update app",
        head_branch: "update-app",
        changeset: forge_multi_hunk_changeset(),
        threads: []
      )

      {:ok, session} = Reviewing.open_pull_request("https://github.com/acme/web/pull/501")
      view = open_and_colour(conn, session, "app.ex")

      view |> element(~s([data-file="app.ex"] [data-expand-hunk="0"])) |> render_click()

      # Expanded line 10 has no comment hit target on GitHub Pull Requests.
      assert has_element?(view, ~s([data-file="app.ex"] [data-kind="context"][data-line="10"]))

      refute has_element?(
               view,
               ~s([data-file="app.ex"] button.line-hit[data-anchor="app.ex:new:10"])
             )

      refute has_element?(
               view,
               ~s([data-file="app.ex"] button.line-hit[data-anchor="app.ex:old:10"])
             )

      # Original diff line 30 remains commentable.
      assert has_element?(
               view,
               ~s([data-file="app.ex"] button.line-hit[data-anchor="app.ex:new:30"])
             )
    end

    @tag :tmp_dir
    test "GitLab Pull Requests allow starting a Thread on an expanded line", %{
      conn: conn,
      tmp_dir: tmp
    } do
      config = Path.join(tmp, "config.toml")
      File.write!(config, ~s([[hosts]]\nkind = "gitlab"\nhost = "gitlab.example.com"\n))
      previous = Application.fetch_env!(:akshually, :config_file)
      Application.put_env(:akshually, :config_file, config)
      on_exit(fn -> Application.put_env(:akshually, :config_file, previous) end)

      Fake.reset()
      url = "https://gitlab.example.com/platform/infra/-/merge_requests/98"

      Fake.put(
        host: "gitlab.example.com",
        repo: "platform/infra",
        number: 98,
        title: "Update app",
        url: url,
        changeset: forge_multi_hunk_changeset(),
        threads: []
      )

      {:ok, session} = Reviewing.open_pull_request(url)
      view = open_and_colour(conn, session, "app.ex")

      view |> element(~s([data-file="app.ex"] [data-expand-hunk="0"])) |> render_click()

      view
      |> element(~s([data-file="app.ex"] button.line-hit[data-anchor="app.ex:new:10"]))
      |> render_click()

      view
      |> form("#composer", %{body: "GitLab expanded comment"})
      |> render_submit()

      assert has_element?(
               view,
               ~s([data-file="app.ex"] .viewer article),
               "GitLab expanded comment"
             )
    end
  end

  describe "Search mark alignment and expansion lifecycle" do
    test "Search marks remain on the exact matching diff lines after expanding gaps and removing @@ markers",
         %{conn: conn} do
      {_repo, session} = setup_multi_hunk_repo()
      view = open_and_colour(conn, session, "app.ex")

      render_click(view, "search_open", %{})
      render_change(view, "search", %{"query" => ":changed"})
      render_async(view)

      view |> element(~s([data-file="app.ex"] [data-expand-hunk="0"])) |> render_click()
      view |> element(~s([data-file="app.ex"] [data-expand-hunk="0"])) |> render_click()
      view |> element(~s([data-file="app.ex"] [data-expand-hunk="1"])) |> render_click()
      view |> element(~s([data-file="app.ex"] [data-expand-hunk="1"])) |> render_click()

      assert has_element?(
               view,
               ~s([data-file="app.ex"] [data-kind="added"][data-line="30"][data-search="current"])
             )

      assert has_element?(
               view,
               ~s([data-file="app.ex"] [data-kind="added"][data-line="65"][data-search="match"])
             )

      refute has_element?(view, ~s([data-file="app.ex"] [data-kind="context"][data-search]))
    end

    test "expansion persists across folding and unfolding a file", %{conn: conn} do
      {_repo, session} = setup_multi_hunk_repo()
      view = open_and_colour(conn, session, "app.ex")

      view |> element(~s([data-file="app.ex"] [data-expand-hunk="0"])) |> render_click()
      view |> element(~s(button[data-fold-toggle="app.ex"])) |> render_click()
      view |> element(~s(button[data-fold-toggle="app.ex"])) |> render_click()

      assert has_element?(view, ~s([data-file="app.ex"] [data-kind="context"][data-line="7"]))
    end

    test "expansion persists across toggling the Diff layout", %{conn: conn} do
      {_repo, session} = setup_multi_hunk_repo()
      view = open_and_colour(conn, session, "app.ex")

      view |> element(~s([data-file="app.ex"] [data-expand-hunk="0"])) |> render_click()

      view
      |> element(~s(button[data-layout-choice][phx-value-layout="side_by_side"]))
      |> render_click()

      assert has_element?(
               view,
               ~s([data-file="app.ex"] [data-kind="context"][data-side="new"][data-line="7"])
             )

      view
      |> element(~s(button[data-layout-choice][phx-value-layout="stacked"]))
      |> render_click()

      assert has_element?(view, ~s([data-file="app.ex"] [data-kind="context"][data-line="7"]))
    end

    test "expansion resets when the Changeset reloads", %{conn: conn} do
      {repo, session} = setup_multi_hunk_repo()
      view = open_and_colour(conn, session, "app.ex")

      view |> element(~s([data-file="app.ex"] [data-expand-hunk="0"])) |> render_click()
      assert has_element?(view, ~s([data-file="app.ex"] [data-kind="context"][data-line="7"]))

      TestRepo.write!(repo, "top.ex", "def first, do: :updated_again\ndef second, do: 2\n")
      render_hook(view, "reload", %{})
      render_async(view)
      render_hook(view, "near", %{"path" => "app.ex"})
      render_async(view)

      refute has_element?(view, ~s([data-file="app.ex"] [data-kind="context"][data-line="7"]))

      assert has_element?(
               view,
               ~s([data-file="app.ex"] [data-expand-hunk="0"]),
               "26 hidden lines"
             )
    end
  end
end
