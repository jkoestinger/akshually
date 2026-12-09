defmodule AkshuallyWeb.RemoteThreadComponents do
  @moduledoc """
  What the Window shows of a Thread that is already on the Forge: who said what, with its
  Resolved and Outdated states. It is read-only for now. The Forge's text is untrusted, so
  Comments are rendered only through `Akshually.Markdown`, which drops raw HTML.
  """

  use Phoenix.Component

  alias Akshually.Markdown
  alias AkshuallyWeb.ThreadComponents

  attr :thread, :map, required: true, doc: "an `Akshually.Forge.RemoteThread`"

  @doc "A Thread of the Forge, with its Comments."
  def remote_thread(assigns) do
    ~H"""
    <article
      id={"remote-thread-#{@thread.id}"}
      data-remote-thread={@thread.id}
      data-state={state(@thread)}
      class="my-1 rounded-box border border-base-300 bg-base-100 p-3 font-sans text-sm"
    >
      <header class="mb-1 flex flex-wrap items-center gap-2 text-xs opacity-70">
        <span>{ThreadComponents.describe(anchor(@thread))}</span>
        <span :if={@thread.resolved_by} class="badge badge-success badge-sm">
          Resolved by {@thread.resolved_by}
        </span>
        <span :if={@thread.outdated?} class="badge badge-warning badge-sm">Outdated</span>
      </header>
      <%!-- The code an Outdated Thread was written against may be gone from the Changeset. --%>
      <pre
        :if={@thread.outdated? and @thread.diff_hunk != ""}
        class="my-1 overflow-x-auto bg-base-200 p-2 text-xs"
      >{@thread.diff_hunk}</pre>
      <div :for={comment <- @thread.comments} class="mt-1">
        <p class="text-xs font-semibold">{comment.author}</p>
        <div class="markdown">{Phoenix.HTML.raw(Markdown.to_html(comment.body))}</div>
      </div>
    </article>
    """
  end

  defp state(%{outdated?: true}), do: "outdated"
  defp state(%{resolved_by: resolved_by}) when is_binary(resolved_by), do: "resolved"
  defp state(_open), do: "open"

  defp anchor(%{kind: :file, path: path}), do: %{kind: :file, path: path}

  defp anchor(%{kind: :lines, path: path, side: side, start_line: first, end_line: last}),
    do: %{kind: :lines, path: path, side: side, start: first, end: last}
end
