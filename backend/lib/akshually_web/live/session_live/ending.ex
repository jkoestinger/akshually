defmodule AkshuallyWeb.SessionLive.Ending do
  @moduledoc """
  How the Window names the way a Session ended (`Akshually.Reviewing.outcome/1`): one word for
  the sidebar's row and the header's badge, so the two can't drift apart.
  """

  use AkshuallyWeb, :html

  alias Akshually.Reviewing
  alias AkshuallyWeb.SessionLive.PublishDialog

  @labels %{
    approved: "Approved",
    abandoned: "Abandoned",
    closed: "Closed",
    published: "Published"
  }

  @doc "The word for an ended Session's `outcome`."
  @spec label(:approved | :abandoned | :closed | :published) :: String.t()
  def label(outcome), do: Map.fetch!(@labels, outcome)

  attr :session, :map, required: true

  @doc "The header's badge for how an ended Session ended, nothing for an open one."
  @spec badge(map()) :: Phoenix.LiveView.Rendered.t()
  def badge(assigns) do
    assigns = assign(assigns, :outcome, Reviewing.outcome(assigns.session))

    ~H"""
    <span
      :if={@outcome}
      data-published={@outcome == :published || nil}
      class={["badge badge-lg", colour(@outcome)]}
    >
      {label(@outcome)}
      <%= if @outcome == :published do %>
        · {PublishDialog.verdict_label(Reviewing.publication(@session).verdict)}
      <% end %>
    </span>
    """
  end

  defp colour(:abandoned), do: "badge-warning"
  defp colour(:closed), do: "badge-neutral"
  defp colour(_approved_or_published), do: "badge-success"
end
