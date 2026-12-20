defmodule AkshuallyWeb.UpdateNotice do
  @moduledoc """
  The Window's update notice (ADR 0003): a newer Release on offer, with Update, then Restart.

  It is an `on_mount` hook of the Window's pages, so the notice follows `Akshually.Updates`
  without a reload and each page needs nothing of its own. The hook handles the notice's
  events and halts the `"update"` broadcast, which a page's own catch-all would take for a
  change to what it shows.
  """

  use AkshuallyWeb, :html

  import Phoenix.LiveView

  alias Akshually.PubSub
  alias Akshually.Updates
  alias Phoenix.LiveView.Socket

  @doc "Mounts the notice's state and hooks on a page of the Window."
  @spec on_mount(:default, map(), map(), Socket.t()) :: {:cont, Socket.t()}
  def on_mount(:default, _params, _session, socket) do
    if connected?(socket), do: PubSub.subscribe(Updates.topic())

    {:cont,
     socket
     |> assign(:update_notice, Updates.notice())
     |> assign(:update_error, nil)
     |> attach_hook(:update_info, :handle_info, &info/2)
     |> attach_hook(:update_event, :handle_event, &event/3)}
  end

  defp info(%Phoenix.Socket.Broadcast{topic: "update"}, socket),
    do: {:halt, assign(socket, :update_notice, Updates.notice())}

  defp info(_message, socket), do: {:cont, socket}

  defp event("install_update", _params, socket), do: {:halt, ask(socket, &Updates.install/0)}
  defp event("restart_update", _params, socket), do: {:halt, ask(socket, &Updates.restart/0)}

  defp event("dismiss_update", _params, socket) do
    :ok = Updates.dismiss()
    {:halt, socket}
  end

  defp event(_event, _params, socket), do: {:cont, socket}

  defp ask(socket, action) do
    case action.() do
      :ok ->
        assign(socket, :update_error, nil)

      {:error, :no_shell} ->
        assign(
          socket,
          :update_error,
          "there is no app shell here to do that; start akshually from its app and try again"
        )

      {:error, :nothing_to_install} ->
        assign(socket, :update_error, nil)
    end
  end

  attr :notice, :map, default: nil
  attr :error, :string, default: nil

  @doc "The Update notice: an Update on offer, being installed, installed or failed, above the page."
  @spec update_notice(map()) :: Phoenix.LiveView.Rendered.t()
  def update_notice(assigns) do
    ~H"""
    <div
      :if={@notice}
      id="update-notice"
      role="status"
      class="alert alert-info m-2 flex justify-between"
    >
      <div class="flex flex-col gap-1">
        <span class="font-medium">{headline(@notice)}</span>
        <span :if={@notice.error} class="text-sm">{@notice.error}</span>
        <span :if={@error} class="text-sm">{@error}</span>
        <span :if={@notice.stage == :installed and not @notice.shell?} class="text-sm">
          Quit and restart Akshually to use it.
        </span>
        <span :if={@notice.stage == :installed and @notice.waiting != []} class="text-sm">
          Restarting ends the waiting `review` calls of {Enum.join(@notice.waiting, ", ")}; those agents run it again.
        </span>
        <span :if={@notice.stage == :installed} class="text-sm">
          Refresh your agent skill with <kbd class="kbd kbd-sm text-base-content">akshually agent-help</kbd>.
        </span>
      </div>
      <div class="flex gap-2">
        <button
          :if={@notice.stage in [:available, :failed]}
          type="button"
          class="btn btn-primary btn-sm"
          phx-click="install_update"
        >
          Update
        </button>
        <button
          :if={@notice.stage == :installed and @notice.shell?}
          type="button"
          class="btn btn-primary btn-sm"
          phx-click="restart_update"
        >
          Restart
        </button>
        <button type="button" class="btn btn-ghost btn-sm" phx-click="dismiss_update">
          Dismiss
        </button>
      </div>
    </div>
    """
  end

  defp headline(%{stage: :available, version: version}), do: "Akshually #{version} is available."
  defp headline(%{stage: :installing, version: version}), do: "Installing Akshually #{version}..."
  defp headline(%{stage: :installed, version: version}), do: "Akshually #{version} is installed."
  defp headline(%{stage: :failed, version: version}), do: "Couldn't install Akshually #{version}."
end
