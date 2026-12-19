defmodule Akshually.Notifications do
  @moduledoc """
  Asks the shell for a desktop notification when a Session becomes the human's Turn (a new
  Session counts), unless the `notifications` setting is off. The shell shows it only while
  the Window is unfocused: it alone knows the focus.

  It follows Sessions through the `"session:changed"` topic, like `Akshually.WindowState`, and
  only a flip to the human's Turn notifies, not every change while it stays theirs.
  """

  use GenServer

  use Boundary,
    top_level?: true,
    deps: [
      Akshually.Config,
      Akshually.PubSub,
      Akshually.Reviewing,
      Akshually.Shell
    ],
    exports: []

  alias Akshually.PubSub
  alias Akshually.Reviewing
  alias Akshually.Shell

  @doc false
  @spec start_link(term()) :: GenServer.on_start()
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(_opts) do
    PubSub.subscribe("session:changed")
    {:ok, %{}, {:continue, :load}}
  end

  @impl true
  def handle_continue(:load, _turns),
    do: {:noreply, Reviewing.turns_snapshot(Reviewing.list_sessions!())}

  @impl true
  def handle_info(%Phoenix.Socket.Broadcast{topic: "session:changed"}, turns) do
    sessions = Reviewing.list_sessions!()

    sessions |> Reviewing.flipped_to_human(turns) |> notify()

    {:noreply, Reviewing.turns_snapshot(sessions)}
  end

  def handle_info(_message, turns), do: {:noreply, turns}

  defp notify([]), do: :ok

  defp notify(sessions) do
    if notifications?() do
      for session <- sessions do
        # No shell (a headless app) means nobody to show it to.
        Shell.request(%{
          event: "notify",
          session: session.id,
          title: "Your Turn to review",
          body: "#{Path.basename(session.repo)} (#{session.branch})"
        })
      end
    end

    :ok
  end

  # A config file that can't be read leaves notifications on, as the default has them.
  defp notifications? do
    case Akshually.Config.load_settings() do
      {:ok, settings} -> settings.notifications
      {:error, _error} -> true
    end
  end
end
