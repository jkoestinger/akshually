defmodule AkshuallyWeb.RemoteThreadComponents do
  @moduledoc """
  What the Window shows of a Thread that is already on the Forge: who said what, with its
  Resolved and Outdated states, with the human's reply Drafts in it and a Reply button while
  the Session is open. A Resolved one is collapsed to one line, as a Thread of the Session
  is. The Forge's own Comments can't be changed, and are untrusted, so they are rendered
  only through `Akshually.Markdown`, which drops raw HTML.
  """

  use Phoenix.Component

  alias Akshually.Markdown
  alias Akshually.Reviewing
  alias AkshuallyWeb.ThreadComponents
  alias Phoenix.LiveView.JS

  attr :thread, :map, required: true, doc: "an `Akshually.Forge.RemoteThread`"
  attr :editing, :string, default: nil, doc: "the id of the Comment being edited, if any"
  attr :open?, :boolean, default: true, doc: "whether the Session is still open"

  @doc "A Thread of the Forge, with its Comments."
  @spec remote_thread(map()) :: Phoenix.LiveView.Rendered.t()
  def remote_thread(assigns) do
    ~H"""
    <article
      id={"remote-thread-#{@thread.id}"}
      data-remote-thread={@thread.id}
      data-state={state(@thread)}
      class="my-1 min-w-0 break-words rounded-box border border-base-300 bg-base-100 p-3 font-sans text-sm"
    >
      <header class="mb-1 flex flex-wrap items-center gap-2 text-xs">
        <span class="text-base-content/70">{ThreadComponents.describe(anchor(@thread))}</span>
        <span :if={@thread.outdated} class="badge badge-warning badge-sm">Outdated</span>
      </header>
      <.collapsed_when_resolved thread={@thread}>
        <%!-- The code an Outdated Thread was written against may be gone from the Changeset. --%>
        <pre
          :if={@thread.outdated and @thread.diff_hunk != ""}
          class="mb-1 overflow-x-auto rounded-field bg-base-200 p-2 text-xs"
        >{@thread.diff_hunk}</pre>
        <div :for={comment <- @thread.comments} class="mt-1">
          <p class="text-xs font-semibold text-base-content/70">{comment.author}</p>
          <div class="markdown break-words">{Phoenix.HTML.raw(Markdown.to_html(comment.body))}</div>
        </div>
        <%!-- The human's replies in it: Drafts until a Publish sends them. --%>
        <div
          :for={draft <- @thread.drafts}
          id={"comment-#{draft.id}"}
          data-reply-draft
          class="mt-2 border-l-2 border-primary pl-2"
        >
          <form
            :if={@editing == draft.id}
            phx-submit="save_comment"
            class="flex flex-col gap-2"
            id={"edit-#{draft.id}"}
          >
            <input type="hidden" name="_id" value={draft.id} />
            <textarea data-enter-sends name="body" class="textarea w-full" rows="3">{draft.body}</textarea>
            <div class="flex gap-2">
              <button type="submit" class="btn btn-primary btn-sm">Save</button>
              <button type="button" class="btn btn-ghost btn-sm" phx-click="cancel_edit">Cancel</button>
            </div>
          </form>
          <div :if={@editing != draft.id}>
            <p class="text-xs font-semibold text-base-content/70">You</p>
            <div class="markdown break-words">{Phoenix.HTML.raw(Markdown.to_html(draft.body))}</div>
            <div class="mt-1 flex items-center gap-2 text-xs">
              <span :if={Reviewing.draft?(draft)} class="badge badge-sm badge-outline">Draft</span>
              <span :if={draft.published_at} class="badge badge-sm badge-success">Published</span>
              <button
                :if={@open? and Reviewing.draft?(draft)}
                class="link"
                phx-click="edit_comment"
                phx-value-id={draft.id}
              >
                Edit
              </button>
              <button
                :if={@open? and Reviewing.draft?(draft)}
                class="link"
                phx-click="discard_comment"
                phx-value-id={draft.id}
              >
                Discard
              </button>
            </div>
          </div>
        </div>
        <form
          :if={@thread.replying?}
          id={"reply-#{@thread.id}"}
          phx-submit="save_reply"
          class="mt-2 flex flex-col gap-2"
        >
          <input type="hidden" name="_id" value={@thread.id} />
          <textarea
            data-enter-sends
            name="body"
            class="textarea w-full"
            rows="3"
            placeholder="Reply (markdown)"
            phx-mounted={JS.focus()}
          ></textarea>
          <div class="flex gap-2">
            <button type="submit" class="btn btn-primary btn-sm">Reply</button>
            <button type="button" class="btn btn-ghost btn-sm" phx-click="cancel_reply">Cancel</button>
          </div>
        </form>
        <div :if={@thread.repliable? and not @thread.replying?} class="mt-1 flex items-center gap-2">
          <button class="btn btn-ghost btn-sm" phx-click="reply_in_forge" phx-value-id={@thread.id}>
            Reply
          </button>
          <%!-- Resolved or reopened on the Forge by Publish, not now. --%>
          <button
            class="btn btn-ghost btn-sm"
            phx-click="ask_resolution"
            phx-value-id={@thread.id}
            phx-value-resolved={to_string(wants_resolved?(@thread))}
          >
            {resolution_label(@thread)}
          </button>
          <span :if={@thread.resolution} data-pending-resolution class="badge badge-outline badge-sm">
            {if @thread.resolution == :resolve, do: "Resolve", else: "Reopen"} on Publish
          </span>
        </div>
      </.collapsed_when_resolved>
    </article>
    """
  end

  attr :thread, :map, required: true
  slot :inner_block, required: true

  # A Resolved Thread is one line that opens to the rest. The browser keeps it open or shut,
  # so an update of the page doesn't fold what the human opened.
  defp collapsed_when_resolved(%{thread: %{resolved_by: nil}} = assigns),
    do: ~H"{render_slot(@inner_block)}"

  defp collapsed_when_resolved(assigns) do
    ~H"""
    <details id={"remote-resolved-#{@thread.id}"} phx-mounted={JS.ignore_attributes("open")}>
      <summary class="cursor-pointer text-xs">
        <span class="badge badge-success badge-sm">Resolved by {@thread.resolved_by}</span>
      </summary>
      {render_slot(@inner_block)}
    </details>
    """
  end

  # The button asks for the other of what the Thread will be after Publish.
  defp wants_resolved?(%{resolution: nil, resolved_by: resolved_by}), do: resolved_by == nil
  defp wants_resolved?(%{resolution: :resolve}), do: false
  defp wants_resolved?(%{resolution: :reopen}), do: true

  defp resolution_label(%{resolution: :resolve}), do: "Keep open"
  defp resolution_label(%{resolution: :reopen}), do: "Keep resolved"
  defp resolution_label(%{resolved_by: nil}), do: "Resolve"
  defp resolution_label(_resolved), do: "Reopen"

  defp state(%{outdated: true}), do: "outdated"
  defp state(%{resolved_by: resolved_by}) when is_binary(resolved_by), do: "resolved"
  defp state(_open), do: "open"

  defp anchor(%{kind: :file, path: path}), do: %{kind: :file, path: path}

  defp anchor(%{kind: :lines, path: path, side: side, start_line: first, end_line: last}),
    do: %{kind: :lines, path: path, side: side, start: first, end: last}
end
