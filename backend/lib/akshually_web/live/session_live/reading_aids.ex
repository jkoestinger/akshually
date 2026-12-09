defmodule AkshuallyWeb.SessionLive.ReadingAids do
  @moduledoc """
  What the Session header gives for reading a long Review: the totals of the Changeset shown,
  and the list of the keyboard shortcuts.
  """

  use AkshuallyWeb, :html

  alias Phoenix.LiveView.AsyncResult

  @doc "The number of files, added lines and removed lines of `changeset`, once it is read."
  @spec totals(AsyncResult.t()) :: %{files: integer(), added: integer(), removed: integer()} | nil
  def totals(%AsyncResult{ok?: true, result: changeset}) do
    lines = Enum.flat_map(changeset.files, & &1.lines)

    %{
      files: length(changeset.files),
      added: Enum.count(lines, &(&1.kind == :added)),
      removed: Enum.count(lines, &(&1.kind == :removed))
    }
  end

  def totals(_loading_or_failed), do: nil

  attr :changeset, :any, required: true, doc: "the page's Changeset, an async result"

  @doc "The header's row of aids."
  def bar(assigns) do
    assigns = assign(assigns, :totals, totals(assigns.changeset))

    ~H"""
    <div class="flex flex-wrap items-center gap-3 text-sm">
      <span :if={@totals} data-totals class="font-mono">
        {@totals.files} {if @totals.files == 1, do: "file", else: "files"}
        <span class="ml-1 text-success">+{@totals.added}</span>
        <span class="ml-1 text-error">-{@totals.removed}</span>
      </span>
    </div>
    """
  end
end
