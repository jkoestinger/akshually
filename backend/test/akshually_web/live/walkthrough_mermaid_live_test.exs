defmodule AkshuallyWeb.WalkthroughMermaidLiveTest do
  use AkshuallyWeb.ConnCase

  import AkshuallyWeb.PublishLiveHelper

  alias Akshually.Reviewing
  alias Akshually.TestRepo

  test "attaches the Mermaid hook to Walkthrough Step bodies and updates the body DOM key across Steps and revisions",
       %{conn: conn} do
    repo = TestRepo.init!()

    {:ok, {session, _walkthrough}} =
      Reviewing.open_walkthrough(repo, %{
        "title" => "Architecture",
        "steps" => [
          %{
            "id" => "overview",
            "title" => "Overview",
            "body" => """
            First paragraph.

            ```mermaid
            graph TD
              A[Start] --> B[Middle]
            ```

            Between diagrams.

            ```mermaid
            sequenceDiagram
              Client->>Server: Request
            ```
            """
          },
          %{
            "id" => "details",
            "title" => "Details",
            "body" => """
            Second step diagram:

            ```mermaid
            graph LR
              X --> Y
            ```
            """
          },
          %{
            "id" => "plain",
            "title" => "Plain prose",
            "body" => "No diagrams here."
          }
        ]
      })

    {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")

    assert has_element?(
             view,
             "#walkthrough-step [data-mermaid-body][phx-hook='MermaidDiagrams'][phx-update='ignore']"
           )

    first_html = view |> element("#walkthrough-step [data-mermaid-body]") |> render()
    [first_id] = Regex.run(~r/id="([^"]+)"/, first_html, capture: :all_but_first)
    assert length(Regex.scan(~r/<pre><code class="language-mermaid">/, first_html)) == 2
    assert first_html =~ "Between diagrams."

    # Switching to Step 2 replaces the body container with a distinct DOM id and new diagram source.
    view |> element("[data-step-nav='next']") |> render_click()
    second_html = view |> element("#walkthrough-step [data-mermaid-body]") |> render()
    [second_id] = Regex.run(~r/id="([^"]+)"/, second_html, capture: :all_but_first)
    refute second_id == first_id
    assert second_html =~ "X --&gt; Y"
    refute second_html =~ "Client-&gt;&gt;Server"

    # Switching to a prose-only Step still swaps the body cleanly with no mermaid code blocks.
    view |> element("[data-step-nav='next']") |> render_click()
    third_html = view |> element("#walkthrough-step [data-mermaid-body]") |> render()
    [third_id] = Regex.run(~r/id="([^"]+)"/, third_html, capture: :all_but_first)
    refute third_id == second_id
    refute third_html =~ "language-mermaid"

    # Revising the active Step's body live produces a fresh DOM id and updated Mermaid source.
    assert {:ok, _} =
             Reviewing.update_walkthrough(session, %{
               "title" => "Architecture",
               "steps" => [
                 %{
                   "id" => "plain",
                   "title" => "Plain prose (now with diagram)",
                   "body" => """
                   Added diagram:

                   ```mermaid
                   graph TD
                     Rev1 --> Rev2
                   ```
                   """
                 }
               ]
             })

    revised_html = view |> element("#walkthrough-step [data-mermaid-body]") |> render()
    [revised_id] = Regex.run(~r/id="([^"]+)"/, revised_html, capture: :all_but_first)
    refute revised_id == third_id
    assert revised_html =~ ~s(<pre><code class="language-mermaid">)
    assert revised_html =~ "Rev1 --&gt; Rev2"
  end

  test "does not attach Mermaid rendering to Thread Comments or Rendered view", %{conn: conn} do
    repo = TestRepo.init!()

    mermaid_md = """
    Diagram note:

    ```mermaid
    graph TD
      A --> B
    ```
    """

    TestRepo.write!(repo, "README.md", mermaid_md)
    {:ok, session} = Reviewing.request_review(repo)
    {:ok, _thread} = Reviewing.start_thread(session, %{kind: :review}, mermaid_md)

    {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
    _ = render_async(view)

    # Thread Comment renders ordinary code block without Mermaid hook.
    assert has_element?(view, "[data-thread='T1'] pre code.language-mermaid")
    refute has_element?(view, "[data-thread='T1'] [phx-hook='MermaidDiagrams']")
    refute has_element?(view, "[data-thread='T1'] [data-mermaid-body]")

    # Rendered view of a markdown file renders ordinary code block without Mermaid hook.
    view |> element("[data-file='README.md'] button", "Rendered") |> render_click()
    _ = render_async(view)
    assert has_element?(view, "[data-file='README.md'] .rendered pre code.language-mermaid")
    refute has_element?(view, "[data-file='README.md'] [phx-hook='MermaidDiagrams']")
    refute has_element?(view, "[data-file='README.md'] [data-mermaid-body]")

    # No Mermaid hook anywhere on a Review without an active Walkthrough Step.
    refute has_element?(view, "[phx-hook='MermaidDiagrams']")
  end

  test "does not attach Mermaid rendering to Publish summaries", %{conn: conn} do
    {:ok, ctx} = mount_pull_request(conn)
    view = Keyword.fetch!(ctx, :view)

    mermaid_md = """
    ```mermaid
    graph TD
      A --> B
    ```
    """

    line(view, "new", 2) |> render_click()
    view |> element("#composer") |> render_submit(%{body: mermaid_md})

    open_publish_dialog(view)

    assert has_element?(view, "#publish [data-sent] pre code.language-mermaid")
    refute has_element?(view, "#publish [phx-hook='MermaidDiagrams']")
    refute has_element?(view, "#publish [data-mermaid-body]")
  end
end
