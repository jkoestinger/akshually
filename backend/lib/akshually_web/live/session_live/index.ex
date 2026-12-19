defmodule AkshuallyWeb.SessionLive.Index do
  @moduledoc """
  The Window with no Session open: it says how to start a Review. The sidebar's hook shows a
  Session as soon as there is one, so this page never lists any.
  """

  use AkshuallyWeb, :live_view

  @impl true
  def mount(_params, _session, socket), do: {:ok, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <.no_session_text />
    </Layouts.app>
    """
  end

  defp no_session_text(assigns) do
    ~H"""
    <h1 class="text-xl font-semibold">Akshually</h1>
    <p>There is nothing to review.</p>
    <p>
      An agent starts a Review with <kbd class="kbd kbd-sm">akshually review</kbd>. To teach an agent
      how, run <kbd class="kbd kbd-sm">akshually agent-help</kbd> and give it the output.
    </p>
    """
  end
end
