defmodule AkshuallyWeb.PublishLiveHelper do
  @moduledoc """
  Shared setup and LiveView helpers for Pull Request Draft, remote Thread, and Publish
  LiveView test suites.
  """

  use Boundary, top_level?: true, check: [in: false, out: false]

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Akshually.Forge.Fake
  alias Akshually.Forge.PullRequest
  alias Akshually.Forge.RemoteThread
  alias Akshually.Reviewing

  @endpoint AkshuallyWeb.Endpoint
  @url "https://github.com/acme/web/pull/482"

  @doc """
  Resets the fake Forge with `acme/web#482` and one open remote Thread (`PRT_1`), mounts
  the Session LiveView, and brings `lib.rs` into the viewport.
  """
  @spec mount_pull_request(Plug.Conn.t()) ::
          {:ok,
           view: Phoenix.LiveViewTest.View.t(),
           session: Reviewing.Session.t(),
           pr: PullRequest.t()}
  def mount_pull_request(conn) do
    Fake.reset()
    Fake.login_as("lee")

    changeset = Fake.lib_changeset()

    remote = %RemoteThread{
      id: "PRT_1",
      kind: :lines,
      path: "lib.rs",
      side: :new,
      start_line: 2,
      end_line: 2,
      comments: [%RemoteThread.Comment{author: "bob", body: "Why?"}]
    }

    pr =
      Fake.put(
        repo: "acme/web",
        number: 482,
        title: "Add retries",
        author: "maria",
        changeset: changeset,
        threads: [remote]
      )

    {:ok, session} = Reviewing.open_pull_request(@url)
    {:ok, view, _html} = live(conn, "/sessions/#{session.id}")
    render_async(view)
    render_hook(view, "near", %{"path" => "lib.rs"})
    render_async(view)

    {:ok, view: view, session: session, pr: pr}
  end

  @doc "Selects the line anchor button for `lib.rs` on `side` at `number`."
  @spec line(Phoenix.LiveViewTest.View.t(), String.t(), pos_integer()) ::
          Phoenix.LiveViewTest.Element.t()
  def line(view, side, number),
    do: element(view, ~s(button[data-anchor="lib.rs:#{side}:#{number}"]))

  @doc """
  Marks `PRT_1` as Resolved by `carol` on the fake Forge (with optional field `overrides`)
  and notifies `view` to reload the Changeset.
  """
  @spec resolved_on_the_forge(Phoenix.LiveViewTest.View.t(), PullRequest.t(), keyword()) ::
          String.t()
  def resolved_on_the_forge(view, pr, overrides \\ []) do
    thread =
      struct!(
        %RemoteThread{
          id: "PRT_1",
          kind: :lines,
          path: "lib.rs",
          side: :new,
          start_line: 2,
          end_line: 2,
          resolved_by: "carol",
          comments: [%RemoteThread.Comment{author: "bob", body: "Why?"}]
        },
        overrides
      )

    Fake.push(pr, threads: [thread])

    send(view.pid, %Phoenix.Socket.Broadcast{
      topic: "x",
      event: "changeset",
      payload: %{by: :human}
    })

    render_async(view)
  end

  @doc "Clicks the Publish button and waits for the dialog's Forge check to finish."
  @spec open_publish_dialog(Phoenix.LiveViewTest.View.t()) :: Phoenix.LiveViewTest.View.t()
  def open_publish_dialog(view) do
    view |> element("button", "Publish…") |> render_click()
    render_async(view)
    view
  end
end
