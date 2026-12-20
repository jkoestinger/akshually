defmodule AkshuallyWeb.WalkthroughMermaidLiveTest do
  use AkshuallyWeb.ConnCase

  import AkshuallyWeb.PublishLiveHelper

  alias Akshually.Reviewing
  alias Akshually.TestRepo

  test "sends a content-security-policy header blocking outbound requests", %{conn: conn} do
    conn = get(conn, ~p"/")

    [csp] = get_resp_header(conn, "content-security-policy")
    assert csp =~ "default-src 'self'"
    assert csp =~ "img-src 'self' data:"
    assert csp =~ "object-src 'none'"
    assert csp =~ "frame-ancestors 'none'"
  end

  test "attaches the Mermaid hook and renders fenced mermaid blocks in a Walkthrough Step", %{
    conn: conn
  } do
    session = open_mermaid_walkthrough()

    {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
    html = view |> element("#walkthrough-step [data-mermaid-body]") |> render()

    assert has_element?(
             view,
             "#walkthrough-step [data-mermaid-body][phx-hook='MermaidDiagrams'][phx-update='ignore']"
           )

    assert length(Regex.scan(~r/<pre><code class="language-mermaid">/, html)) == 2
    assert html =~ "Between diagrams."
  end

  test "assigns a fresh body DOM id when stepping with next navigation", %{conn: conn} do
    session = open_mermaid_walkthrough()
    {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
    first_id = mermaid_body_id(view)

    view |> element("[data-step-nav='next']") |> render_click()
    second_html = view |> element("#walkthrough-step [data-mermaid-body]") |> render()

    refute mermaid_body_id(view) == first_id
    assert second_html =~ "X --&gt; Y"
    refute second_html =~ "Client-&gt;&gt;Server"
  end

  test "assigns a fresh body DOM id when selecting a Step directly with select_step", %{
    conn: conn
  } do
    session = open_mermaid_walkthrough()
    {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
    first_id = mermaid_body_id(view)

    view |> element("[data-step-item='plain']") |> render_click()
    plain_html = view |> element("#walkthrough-step [data-mermaid-body]") |> render()

    refute mermaid_body_id(view) == first_id
    refute plain_html =~ "language-mermaid"
    assert plain_html =~ "No diagrams here."
  end

  test "assigns a fresh body DOM id when the active Step body is revised live", %{conn: conn} do
    session = open_mermaid_walkthrough()
    {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
    view |> element("[data-step-item='plain']") |> render_click()
    before_id = mermaid_body_id(view)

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

    refute mermaid_body_id(view) == before_id
    assert revised_html =~ ~s(<pre><code class="language-mermaid">)
    assert revised_html =~ "Rev1 --&gt; Rev2"
  end

  test "does not attach Mermaid rendering to Thread Comments", %{conn: conn} do
    repo = TestRepo.init!()
    mermaid_md = mermaid_snippet()
    {:ok, session} = Reviewing.request_review(repo)
    {:ok, _thread} = Reviewing.start_thread(session, %{kind: :review}, mermaid_md)

    {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
    _ = render_async(view)

    assert has_element?(view, "[data-thread='T1'] pre code.language-mermaid")
    refute has_element?(view, "[data-thread='T1'] [phx-hook='MermaidDiagrams']")
    refute has_element?(view, "[data-thread='T1'] [data-mermaid-body]")
    refute has_element?(view, "[phx-hook='MermaidDiagrams']")
  end

  test "does not attach Mermaid rendering to Rendered markdown files", %{conn: conn} do
    repo = TestRepo.init!()
    TestRepo.write!(repo, "README.md", mermaid_snippet())
    {:ok, session} = Reviewing.request_review(repo)
    {:ok, view, _html} = live(conn, ~p"/sessions/#{session.id}")
    _ = render_async(view)

    view |> element("[data-file='README.md'] button", "Rendered") |> render_click()
    _ = render_async(view)

    assert has_element?(view, "[data-file='README.md'] .rendered pre code.language-mermaid")
    refute has_element?(view, "[data-file='README.md'] [phx-hook='MermaidDiagrams']")
    refute has_element?(view, "[data-file='README.md'] [data-mermaid-body]")
  end

  test "does not attach Mermaid rendering to Publish summaries", %{conn: conn} do
    {:ok, ctx} = mount_pull_request(conn)
    view = Keyword.fetch!(ctx, :view)

    line(view, "new", 2) |> render_click()
    view |> element("#composer") |> render_submit(%{body: mermaid_snippet()})
    open_publish_dialog(view)

    assert has_element?(view, "#publish [data-sent] pre code.language-mermaid")
    refute has_element?(view, "#publish [phx-hook='MermaidDiagrams']")
    refute has_element?(view, "#publish [data-mermaid-body]")
  end

  defp mermaid_body_id(view) do
    html = view |> element("#walkthrough-step [data-mermaid-body]") |> render()
    [id] = Regex.run(~r/id="([^"]+)"/, html, capture: :all_but_first)
    id
  end

  defp mermaid_snippet do
    """
    Diagram note:

    ```mermaid
    graph TD
      A --> B
    ```
    """
  end

  defp open_mermaid_walkthrough do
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

    session
  end
end
