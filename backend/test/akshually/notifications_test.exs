defmodule Akshually.NotificationsTest do
  # The backend asks the shell for a desktop notification when a Session becomes the human's
  # Turn. Whether the Window is focused is the shell's to judge. The shell is this test process,
  # attached as the socket's connection would be.
  use Akshually.DataCase

  import Akshually.UpdatesHelper

  alias Akshually.Reviewing
  alias Akshually.Shell
  alias Akshually.TestRepo

  # Short, for a request that must not come.
  @silence 300

  setup do
    reset_updates!()
    :ok = Shell.attach(self())
    :ok
  end

  defp agent_turn!(session) do
    {:ok, _thread} = Reviewing.start_thread(session, %{kind: :review}, "Why?")
    {:ok, _round} = Reviewing.hand_over_round(session)
    session
  end

  test "a Session that becomes the human's Turn asks the shell to notify, naming the Session" do
    repo = TestRepo.init!()
    {:ok, session} = Reviewing.request_review(repo)

    assert_receive {:shell_request, %{event: "notify", session: id, title: title, body: body}}
    assert id == session.id
    assert title == "Your Turn to review"
    assert body == "#{Path.basename(repo)} (#{session.branch})"
  end

  test "the Turn coming back to the human notifies again" do
    {:ok, session} = Reviewing.request_review(TestRepo.init!())
    assert_receive {:shell_request, %{event: "notify"}}
    agent_turn!(session)
    refute_receive {:shell_request, %{event: "notify"}}, @silence

    {:ok, _session} = Reviewing.give_turn_to_human(session)

    assert_receive {:shell_request, %{event: "notify", session: id}}
    assert id == session.id
  end

  test "taking the Turn back before the agent got the Round notifies as the Turn flips" do
    {:ok, session} = Reviewing.request_review(TestRepo.init!())
    assert_receive {:shell_request, %{event: "notify"}}
    agent_turn!(session)
    refute_receive {:shell_request, %{event: "notify"}}, @silence

    {:ok, _session} = Reviewing.take_turn_back(session)

    assert_receive {:shell_request, %{event: "notify", session: id}}
    assert id == session.id
  end

  test "a change that leaves it the human's Turn does not notify again" do
    {:ok, session} = Reviewing.request_review(TestRepo.init!())
    assert_receive {:shell_request, %{event: "notify"}}

    {:ok, _thread} = Reviewing.start_thread(session, %{kind: :review}, "Why?")

    refute_receive {:shell_request, %{event: "notify"}}, @silence
  end

  @tag :tmp_dir
  test "with `notifications = false` nothing is asked", %{tmp_dir: dir} do
    file = Path.join(dir, "config.toml")
    File.write!(file, "notifications = false\n")
    previous = Application.get_env(:akshually, :config_file)
    Application.put_env(:akshually, :config_file, file)
    on_exit(fn -> Application.put_env(:akshually, :config_file, previous) end)

    {:ok, _session} = Reviewing.request_review(TestRepo.init!())

    refute_receive {:shell_request, %{event: "notify"}}, @silence
  end
end
