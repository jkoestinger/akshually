defmodule Shots.Forge do
  @moduledoc "The fake Forge, which can be made slow so that \"asking the Forge\" stays on screen."

  @behaviour Akshually.Forge

  alias Akshually.Forge.Fake

  def slow(slow?), do: Application.put_env(:akshually, :shots_slow_forge, slow?)

  defdelegate recognise(host, url), to: Fake
  defdelegate pull_request(host, pr), to: Fake
  defdelegate changeset(host, pr), to: Fake
  defdelegate viewer(host), to: Fake
  defdelegate publish(host, pr, review), to: Fake
  defdelegate update(host, pr, etag), to: Fake

  def fail_threads(fail?), do: Application.put_env(:akshually, :shots_fail_threads, fail?)

  def threads(host, pr) do
    if Application.get_env(:akshually, :shots_fail_threads, false),
      do: {:error, {:http, %Akshually.Forge.Host{host: "github.com"}, "closed"}},
      else: Fake.threads(host, pr)
  end

  def verdicts(host, pr, own?) do
    if Application.get_env(:akshually, :shots_slow_forge, false), do: Process.sleep(5_000)
    Fake.verdicts(host, pr, own?)
  end
end

defmodule Shots.Repo do
  @moduledoc "Throwaway git repositories under one root, with paths that read like real ones."

  @root Path.join(System.tmp_dir!(), "work")

  def root, do: @root

  def wipe!, do: File.rm_rf!(@root)

  def init!(name) do
    dir = Path.join(@root, name)
    File.rm_rf!(dir)
    File.mkdir_p!(dir)
    git!(dir, ~w(init -q -b main))
    git!(dir, ~w(config user.email dev@example.com))
    git!(dir, ~w(config user.name Dev))
    dir
  end

  def write!(repo, path, content) do
    full = Path.join(repo, path)
    File.mkdir_p!(Path.dirname(full))
    File.write!(full, content)
  end

  def rm!(repo, path), do: File.rm!(Path.join(repo, path))

  def commit!(repo, message) do
    git!(repo, ~w(add --all))
    git!(repo, ["commit", "-q", "-m", message])
  end

  def branch!(repo, name), do: git!(repo, ["checkout", "-q", "-b", name])

  def git!(repo, args) do
    {out, 0} = System.cmd("git", args, cd: repo, stderr_to_stdout: true)
    out
  end
end

defmodule Shots.State do
  @moduledoc "What a scenario leaves for its acts, and the process that stands in for the shell."

  use GenServer

  def start_link(_), do: GenServer.start_link(__MODULE__, %{}, name: __MODULE__)
  def pid, do: Process.whereis(__MODULE__)
  def put(key, value), do: GenServer.call(__MODULE__, {:put, key, value})
  def get(key), do: GenServer.call(__MODULE__, {:get, key})
  def clear, do: GenServer.call(__MODULE__, :clear)
  def release, do: GenServer.call(__MODULE__, :release)
  def run(fun), do: GenServer.call(__MODULE__, {:run, fun}, 30_000)

  @impl true
  def init(state), do: {:ok, state}

  @impl true
  def handle_call({:put, key, value}, _from, state), do: {:reply, :ok, Map.put(state, key, value)}
  def handle_call({:get, key}, _from, state), do: {:reply, Map.get(state, key), state}
  def handle_call(:clear, _from, _state), do: {:reply, :ok, %{}}
  def handle_call({:run, fun}, _from, state), do: {:reply, fun.(), state}

  def handle_call(:release, _from, state) do
    for pid <- Map.get(state, :held, []), do: send(pid, :go)
    {:reply, :ok, Map.put(state, :held, [])}
  end

  @impl true
  def handle_info({:publishing, pid}, state),
    do: {:noreply, Map.update(state, :held, [pid], &[pid | &1])}

  # What the backend asks of the shell (install, restart) is taken and dropped.
  def handle_info(_other, state), do: {:noreply, state}
end

defmodule Shots.Control do
  @moduledoc false
  use Plug.Router

  plug :match
  plug :dispatch

  get "/scenario/:name" do
    Shots.Control.reset!()
    answer(conn, apply(Shots.Scenarios, String.to_existing_atom(name), []))
  end

  get "/act/:name" do
    apply(Shots.Acts, String.to_existing_atom(name), [])
    answer(conn, %{ok: true})
  end

  match _ do
    send_resp(conn, 404, "no such thing")
  end

  defp answer(conn, map) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(200, Jason.encode!(map))
  end

  def reset! do
    Akshually.DataCase.empty_tables()
    Akshually.Forge.Fake.reset()
    Shots.Forge.slow(false)
    Shots.Forge.fail_threads(false)
    Shots.State.release()
    Shots.State.clear()
    Shots.Repo.wipe!()

    # The update notice and the Window's memory (sidebar, attention) live as long as their
    # processes do.
    if Akshually.Shell.attached?(), do: restart!(Akshually.Shell)
    Supervisor.terminate_child(Akshually.Supervisor, Akshually.Socket)
    Supervisor.delete_child(Akshually.Supervisor, Akshually.Socket)
    restart!(Akshually.Updates)
    restart!(Akshually.WindowState)
  end

  defp restart!(child) do
    :ok = Supervisor.terminate_child(Akshually.Supervisor, child)
    {:ok, _pid} = Supervisor.restart_child(Akshually.Supervisor, child)
  end
end
