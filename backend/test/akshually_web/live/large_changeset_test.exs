defmodule AkshuallyWeb.LargeChangesetTest do
  use AkshuallyWeb.ConnCase

  alias Akshually.Reviewing
  alias Akshually.TestRepo

  @files 100
  @lines_per_file 50
  @budget_ms 2_000

  # 5,000 changed lines over 100 files: each file is 50 added lines of Rust, in a repository
  # that already has the files committed with a different body, so lines are removed too.
  setup do
    repo = TestRepo.init!()

    for n <- 1..@files do
      TestRepo.write!(repo, "src/m#{n}.rs", body(n, "old", @lines_per_file))
    end

    TestRepo.commit!(repo, "the files")

    for n <- 1..@files do
      TestRepo.write!(repo, "src/m#{n}.rs", body(n, "new", @lines_per_file))
    end

    {:ok, session} = Reviewing.request_review(repo)
    {:ok, session: session}
  end

  defp body(n, word, lines) do
    Enum.map_join(1..lines, fn i -> "let #{word}_#{n}_#{i} = \"text #{i}\"; // note\n" end)
  end

  test "opens within two seconds and renders the files that are near", %{
    conn: conn,
    session: session
  } do
    {micros, view} =
      :timer.tc(fn ->
        {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
        render_async(view, 5_000)

        # What fits the first screens: the browser reports these as near.
        for n <- 1..8, do: render_hook(view, "near", %{"path" => "src/m#{n}.rs"})
        render_async(view, 5_000)
        view
      end)

    IO.puts(
      "\nopened #{@files} files, #{@files * @lines_per_file} changed lines, in #{div(micros, 1000)} ms"
    )

    assert micros < @budget_ms * 1000
    assert has_element?(view, ~s([data-file="src/m1.rs"][data-state="shown"]))
    assert has_element?(view, ~s([data-file="src/m100.rs"][data-state="waiting"]))
    assert has_element?(view, ~s([data-file="src/m1.rs"] [class^="l-string"]))
  end

  test "renders any file when it comes near, however far down", %{conn: conn, session: session} do
    {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
    render_async(view, 5_000)

    {micros, _} =
      :timer.tc(fn ->
        render_hook(view, "near", %{"path" => "src/m100.rs"})
        render_async(view, 5_000)
      end)

    IO.puts("\nrendered one file of #{@lines_per_file * 2} lines in #{div(micros, 1000)} ms")
    assert has_element?(view, ~s([data-file="src/m100.rs"][data-state="shown"]))
  end
end
