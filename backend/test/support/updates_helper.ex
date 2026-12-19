defmodule Akshually.UpdatesHelper do
  @moduledoc """
  Starts a test from a clean update notice and no shell attached: both live for as long as the
  application does.
  """

  use Boundary, top_level?: true, check: [in: false, out: false]

  @doc "Restarts `Akshually.Updates` and waits for a shell left by an earlier test to detach."
  @spec reset_updates!() :: :ok
  def reset_updates! do
    Akshually.Poll.until("the earlier shell to detach", fn -> not Akshually.Shell.attached?() end)
    :ok = Supervisor.terminate_child(Akshually.Supervisor, Akshually.Updates)
    {:ok, _pid} = Supervisor.restart_child(Akshually.Supervisor, Akshually.Updates)
    :ok
  end
end
