defmodule AkshuallyWeb.WholeBranchLiveTest do
  # After the agent's `start` the Window shows what changed since it, and lets the human see
  # the whole branch instead, as the Rust app's full view did.
  use AkshuallyWeb.ConnCase

  alias Akshually.Reviewing
  alias Akshually.TestRepo

  setup %{conn: conn} do
    repo = TestRepo.init!()
    TestRepo.write!(repo, "human.rs", "fn human() {}\n")
    :ok = Reviewing.start(repo)
    TestRepo.write!(repo, "agent.rs", "fn agent() {}\n")
    {:ok, session} = Reviewing.request_review(repo)
    {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
    show(view)
    {:ok, view: view}
  end

  defp show(view) do
    render_async(view)
    render_async(view)
    for path <- ["agent.rs", "human.rs"], do: render_hook(view, "near", %{"path" => path})
    render_async(view)
  end

  test "starts on what changed since start, and offers the whole branch", %{view: view} do
    assert has_element?(view, ~s([data-file="agent.rs"]))
    refute has_element?(view, ~s([data-file="human.rs"]))
    assert has_element?(view, "button", "Whole branch")
  end

  test "a line only the whole branch has takes no Thread, and says so", %{view: view} do
    view |> element("button", "Whole branch") |> render_click()
    show(view)

    render_hook(view, "select_line", %{"path" => "human.rs", "side" => "new", "line" => "1"})
    refute has_element?(view, "#composer")
  end

  test "the whole branch shows the work from before start as well, and back", %{view: view} do
    view |> element("button", "Whole branch") |> render_click()
    show(view)

    assert has_element?(view, ~s([data-file="human.rs"]))
    assert has_element?(view, ~s([data-file="agent.rs"]))

    view |> element("button", "Since Session base") |> render_click()
    show(view)

    refute has_element?(view, ~s([data-file="human.rs"]))
  end

  @changes_shown ~s(div.join[role=group][aria-label="Changes shown"])
  @view_button "#{@changes_shown} > button.btn.btn-sm.join-item[phx-click=show_changes]"

  test "has the Changes shown choice name what each button sends and which is chosen", %{
    view: view
  } do
    assert has_element?(
             view,
             ~s(#{@view_button}[phx-value-view=full][aria-pressed=true].btn-active),
             "Since Session base"
           )

    assert has_element?(
             view,
             ~s(#{@view_button}[phx-value-view=whole_branch][aria-pressed=false]),
             "Whole branch"
           )

    refute has_element?(view, "#{@changes_shown} > .btn-active[phx-value-view=whole_branch]")
    refute has_element?(view, "#{@changes_shown} > [phx-value-view=since_last_round]")
    refute has_element?(view, "#diffs #{@changes_shown}")
  end

  test "has the pressed button of the Changes shown choice follow the choice", %{view: view} do
    view |> element("#{@changes_shown} > [phx-value-view=whole_branch]") |> render_click()

    assert has_element?(
             view,
             ~s(#{@view_button}[phx-value-view=whole_branch][aria-pressed=true].btn-active)
           )

    assert has_element?(view, ~s(#{@view_button}[phx-value-view=full][aria-pressed=false]))
    refute has_element?(view, "#{@changes_shown} > .btn-active[phx-value-view=full]")
  end
end
