defmodule AkshuallyWeb.ThreadComponents do
  @moduledoc """
  What the Window shows of Threads: a Thread with its Comments, and the composer a human
  writes a new Thread's first Comment in.

  A Resolved Thread is collapsed to one line that opens to its Comments. The browser keeps
  it open or shut (`JS.ignore_attributes("open")`), so a change that reaches the page, an
  agent's reply say, doesn't fold what the human opened.

  A Thread that is already on the Forge shows who said what, with its Resolved and Outdated
  states, with the human's reply Drafts in it and a Reply button while the Session is open.
  The Forge's own Comments can't be changed, and are untrusted, so they are rendered only
  through `Akshually.Markdown`, which drops raw HTML.
  """

  use AkshuallyWeb, :html

  alias Akshually.Forge.RemoteThread
  alias Akshually.Markdown
  alias Akshually.Reviewing
  alias AkshuallyWeb.SessionLive.Threads

  @doc "Where a Thread is, in words: `lib.rs, new lines 2-3`, `lib.rs, whole file`, `whole Review`, `Walkthrough W1, Step intro`."
  @spec describe(Reviewing.Anchor.t()) :: String.t()
  def describe(%{kind: :review}), do: "whole Review"
  def describe(%{kind: :file, path: path}), do: "#{path}, whole file"

  def describe(%{kind: :lines, path: path, side: side, start: line, end: line}),
    do: "#{path}, #{side} line #{line}"

  def describe(%{kind: :lines, path: path, side: side, start: first, end: last}),
    do: "#{path}, #{side} lines #{first}-#{last}"

  def describe(%{kind: :walkthrough, walkthrough: wt}), do: "Walkthrough #{wt}"

  def describe(%{kind: :step, walkthrough: wt, step: step}),
    do: "Walkthrough #{wt}, Step #{step}"

  def describe(%{
        kind: :step_lines,
        walkthrough: wt,
        step: step,
        path: path,
        start: line,
        end: line
      }),
      do: "Walkthrough #{wt}, Step #{step}, #{path} line #{line}"

  def describe(%{
        kind: :step_lines,
        walkthrough: wt,
        step: step,
        path: path,
        start: first,
        end: last
      }),
      do: "Walkthrough #{wt}, Step #{step}, #{path} lines #{first}-#{last}"

  attr :thread, :map,
    required: true,
    doc: "from `Reviewing.threads/1`: Comments and `open?` loaded"

  attr :editing, :string, default: nil, doc: "the id of the Comment being edited, if any"

  attr :open?, :boolean,
    default: true,
    doc: "whether the Session is still open: a Draft of an ended one is read only"

  attr :linked_walkthroughs, :list,
    default: [],
    doc: "Walkthroughs linked to this Thread via `requested_by_thread_id`"

  @doc """
  A Thread: its name, Anchor and Comments, with Edit and Discard on the human's own Drafts,
  and Reply, Resolve and Reopen where the Session takes them.
  """
  # One already on the Forge is drawn by `forges_thread/1`.
  @spec thread(map()) :: Phoenix.LiveView.Rendered.t()
  def thread(%{thread: %Akshually.Forge.RemoteThread{}} = assigns), do: forges_thread(assigns)

  def thread(assigns) do
    ~H"""
    <article
      id={Threads.dom_id(@thread)}
      data-thread={Reviewing.thread_id(@thread)}
      data-anchor-kind={@thread.kind}
      class="my-1 min-w-0 break-words rounded-box border border-base-300 bg-base-100 p-3 font-sans text-sm"
    >
      <header class="mb-1 flex flex-wrap items-center gap-2 text-xs">
        <span class="font-semibold text-base-content/70">{Reviewing.thread_id(@thread)}</span>
        <span class="text-base-content/70">{describe(Reviewing.anchor(@thread))}</span>
        <span
          :if={Map.get(@thread, :walkthrough_requested, false)}
          data-walkthrough-requested
          class="badge badge-sm badge-info"
        >
          Walkthrough requested
        </span>
        <span :if={@thread.outdated} data-outdated class="badge badge-sm badge-warning">Outdated</span>
        <span :if={@thread.reopened} class="badge badge-sm badge-outline">Reopened</span>
      </header>
      <.collapsed_when_resolved thread={@thread}>
        <%!-- Its code is gone from the Changeset: show the code it was written against. --%>
        <.code_excerpt
          :if={@thread.outdated and @thread.excerpt != ""}
          code={@thread.excerpt}
          class="mb-1"
        />
        <.comment
          :for={comment <- @thread.comments}
          comment={comment}
          thread={@thread}
          editing={@editing}
          open?={@open?}
        />
        <div :if={@linked_walkthroughs != []} class="mt-2 flex flex-wrap gap-2">
          <button
            :for={wt <- @linked_walkthroughs}
            type="button"
            data-open-walkthrough={Reviewing.walkthrough_id(wt)}
            class="btn btn-ghost btn-xs"
            phx-click="select_review_view"
            phx-value-view={Reviewing.walkthrough_id(wt)}
          >
            Open walkthrough: {wt.title}
          </button>
        </div>
        <.comment_form
          :if={@thread.open? and Reviewing.sent?(@thread)}
          id={"reply-#{Reviewing.thread_id(@thread)}"}
          submit="reply"
          label={if @thread.on_pull_request?, do: "Ask", else: "Reply"}
          rows={2}
          placeholder={
            if @thread.on_pull_request?, do: "Ask the agent (markdown)", else: "Reply (markdown)"
          }
          class="mt-2"
        >
          <input type="hidden" name="thread" value={@thread.id} />
          <:actions>
            <button
              :if={!@thread.resolved_by}
              type="button"
              class="btn btn-ghost btn-sm"
              phx-click="resolve"
              phx-value-id={@thread.id}
            >
              Resolve
            </button>
            <button
              :if={@thread.resolved_by}
              type="button"
              class="btn btn-ghost btn-sm"
              phx-click="reopen"
              phx-value-id={@thread.id}
            >
              Reopen
            </button>
          </:actions>
        </.comment_form>
      </.collapsed_when_resolved>
    </article>
    """
  end

  # The human can edit or discard their own Draft, and a co-Reviewer's.
  defp editable?(comment), do: Reviewing.draft?(comment) or Reviewing.agent_draft?(comment)

  attr :body, :string, required: true, doc: "markdown, from anyone: raw HTML in it is dropped"
  attr :class, :any, default: nil, doc: "extra classes such as muted text colour"
  attr :rest, :global

  @doc "The Markdown body: a Comment's or Walkthrough Step's markdown body rendered safely, with raw HTML dropped."
  @spec markdown_body(map()) :: Phoenix.LiveView.Rendered.t()
  def markdown_body(assigns) do
    ~H"""
    <div class={["markdown break-words" | List.wrap(@class)]} {@rest}>
      {Phoenix.HTML.raw(Markdown.to_html(@body))}
    </div>
    """
  end

  attr :comment, Akshually.Reviewing.Comment, required: true
  attr :thread, :map, required: true
  attr :editing, :string, default: nil
  attr :open?, :boolean, default: true

  # The same data in a Thread and in a Forge's Thread (a reply Draft): the Thread says what differs.
  defp comment(assigns) do
    assigns = assign(assigns, :label, label(assigns.thread, assigns.comment))
    assigns = assign(assigns, :suggestion, suggestion(assigns.thread, assigns.comment))

    ~H"""
    <div
      id={"comment-#{@comment.id}"}
      data-author={author(@thread, @comment)}
      data-reply-draft={reply_draft?(@thread)}
      class={comment_class(@thread)}
    >
      <.comment_form
        :if={@editing == @comment.id}
        id={"edit-#{@comment.id}"}
        submit="save_comment"
        label="Save"
        value={Reviewing.write_suggestion(@comment.body, @suggestion)}
        cancel="cancel_edit"
      >
        <input type="hidden" name="_id" value={@comment.id} />
      </.comment_form>
      <div :if={@editing != @comment.id}>
        <p :if={@label} class="text-xs font-semibold text-base-content/70">{@label}</p>
        <.markdown_body :if={@comment.body != ""} body={@comment.body} />
        <p :if={@suggestion} class="mt-1 text-xs text-base-content/70">Suggested change:</p>
        <.code_excerpt :if={@suggestion} code={@suggestion} />
        <div
          :if={editable?(@comment) or @comment.published_at}
          class="mt-1 flex items-center gap-2 text-xs"
        >
          <span :if={Reviewing.draft?(@comment)} class="badge badge-sm badge-outline">Draft</span>
          <span :if={Reviewing.agent_draft?(@comment)} class="badge badge-sm badge-info">
            Agent's Draft
          </span>
          <span :if={@comment.published_at} class="badge badge-sm badge-success">Published</span>
          <button
            :if={@open? and Reviewing.agent_draft?(@comment) and keepable?(@thread)}
            class="link"
            phx-click="keep_comment"
            phx-value-id={@comment.id}
          >
            Keep
          </button>
          <button
            :if={@open? and editable?(@comment)}
            class="link"
            phx-click="edit_comment"
            phx-value-id={@comment.id}
          >
            Edit
          </button>
          <button
            :if={@open? and editable?(@comment)}
            class="link"
            phx-click="discard_comment"
            phx-value-id={@comment.id}
          >
            Discard
          </button>
        </div>
      </div>
    </div>
    """
  end

  defp author(%RemoteThread{}, _comment), do: nil
  defp author(_thread, comment), do: comment.author

  defp reply_draft?(%RemoteThread{}), do: true
  defp reply_draft?(_thread), do: nil

  defp comment_class(%RemoteThread{}), do: "mt-2 border-l-2 border-primary pl-2"
  defp comment_class(_thread), do: "mt-1"

  defp label(%RemoteThread{}, _comment), do: "You"
  defp label(_thread, %{author: :agent}), do: "Agent"
  defp label(_thread, _comment), do: nil

  # Publish sends a reply's body only, so a reply Draft shows no suggestion.
  defp suggestion(%RemoteThread{}, _comment), do: nil
  defp suggestion(_thread, comment), do: comment.suggestion

  # An agent's Draft is kept while its Thread is open. A Forge's Thread has none.
  defp keepable?(%RemoteThread{}), do: false
  defp keepable?(thread), do: thread.open?

  attr :anchor, :map, required: true
  attr :walkthrough_request?, :boolean, default: false

  @doc "The form a human writes a new Thread's first Comment (or Walkthrough request note) in."
  @spec composer(map()) :: Phoenix.LiveView.Rendered.t()
  def composer(assigns) do
    ~H"""
    <.comment_form
      id="composer"
      submit="start_thread"
      label={if @walkthrough_request?, do: "Ask for walkthrough", else: "Comment"}
      placeholder={
        if @walkthrough_request?,
          do: "Optional note (markdown)",
          else: "Write a Comment (markdown)"
      }
      focus
      cancel="cancel_composer"
      class="my-1 rounded-box border border-primary bg-base-100 p-3 font-sans text-sm"
    >
      <p class="text-xs text-base-content/70">
        {if @walkthrough_request?, do: "Ask for walkthrough on ", else: "New Thread on "}{describe(
          @anchor
        )}
      </p>
      <:actions>
        <button
          :if={@anchor.kind == :lines and not @walkthrough_request?}
          type="button"
          data-ask-walkthrough
          class="btn btn-ghost btn-sm"
          phx-click="switch_to_walkthrough_request"
        >
          Ask for walkthrough
        </button>
      </:actions>
    </.comment_form>
    """
  end

  attr :id, :string, required: true
  attr :submit, :string, required: true, doc: "the `phx-submit` event"
  attr :label, :string, required: true, doc: "the submit button's words"
  attr :rows, :integer, default: 3
  attr :placeholder, :string, default: nil
  attr :value, :string, default: nil, doc: "the text of an edit"
  attr :focus, :boolean, default: false
  attr :class, :string, default: nil
  attr :cancel, :string, default: nil, doc: "the Cancel button's event: none when nil"
  slot :inner_block, required: true, doc: "what stands before the field"
  slot :actions, required: false, doc: "buttons after the submit"

  defp comment_form(assigns) do
    ~H"""
    <form id={@id} phx-submit={@submit} class={[@class, "flex flex-col gap-2"]}>
      {render_slot(@inner_block)}
      <textarea
        data-enter-sends
        name="body"
        class="textarea w-full"
        rows={@rows}
        placeholder={@placeholder}
        phx-mounted={@focus && JS.focus()}
      >{@value}</textarea>
      <div class="flex gap-2">
        <button type="submit" class="btn btn-primary btn-sm">{@label}</button>
        <button :if={@cancel} type="button" class="btn btn-ghost btn-sm" phx-click={@cancel}>Cancel</button>
        {render_slot(@actions)}
      </div>
    </form>
    """
  end

  attr :thread, Akshually.Forge.RemoteThread, required: true
  attr :editing, :string, default: nil
  attr :open?, :boolean, default: true

  defp forges_thread(assigns) do
    ~H"""
    <article
      id={Threads.dom_id(@thread)}
      data-remote-thread={@thread.id}
      data-anchor-kind={@thread.kind}
      data-state={state(@thread)}
      class="my-1 min-w-0 break-words rounded-box border border-base-300 bg-base-100 p-3 font-sans text-sm"
    >
      <header class="mb-1 flex flex-wrap items-center gap-2 text-xs">
        <span class="text-base-content/70">{describe(anchor(@thread))}</span>
        <span :if={@thread.outdated} class="badge badge-warning badge-sm">Outdated</span>
      </header>
      <.collapsed_when_resolved thread={@thread}>
        <%!-- The code an Outdated Thread was written against may be gone from the Changeset. --%>
        <.code_excerpt
          :if={@thread.outdated and @thread.diff_hunk != ""}
          code={@thread.diff_hunk}
          class="mb-1"
        />
        <div :for={comment <- @thread.comments} class="mt-1">
          <p class="text-xs font-semibold text-base-content/70">{comment.author}</p>
          <.markdown_body body={comment.body} />
        </div>
        <%!-- The human's replies in it: Drafts until a Publish sends them. --%>
        <.comment
          :for={draft <- @thread.drafts}
          comment={draft}
          thread={@thread}
          editing={@editing}
          open?={@open?}
        />
        <.comment_form
          :if={@thread.replying?}
          id={"reply-#{@thread.id}"}
          submit="save_reply"
          label="Reply"
          placeholder="Reply (markdown)"
          focus
          cancel="cancel_reply"
          class="mt-2"
        >
          <input type="hidden" name="_id" value={@thread.id} />
        </.comment_form>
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

  defp collapsed_when_resolved(%{thread: %{resolved_by: nil}} = assigns),
    do: ~H"{render_slot(@inner_block)}"

  defp collapsed_when_resolved(assigns) do
    ~H"""
    <details id={resolved_id(@thread)} phx-mounted={JS.ignore_attributes("open")}>
      <summary class="cursor-pointer text-xs">
        <span class="badge badge-success badge-sm">Resolved by {resolved_by(@thread)}</span>
      </summary>
      {render_slot(@inner_block)}
    </details>
    """
  end

  defp resolved_id(%RemoteThread{id: id}), do: "remote-resolved-#{id}"
  defp resolved_id(thread), do: "resolved-#{Reviewing.thread_id(thread)}"

  defp resolved_by(%RemoteThread{resolved_by: by}), do: by
  defp resolved_by(%{resolved_by: :agent}), do: "the agent"
  defp resolved_by(_thread), do: "you"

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
