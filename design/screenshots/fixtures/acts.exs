defmodule Shots.Acts do
  @moduledoc "Things that happen while a page is open."

  alias Akshually.Forge.Fake
  alias Akshually.Reviewing
  alias Akshually.Updates
  alias Shots.Repo

  def update_available, do: Updates.available("0.2.0")

  def update_installing do
    :ok = Akshually.Shell.attach(Shots.State.pid())
    Updates.available("0.2.0")
    Updates.install()
  end

  def update_installed_shell do
    :ok = Akshually.Shell.attach(Shots.State.pid())
    Updates.installed("0.2.0")
  end

  def update_installed, do: Updates.installed("0.2.0")

  # An agent waits in `akshually review` on the Session: Restart would end its call.
  def update_installed_agent_waiting do
    dir = Path.join(System.tmp_dir!(), "ak-shots")
    File.rm_rf!(dir)
    File.mkdir_p!(dir)
    {:ok, _} = Supervisor.start_child(Akshually.Supervisor, {Akshually.Socket, runtime_dir: dir})

    Shots.State.run(fn ->
      client = Akshually.SocketClient.connect(dir)

      Akshually.SocketClient.send_line(client, %{
        v: Akshually.Socket.version(),
        op: "review",
        cwd: Path.join(Repo.root(), "relay")
      })
    end)

    Process.sleep(500)
    :ok = Akshually.Shell.attach(Shots.State.pid())
    Updates.installed("0.2.0")
  end

  def update_failed do
    :ok = Akshually.Shell.attach(Shots.State.pid())
    Updates.available("0.2.0")
    Updates.install()
    Updates.failed("can't write to /opt/akshually, install it with the install script")
  end

  # The Session that waits in the sidebar becomes the human's Turn: "Needs you".
  def needs_you do
    {:ok, _} = Reviewing.give_turn_to_human(Reviewing.get_session!(Shots.State.get(:needs)))
    :ok
  end

  # The agent goes on working while the human reads.
  def disk_change do
    Repo.write!(Path.join(Repo.root(), "relay"), "lib/relay/extra.ex", "defmodule Relay.Extra do\nend\n")
    :ok
  end

  def push do
    Fake.push(Shots.State.get(:pr), head_sha: "head1")
    :ok
  end

  def merged do
    Fake.push(Shots.State.get(:pr), state: :merged)
    :ok
  end

  def closed do
    Fake.push(Shots.State.get(:pr), state: :closed)
    :ok
  end

  def fail_forge do
    Fake.fail(Shots.State.get(:pr), {:http, %Akshually.Forge.Host{host: "github.com"}, "closed"})
    :ok
  end

  def refuse_publish do
    Fake.refuse_publish(Shots.State.get(:pr), {:http, %Akshually.Forge.Host{host: "github.com"}, "closed"})
    :ok
  end

  def slow_forge, do: Shots.Forge.slow(true)

  # A Publish waits until `release_publish`, so that "Publishing…" can be captured.
  def hold_publish, do: Fake.hold_publish(Shots.State.pid())

  def release_publish do
    Shots.State.release()
    :ok
  end

  # Has every open page look at the Forge now.
  def check_forge do
    for %{pid: pid} <- Phoenix.LiveView.Debug.list_liveviews(), do: send(pid, :check_forge)
    :ok
  end
end
