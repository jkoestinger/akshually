defmodule AkshuallyWeb.SessionLive.Confirming do
  @moduledoc """
  Ending a Session from the Session's page: Approve and Close each ask first when they
  can't be undone or throw something away. Closing a Session whose agent is its Author
  abandons it, and the agent is told to stop. An Approve with nothing to lose does not ask.
  """

  use AkshuallyWeb, :html

  import Phoenix.LiveView, only: [put_flash: 3]

  alias Akshually.Reviewing

  @type socket :: Phoenix.LiveView.Socket.t()

  @doc "The human pressed Approve: asks first when it would discard Drafts, else approves."
  @spec ask_approve(socket()) :: socket()
  def ask_approve(socket) do
    if Reviewing.to_hand_over(socket.assigns.threads) > 0,
      do: assign(socket, :confirming, :approve),
      else: approve(socket)
  end

  @doc "The human pressed Close: asks first."
  @spec ask_close(socket()) :: socket()
  def ask_close(socket), do: assign(socket, :confirming, :close)

  @doc "The human said no: everything is as it was."
  @spec cancel(socket()) :: socket()
  def cancel(socket), do: assign(socket, :confirming, nil)

  @doc "Approves the Session."
  @spec approve(socket()) :: socket()
  def approve(socket) do
    socket = assign(socket, :confirming, nil)

    case Reviewing.approve(socket.assigns.session) do
      {:ok, session} -> assign(socket, :session, session)
      {:error, _error} -> put_flash(socket, :error, "can't approve: this Session has ended")
    end
  end

  @doc "Closes the Session, which abandons it when its agent is its Author."
  @spec close(socket()) :: socket()
  def close(socket) do
    socket = assign(socket, :confirming, nil)

    case Reviewing.abandon(socket.assigns.session) do
      {:ok, session} -> assign(socket, :session, session)
      {:error, _error} -> put_flash(socket, :error, "can't close: this Session has ended")
    end
  end

  attr :what, :atom, required: true, values: [:close, :approve]
  attr :session, :map, required: true
  attr :drafts, :integer, required: true

  @doc "The question before an end that can't be undone, with Cancel keeping everything."
  @spec confirm(map()) :: Phoenix.LiveView.Rendered.t()
  def confirm(assigns) do
    # `data-confirm-end`, not `data-confirm`: `phoenix_html` intercepts `data-confirm` on any
    # ancestor click and raises a native `window.confirm` dialog (#185).
    ~H"""
    <div data-confirm-end={@what} role="alert" class="alert alert-warning flex justify-between">
      <span>{question(@what, @session, @drafts)}</span>
      <span class="flex gap-2">
        <button class="btn btn-sm btn-ghost" phx-click="cancel_confirm">Cancel</button>
        <button
          id="confirm-end"
          class="btn btn-sm btn-error"
          phx-click={if @what == :approve, do: "approve", else: "close"}
        >
          {confirm_label(@what, @session)}
        </button>
      </span>
    </div>
    """
  end

  defp question(:approve, _session, drafts),
    do:
      "Approve with #{drafts} #{if drafts == 1, do: "Draft", else: "Drafts"} not handed over? " <>
        "They are discarded and the agent never sees them."

  defp question(:close, %{source: :walkthrough}, _drafts),
    do: "Close this Walkthrough?"

  defp question(:close, %{agent: :co_reviewer}, _drafts),
    do: "Close this Session? Your unsent Drafts are discarded. The co-Reviewer is told to stop."

  defp question(:close, %{source: :pull_request}, _drafts),
    do: "Close this Session? Your unpublished changes are discarded."

  defp question(:close, _local, _drafts), do: "Abandon this Session? The agent is told to stop."

  defp confirm_label(:approve, _session), do: "Approve"
  defp confirm_label(:close, %{source: :walkthrough}), do: "Close Walkthrough"
  defp confirm_label(:close, %{agent: :co_reviewer}), do: "Close Session"
  defp confirm_label(:close, %{source: :pull_request}), do: "Close Session"
  defp confirm_label(:close, _local), do: "Abandon"
end
