defmodule AkshuallyWeb.ThreadComponents do
  @moduledoc """
  What the Window shows of Threads: a Thread with its Comments, and the composer a human
  writes a new Thread's first Comment in.
  """

  use Phoenix.Component

  alias Akshually.Reviewing

  @doc "Where a Thread is, in words: `lib.rs, new lines 2-3`, `lib.rs, whole file`, `whole Review`."
  @spec describe(Reviewing.Anchor.t()) :: String.t()
  def describe(%{kind: :review}), do: "whole Review"
  def describe(%{kind: :file, path: path}), do: "#{path}, whole file"

  def describe(%{kind: :lines, path: path, side: side, start: line, end: line}),
    do: "#{path}, #{side} line #{line}"

  def describe(%{kind: :lines, path: path, side: side, start: first, end: last}),
    do: "#{path}, #{side} lines #{first}-#{last}"

  attr :thread, :map, required: true
  attr :editing, :string, default: nil, doc: "the id of the Comment being edited, if any"

  @doc "A Thread: its name, Anchor and Comments, with Edit and Discard on the human's own Drafts."
  # One already on the Forge is drawn by `RemoteThreadComponents`.
  def thread(%{thread: %Akshually.Forge.RemoteThread{}} = assigns),
    do: AkshuallyWeb.RemoteThreadComponents.remote_thread(assigns)

  def thread(assigns) do
    ~H"""
    <article
      id={"thread-#{@thread.id}"}
      data-thread={Reviewing.thread_id(@thread)}
      class="my-1 rounded-box border border-base-300 bg-base-100 p-3 font-sans text-sm"
    >
      <header class="mb-1 flex gap-2 text-xs opacity-70">
        <span class="font-semibold">{Reviewing.thread_id(@thread)}</span>
        <span>{describe(Reviewing.anchor(@thread))}</span>
        <span :if={@thread.outdated} data-outdated class="badge badge-sm badge-warning">Outdated</span>
      </header>
      <%!-- Its code is gone from the Changeset: show the code it was written against. --%>
      <pre
        :if={@thread.outdated and @thread.excerpt != ""}
        class="mb-1 overflow-x-auto bg-base-200 p-2 text-xs"
      >{@thread.excerpt}</pre>
      <div :for={comment <- @thread.comments} id={"comment-#{comment.id}"} class="mt-1">
        <form
          :if={@editing == comment.id}
          phx-submit="save_comment"
          class="flex flex-col gap-2"
          id={"edit-#{comment.id}"}
        >
          <input type="hidden" name="_id" value={comment.id} />
          <textarea name="body" class="textarea textarea-bordered w-full" rows="3">{comment.body}</textarea>
          <div class="flex gap-2">
            <button type="submit" class="btn btn-primary btn-sm">Save</button>
            <button type="button" class="btn btn-ghost btn-sm" phx-click="cancel_edit">Cancel</button>
          </div>
        </form>
        <div :if={@editing != comment.id}>
          <p class="whitespace-pre-wrap">{comment.body}</p>
          <p :if={comment.suggestion} class="mt-1 text-xs opacity-70">Suggested change:</p>
          <pre :if={comment.suggestion} class="overflow-x-auto bg-base-200 p-2 text-xs">{comment.suggestion}</pre>
          <div class="mt-1 flex items-center gap-2 text-xs">
            <span :if={Reviewing.draft?(comment)} class="badge badge-sm badge-outline">Draft</span>
            <span :if={comment.published_at} class="badge badge-sm badge-success">Published</span>
            <button
              :if={Reviewing.draft?(comment) and comment.author == :human}
              class="link"
              phx-click="edit_comment"
              phx-value-id={comment.id}
            >
              Edit
            </button>
            <button
              :if={Reviewing.draft?(comment) and comment.author == :human}
              class="link"
              phx-click="discard_comment"
              phx-value-id={comment.id}
            >
              Discard
            </button>
          </div>
        </div>
      </div>
    </article>
    """
  end

  attr :anchor, :map, required: true

  @doc "The form a human writes a new Thread's first Comment in."
  def composer(assigns) do
    ~H"""
    <form
      id="composer"
      phx-submit="start_thread"
      class="my-1 flex flex-col gap-2 rounded-box border border-primary bg-base-100 p-3 font-sans text-sm"
    >
      <p class="text-xs opacity-70">New Thread on {describe(@anchor)}</p>
      <textarea
        name="body"
        class="textarea textarea-bordered w-full"
        rows="3"
        placeholder="Write a Comment (markdown)"
        phx-mounted={Phoenix.LiveView.JS.focus()}
      ></textarea>
      <div class="flex gap-2">
        <button type="submit" class="btn btn-primary btn-sm">Comment</button>
        <button type="button" class="btn btn-ghost btn-sm" phx-click="cancel_composer">Cancel</button>
      </div>
    </form>
    """
  end
end
