defmodule AkshuallyWeb.SessionLive.Sections do
  @moduledoc """
  The sections rendered by `AkshuallyWeb.SessionLive.Show`: the Session header, waiting
  banner, General and Outdated Thread lists, Diff layout switcher, and Changeset file list,
  plus the pure Thread-grouping helpers they share.
  """

  use AkshuallyWeb, :html

  import AkshuallyWeb.ThreadComponents

  alias Akshually.Changeset
  alias Akshually.Forge.RemoteThread
  alias Akshually.Reviewing
  alias Akshually.Reviewing.Session
  alias AkshuallyWeb.SessionLive.Ending
  alias AkshuallyWeb.SessionLive.FileDiff
  alias AkshuallyWeb.SessionLive.Messages
  alias AkshuallyWeb.SessionLive.Viewing
  alias Phoenix.LiveView.AsyncResult

  @doc """
  Combines the Forge's remote Threads (once loaded) with the Session's own `threads`,
  attaching any local reply Drafts and pending resolution choices to each remote Thread.
  """
  @spec all_threads(AsyncResult.t(), [map()], String.t() | nil, Session.t(), [map()]) :: [map()]
  def all_threads(remote_threads, replies, replying, session, threads),
    do: remote(remote_threads, replies, replying, session) ++ threads

  @doc "Returns whether `path` is listed among the files of `changeset`."
  @spec listed?(Changeset.t(), String.t()) :: boolean()
  def listed?(changeset, path), do: Enum.any?(changeset.files, &(&1.path == path))

  attr :session, Session, required: true
  attr :threads, :list, required: true, doc: "the Session's own: what a Round would carry"

  @doc "The Session header: the title, subtitle, Turn indicator, Session actions, and Ending badge."
  @spec session_header(map()) :: Phoenix.LiveView.Rendered.t()
  def session_header(assigns) do
    ~H"""
    <div class="flex items-center justify-between gap-4">
      <div class="min-w-0">
        <h1 class="truncate text-xl font-semibold">
          {if @session.source == :pull_request, do: @session.title, else: @session.branch}
        </h1>
        <p class="truncate text-sm text-base-content/70">
          {if @session.source == :pull_request,
            do: Reviewing.name(@session),
            else: @session.repo}
        </p>
      </div>
      <div :if={Reviewing.outcome(@session) == nil} class="flex shrink-0 items-center gap-3">
        <span
          :if={agent_turns?(@session)}
          data-turn={@session.turn}
          class="badge badge-outline"
        >
          {if @session.turn == :human, do: "Your Turn", else: "Agent's Turn"}
        </span>
        <button
          :if={
            agent_turns?(@session) and @session.turn == :human and
              Reviewing.to_hand_over(@threads) > 0
          }
          class="btn"
          phx-click="hand_over_round"
        >
          {hand_over_label(@threads)}
        </button>
        <button
          :if={agent_turns?(@session) and @session.turn == :agent}
          class="btn"
          phx-click="take_turn_back"
        >
          Take the Turn back
        </button>
        <button class="btn" phx-click="ask_close">Close</button>
        <%!-- A Pull Request's Verdict is given by Publishing its Drafts. --%>
        <button
          :if={@session.source == :pull_request}
          class="btn btn-primary"
          phx-click="open_publish"
        >
          Publish…
        </button>
        <%!-- A co-review of local work has no Verdict: it is only closed. --%>
        <button
          :if={
            @session.source == :local and @session.agent != :co_reviewer and
              @session.turn == :human
          }
          class="btn btn-primary"
          phx-click="ask_approve"
        >
          Approve
        </button>
      </div>
      <Ending.badge session={@session} />
    </div>
    """
  end

  attr :session, Session, required: true

  @doc "Waiting for the agent: the soft info Alert shown while an open Session is on the agent's Turn."
  @spec waiting_for_the_agent(map()) :: Phoenix.LiveView.Rendered.t()
  def waiting_for_the_agent(assigns) do
    ~H"""
    <p
      :if={agent_turns?(@session) and @session.turn == :agent and Reviewing.outcome(@session) == nil}
      data-waiting
      class="alert alert-info alert-soft"
    >
      Waiting for the agent. You can go on writing Comments: {if @session.source == :local,
        do: "they go with the next Round.",
        else: "your questions go with the next Round, the rest waits for Publish."}
    </p>
    """
  end

  attr :threads, :list, required: true, doc: "all of the page's: the General ones are drawn"
  attr :remote_threads, AsyncResult, required: true, doc: "says why the Forge's can't be shown"
  attr :editing, :string, required: true, doc: "the id of the Comment being edited, if any"
  attr :composer, :map, required: true, doc: "the Comment being written, if any"
  attr :changeset, AsyncResult, required: true
  attr :session, Session, required: true

  @doc "The General section: Review-wide Threads, remote Thread errors, the Composer, and the Comment on the Review button."
  @spec general(map()) :: Phoenix.LiveView.Rendered.t()
  def general(assigns) do
    ~H"""
    <section id="general" class="flex flex-col gap-1">
      <h2 class="text-sm font-semibold text-base-content/70">General</h2>
      <.thread
        :for={thread <- general_threads(@threads)}
        thread={thread}
        editing={@editing}
        open?={reviewable?(@session)}
      />
      <.async_result :let={_threads} assign={@remote_threads}>
        <:failed :let={reason}>
          <div role="alert" class="alert alert-warning">
            can't show the Threads already on the Pull Request: {Messages.async_error(reason)}
          </div>
        </:failed>
      </.async_result>
      <.composer
        :if={@composer && (@composer.anchor.kind == :review or unplaced?(@composer, @changeset))}
        anchor={@composer.anchor}
      />
      <div :if={reviewable?(@session)}>
        <button class="btn btn-ghost btn-sm" phx-click="comment_on_review">
          Comment on the Review
        </button>
      </div>
    </section>
    """
  end

  attr :threads, :list, required: true, doc: "all of the page's: the Outdated ones are drawn"
  attr :editing, :string, required: true, doc: "the id of the Comment being edited, if any"
  attr :session, Session, required: true

  @doc "The Outdated section: Threads whose Anchors are no longer in the Changeset."
  @spec outdated(map()) :: Phoenix.LiveView.Rendered.t()
  def outdated(assigns) do
    assigns = assign(assigns, :threads, outdated_threads(assigns.threads))

    ~H"""
    <section :if={@threads != []} id="outdated" class="flex flex-col gap-1">
      <h2 class="text-sm font-semibold text-base-content/70">Outdated</h2>
      <.thread
        :for={thread <- @threads}
        thread={thread}
        editing={@editing}
        open?={reviewable?(@session)}
      />
    </section>
    """
  end

  attr :diff_layout, :atom, required: true

  @doc "The Diff layout choice: the Button group choosing between Stacked and Side by side."
  @spec diff_layout_choice(map()) :: Phoenix.LiveView.Rendered.t()
  # `data-layout-choice` is what the `.KeepPlace` hook hears a press on.
  def diff_layout_choice(assigns) do
    ~H"""
    <.button_group
      label="Diff layout"
      options={[stacked: "Stacked", side_by_side: "Side by side"]}
      chosen={@diff_layout}
      event="layout"
      name="layout"
      marker="data-layout-choice"
    />
    """
  end

  attr :changeset, AsyncResult, required: true
  attr :threads, :list, required: true, doc: "all the view places in the diff, of every file"
  attr :diff_layout, :atom, required: true
  attr :generation, :integer, required: true, doc: "of the Changeset, nil until one is read"
  attr :view, :atom, required: true
  attr :composer, :map, required: true, doc: "the Comment being written, if any"
  attr :editing, :string, required: true, doc: "the id of the Comment being edited, if any"
  attr :session, Session, required: true
  attr :viewed, AsyncResult, required: true, doc: "the paths ticked as viewed"

  @doc "The Changeset: loading state, error, empty note, or the Files under review."
  @spec changeset(map()) :: Phoenix.LiveView.Rendered.t()
  def changeset(assigns) do
    ~H"""
    <.async_result :let={changeset} assign={@changeset}>
      <:loading><span class="loading loading-spinner"></span> Reading the changes</:loading>
      <:failed :let={reason}>
        <div role="alert" class="alert alert-error">{Messages.async_error(reason)}</div>
      </:failed>
      <p :if={changeset.files == []} class="text-base-content/70">
        There are no changes to review.
      </p>
      <.live_component
        :for={file <- changeset.files}
        module={FileDiff}
        id={"file-" <> file.path}
        file={file}
        layout={@diff_layout}
        generation={@generation}
        view={@view}
        threads={file_threads(@threads, file.path)}
        composer={composer_in(@composer, file.path)}
        editing={editing_in(@editing, file_threads(@threads, file.path))}
        open?={reviewable?(@session)}
        viewed?={Viewing.viewed?(@viewed, file.path)}
      />
    </.async_result>
    """
  end

  defp general_threads(threads),
    do: Enum.filter(threads, &(&1.kind == :review and not &1.outdated))

  # A Thread whose code is gone has no place in the diff: it has a section of its own.
  defp outdated_threads(threads), do: Enum.filter(threads, & &1.outdated)

  defp file_threads(threads, path),
    do:
      Enum.filter(
        threads,
        &(&1.kind in [:file, :lines] and &1.path == path and not &1.outdated)
      )

  # The Threads the Forge already has on a Pull Request, once read: none while they are being
  # read, or when they can't be (the page says so).
  # Each carries the human's reply Drafts in it, and whether a reply is being written.
  defp remote(%{ok?: true, result: threads}, replies, replying, session) do
    for thread <- threads do
      drafts =
        for reply <- replies, reply.forge_id == thread.id, comment <- reply.comments, do: comment

      %{
        thread
        | drafts: drafts,
          replying?: thread.id == replying,
          repliable?: reviewable?(session),
          resolution: Enum.find_value(replies, &(&1.forge_id == thread.id && &1.forge_resolution))
      }
    end
  end

  defp remote(_loading_or_failed, _replies, _replying, _session), do: []

  # Whether the Session passes the Turn to an agent: local work always, a Pull Request once a
  # co-Reviewer is in it (the human's questions go to it).
  defp agent_turns?(session), do: session.source == :local or session.agent == :co_reviewer

  # Comments are written while the Session is open.
  defp reviewable?(session), do: Reviewing.outcome(session) == nil

  # The Comment being edited, for the file whose Threads hold it: the other files are not
  # told, so editing one Comment does not draw every file again.
  defp editing_in(nil, _threads), do: nil

  defp editing_in(editing, threads) do
    if Enum.any?(threads, fn thread ->
         Enum.any?(editable_comments(thread), &(&1.id == editing))
       end),
       do: editing
  end

  # A Thread already on the Forge holds the human's reply Drafts; the Forge's own Comments
  # can't be edited and have no id.
  defp editable_comments(%RemoteThread{drafts: drafts}), do: drafts
  defp editable_comments(thread), do: thread.comments

  # The composer, for the file it is on.
  defp composer_in(%{anchor: %{kind: kind, path: path}} = composer, path)
       when kind in [:file, :lines],
       do: composer

  defp composer_in(_composer, _path), do: nil

  # A Comment being written on a file or lines that the Changeset now shown no longer has (a
  # reload, the agent's `review`, or another view) is kept in General, so what was typed isn't lost.
  defp unplaced?(%{anchor: %{kind: :file, path: path}}, %{ok?: true} = changeset) do
    not listed?(changeset.result, path)
  end

  defp unplaced?(
         %{anchor: %{kind: :lines, path: path, side: side, end: last}},
         %{ok?: true} = changeset
       ) do
    file = Enum.find(changeset.result.files, &(&1.path == path))

    is_nil(file) or
      not Enum.any?(file.lines, &(Map.get(&1, side) == last and &1.kind != :hunk))
  end

  defp unplaced?(_composer, _changeset), do: false

  # "Hand over 2 Drafts": what the next Round carries, a reopened Thread being one of it too.
  defp hand_over_label(threads) do
    count = Reviewing.to_hand_over(threads)
    noun = if Enum.any?(threads, & &1.reopened), do: "item", else: "Draft"
    "Hand over #{count} #{noun}#{if count == 1, do: "", else: "s"}"
  end
end
