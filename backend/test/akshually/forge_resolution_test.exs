defmodule Akshually.ForgeResolutionTest do
  # The human marks a Thread already on the Forge Resolved, or reopens it, and Publish does the
  # same there, as the Rust core did (`tests/publish.rs`): only where the Forge's own state is
  # not what the human wants, and nothing more once Published.
  use Akshually.DataCase

  alias Akshually.Forge.Fake
  alias Akshually.Forge.RemoteThread
  alias Akshually.Reviewing

  @url "https://github.com/acme/web/pull/482"

  defp remote(id, resolved_by) do
    %RemoteThread{
      id: id,
      kind: :file,
      path: "lib.rs",
      resolved_by: resolved_by,
      comments: [%RemoteThread.Comment{author: "bob", body: "Why?"}]
    }
  end

  setup do
    Fake.reset()
    Fake.login_as("lee")
    open = remote("PRRT_open", nil)
    done = remote("PRRT_done", "bob")

    pr =
      Fake.put(
        repo: "acme/web",
        number: 482,
        title: "Add retries",
        author: "maria",
        head_sha: "head1",
        threads: [open, done]
      )

    {:ok, session} = Reviewing.open_pull_request(@url)
    {:ok, session: session, pr: pr, open: open, done: done}
  end

  defp published_review, do: Fake.published() |> List.last() |> elem(1)

  test "resolving an open Thread is sent with the review", %{session: session, open: open} do
    {:ok, _} = Reviewing.set_forge_resolution(session, open, true)

    assert {:ok, _} = Reviewing.publish(session, :approve, "")

    assert published_review().resolve == ["PRRT_open"]
    assert published_review().reopen == []
  end

  test "reopening a Resolved Thread is sent with the review", %{session: session, done: done} do
    {:ok, _} = Reviewing.set_forge_resolution(session, done, false)

    assert {:ok, plan} = Reviewing.publish_plan(session)
    assert [%{forge_id: "PRRT_done"}] = plan.reopen
    assert {:ok, _} = Reviewing.publish(session, :approve, "")

    assert published_review().reopen == ["PRRT_done"]
  end

  test "asking for what the Forge already has changes nothing", %{
    session: session,
    open: open,
    done: done
  } do
    {:ok, _} = Reviewing.set_forge_resolution(session, open, false)
    {:ok, _} = Reviewing.set_forge_resolution(session, done, true)

    assert {:ok, %{resolve: [], reopen: []}} = Reviewing.publish_plan(session)
  end

  test "changing one's mind before Publish takes it back", %{session: session, open: open} do
    {:ok, _} = Reviewing.set_forge_resolution(session, open, true)
    {:ok, _} = Reviewing.set_forge_resolution(session, open, false)

    assert {:ok, %{resolve: []}} = Reviewing.publish_plan(session)
  end

  test "a Thread someone else resolved meanwhile is not resolved again", %{
    session: session,
    open: open,
    pr: pr
  } do
    {:ok, _} = Reviewing.set_forge_resolution(session, open, true)
    Fake.push(pr, threads: [remote("PRRT_open", "bob"), remote("PRRT_done", "bob")])

    assert {:ok, %{resolve: []}} = Reviewing.publish_plan(session)
  end

  test "a reply in a Thread does not resolve or reopen it", %{session: session, done: done} do
    {:ok, _} = Reviewing.reply_in_forge_thread(session, done, "Agreed.")

    assert {:ok, %{resolve: [], reopen: []}} = Reviewing.publish_plan(session)
  end

  test "a resolve alone is not a review to send unless it is an approval", %{
    session: session,
    open: open
  } do
    {:ok, _} = Reviewing.set_forge_resolution(session, open, true)

    assert {:error, "only an approval can be published without a summary or a Comment"} =
             Reviewing.publish(session, :request_changes, "")
  end

  test "discarding the only reply in a Thread keeps what was asked of it", %{
    session: session,
    open: open
  } do
    {:ok, _} = Reviewing.set_forge_resolution(session, open, true)
    {:ok, _} = Reviewing.reply_in_forge_thread(session, open, "Agreed.")
    [%{comments: [reply]}] = Reviewing.threads(session)

    :ok = Reviewing.discard_draft(reply)

    assert {:ok, %{resolve: [%{forge_id: "PRRT_open"}]}} = Reviewing.publish_plan(session)
  end

  test "once Published it is not asked again", %{session: session, open: open} do
    {:ok, _} = Reviewing.set_forge_resolution(session, open, true)
    {:ok, _} = Reviewing.publish(session, :approve, "")

    assert [%{forge_resolution: nil}] = Reviewing.threads(session)
  end

  test "an ended Session refuses changing a Forge Thread's resolution, including directly on the Thread action",
       %{session: session, open: open} do
    {:ok, thread} = Reviewing.set_forge_resolution(session, open, true)
    {:ok, _} = Reviewing.publish(session, :approve, "")

    assert {:error, error} = Reviewing.set_forge_resolution(session, open, true)
    assert Exception.message(error) =~ "this Session has ended"

    assert {:error, action_error} =
             thread
             |> Ash.Changeset.for_update(:ask_forge_resolution, %{resolution: :resolve})
             |> Ash.update()

    assert Exception.message(action_error) =~ "this Session has ended"
  end
end
