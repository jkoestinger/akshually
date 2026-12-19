defmodule Akshually.PullRequestWatchTest do
  # Every open Pull Request Session is looked at on the Forge from the backend, whether or
  # not the Window shows it: a push, a merge or a close is known when the Window opens it.
  # The Forge is the fake one; the poll interval is long, so a check is the first one (at
  # once) or one asked for.
  use Akshually.DataCase

  alias Akshually.Forge.Fake
  alias Akshually.Poll
  alias Akshually.PubSub
  alias Akshually.PullRequestWatch
  alias Akshually.Reviewing

  @url "https://github.com/acme/web/pull/482"

  setup do
    Fake.reset()

    place =
      Fake.put(repo: "acme/web", number: 482, title: "Add retries", head_sha: "head1")

    {:ok, session} = Reviewing.open_pull_request(@url)
    {:ok, place: place, session: session}
  end

  defp start_watch do
    start_supervised!({PullRequestWatch, name: :watch_under_test, poll_ms: 600_000})
    :watch_under_test
  end

  defp status(watch, session), do: PullRequestWatch.status(session.id, watch)

  test "asks the Forge at once about a Session that is already open", %{session: session} do
    watch = start_watch()

    Poll.until("the first check", fn -> Enum.any?(Fake.calls(), &match?({:update, _}, &1)) end)

    assert status(watch, session) == %{pushed?: false, state: :open}
  end

  test "knows a push before any Window shows the Session", %{place: place, session: session} do
    watch = start_watch()
    Poll.until("the first check", fn -> Enum.any?(Fake.calls(), &match?({:update, _}, &1)) end)
    topic = "session:" <> session.id
    PubSub.subscribe(topic)

    Fake.push(place, head_sha: "head2")
    PullRequestWatch.check(session.id, watch)

    assert_receive %Phoenix.Socket.Broadcast{
                     topic: ^topic,
                     event: "pull_request",
                     payload: %{pushed?: true, state: :open}
                   },
                   2_000

    assert status(watch, session) == %{pushed?: true, state: :open}
  end

  test "knows a merge", %{place: place, session: session} do
    watch = start_watch()
    Poll.until("the first check", fn -> Enum.any?(Fake.calls(), &match?({:update, _}, &1)) end)

    Fake.push(place, state: :merged)
    PullRequestWatch.check(session.id, watch)

    Poll.until("the merge", fn -> status(watch, session).state == :merged end)
  end

  test "looks at a Session opened after it started, at once", %{place: _place} do
    watch = start_watch()
    Poll.until("the first check", fn -> Enum.any?(Fake.calls(), &match?({:update, _}, &1)) end)
    Fake.reset_calls()
    Fake.put(repo: "acme/web", number: 7, title: "Another", head_sha: "h")

    {:ok, other} = Reviewing.open_pull_request("https://github.com/acme/web/pull/7")

    Poll.until("the check of the new Session", fn ->
      Enum.any?(Fake.calls(), &match?({:update, %{number: 7}}, &1))
    end)

    assert status(watch, other) == %{pushed?: false, state: :open}
  end

  test "a reload clears the offer at once, and the next check agrees", %{
    place: place,
    session: session
  } do
    watch = start_watch()
    Poll.until("the first check", fn -> Enum.any?(Fake.calls(), &match?({:update, _}, &1)) end)
    Fake.push(place, head_sha: "head2")
    PullRequestWatch.check(session.id, watch)
    Poll.until("the push", fn -> status(watch, session).pushed? end)

    :ok = Reviewing.reload_pull_request(session, :human)

    Poll.until("the offer is withdrawn", fn -> not status(watch, session).pushed? end)
  end

  test "has nothing to say about a Session it doesn't know" do
    watch = start_watch()

    assert PullRequestWatch.status("nope", watch) == %{pushed?: false, state: :open}
  end
end
