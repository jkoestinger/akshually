defmodule AkshuallyWeb.SessionLive.Sections do
  @moduledoc """
  The sections rendered by `AkshuallyWeb.SessionLive.Show`: the Session header, waiting
  banner, General and Outdated Thread lists, Diff layout switcher, and Changeset file list.
  """

  use AkshuallyWeb, :html

  import AkshuallyWeb.ThreadComponents

  alias Akshually.Reviewing
  alias Akshually.Reviewing.Session
  alias AkshuallyWeb.SessionLive.Ending
  alias AkshuallyWeb.SessionLive.FileDiff
  alias AkshuallyWeb.SessionLive.FileViewer
  alias AkshuallyWeb.SessionLive.Messages
  alias AkshuallyWeb.SessionLive.Threads
  alias Phoenix.LiveView.AsyncResult

  attr :session, Session, required: true
  attr :threads, :list, required: true, doc: "the Session's own: what a Round would carry"

  @doc "The Session header: the title, subtitle, Turn indicator, Session actions, and Ending badge."
  @spec session_header(map()) :: Phoenix.LiveView.Rendered.t()
  def session_header(assigns) do
    ~H"""
    <div class="flex items-center justify-between gap-4">
      <div class="min-w-0">
        <h1 class="truncate text-xl font-semibold">
          {if @session.source in [:pull_request, :walkthrough],
            do: @session.title,
            else: @session.branch}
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
        <button
          :if={@session.source != :walkthrough}
          type="button"
          class="btn btn-ghost btn-sm"
          phx-click="ask_walkthrough_on_review"
          data-ask-walkthrough-review
        >
          Ask for walkthrough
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
      Waiting for the agent. You can go on writing Comments: {if @session.source in [
                                                                   :local,
                                                                   :walkthrough
                                                                 ],
                                                                 do: "they go with the next Round.",
                                                                 else:
                                                                   "your questions go with the next Round, the rest waits for Publish."}
    </p>
    """
  end

  attr :threads, :list, required: true, doc: "the General Threads to draw"
  attr :remote_threads, AsyncResult, required: true, doc: "says why the Forge's can't be shown"
  attr :editing, :string, required: true, doc: "the id of the Comment being edited, if any"
  attr :composer, :map, required: true, doc: "the Comment being written, if any"
  attr :changeset, AsyncResult, required: true
  attr :generation, :integer, default: nil
  attr :session, Session, required: true
  attr :walkthroughs_by_thread, :map, default: %{}

  @doc "The General section: Review-wide Threads, remote Thread errors, the Composer, and Review actions."
  @spec general(map()) :: Phoenix.LiveView.Rendered.t()
  def general(assigns) do
    ~H"""
    <section id="general" class="flex flex-col gap-1">
      <h2 class="text-sm font-semibold text-base-content/70">General</h2>
      <.thread
        :for={thread <- @threads}
        thread={thread}
        editing={@editing}
        open?={reviewable?(@session)}
        linked_walkthroughs={Map.get(@walkthroughs_by_thread, Map.get(thread, :id), [])}
      />
      <.async_result :let={_threads} assign={@remote_threads}>
        <:failed :let={reason}>
          <div role="alert" class="alert alert-warning">
            can't show the Threads already on the Pull Request: {Messages.async_error(reason)}
          </div>
        </:failed>
      </.async_result>
      <.composer
        :if={
          @composer &&
            (@composer.anchor.kind == :review or unplaced?(@composer, @changeset, @generation))
        }
        anchor={@composer.anchor}
        walkthrough_request?={Map.get(@composer, :walkthrough_request?, false)}
      />
      <div :if={reviewable?(@session)} class="flex flex-wrap items-center gap-2">
        <button class="btn btn-ghost btn-sm" phx-click="comment_on_review">
          Comment on the Review
        </button>
      </div>
    </section>
    """
  end

  attr :threads, :list, required: true, doc: "the Outdated Threads to draw"
  attr :editing, :string, required: true, doc: "the id of the Comment being edited, if any"
  attr :session, Session, required: true
  attr :walkthroughs_by_thread, :map, default: %{}

  @doc "The Outdated section: Threads whose Anchors are no longer in the Changeset."
  @spec outdated(map()) :: Phoenix.LiveView.Rendered.t()
  def outdated(assigns) do
    ~H"""
    <section :if={@threads != []} id="outdated" class="flex flex-col gap-1">
      <h2 class="text-sm font-semibold text-base-content/70">Outdated</h2>
      <.thread
        :for={thread <- @threads}
        thread={thread}
        editing={@editing}
        open?={reviewable?(@session)}
        linked_walkthroughs={Map.get(@walkthroughs_by_thread, Map.get(thread, :id), [])}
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

  attr :threads_by_file, :map,
    required: true,
    doc: "Threads placed in the view, keyed by file path"

  attr :diff_layout, :atom, required: true
  attr :generation, :integer, required: true, doc: "of the Changeset, nil until one is read"
  attr :view, :atom, required: true
  attr :composer, :map, required: true, doc: "the Comment being written, if any"
  attr :editing, :string, required: true, doc: "the id of the Comment being edited, if any"
  attr :session, Session, required: true
  attr :viewed, AsyncResult, required: true, doc: "the paths ticked as viewed"
  attr :walkthroughs_by_thread, :map, default: %{}
  attr :comment_outside_hunks?, :boolean, default: true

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
        :for={{file, file_threads} <- file_entries(changeset.files, @threads_by_file)}
        module={FileDiff}
        id={FileViewer.component_id(file.path)}
        file={file}
        layout={@diff_layout}
        generation={@generation}
        view={@view}
        threads={file_threads}
        composer={composer_in(@composer, file.path)}
        editing={Threads.editing_in(@editing, file_threads)}
        open?={reviewable?(@session)}
        viewed?={FileViewer.viewed?(@viewed, file.path)}
        walkthroughs_by_thread={@walkthroughs_by_thread}
        comment_outside_hunks?={@comment_outside_hunks?}
      />
    </.async_result>
    """
  end

  defp file_entries(files, threads_by_file) do
    Enum.map(files, &{&1, Map.get(threads_by_file, &1.path, [])})
  end

  # Whether the Session passes the Turn to an agent: local work and standalone Walkthroughs
  # always, a Pull Request once a co-Reviewer is in it (the human's questions go to it).
  defp agent_turns?(session),
    do: session.source in [:local, :walkthrough] or session.agent == :co_reviewer

  # Comments are written while the Session is open.
  defp reviewable?(session), do: Reviewing.outcome(session) == nil

  # The composer, for the file it is on.
  defp composer_in(%{anchor: %{kind: kind, path: path}} = composer, path)
       when kind in [:file, :lines],
       do: composer

  defp composer_in(_composer, _path), do: nil

  # A Comment being written on a file or lines that the Changeset now shown no longer has (a
  # reload, the agent's `review`, or another view) is kept in General, so what was typed isn't lost.
  defp unplaced?(%{anchor: %{kind: :file, path: path}}, %{ok?: true} = changeset, _generation) do
    not FileViewer.listed?(changeset.result, path)
  end

  defp unplaced?(
         %{anchor: %{kind: :lines, path: path, side: side, end: last}} = composer,
         %{ok?: true} = changeset,
         generation
       ) do
    file = Enum.find(changeset.result.files, &(&1.path == path))

    expanded_in_current? =
      Map.get(composer, :expanded?, false) and Map.get(composer, :generation) == generation

    is_nil(file) or
      (not expanded_in_current? and
         not Enum.any?(file.lines, &(Map.get(&1, side) == last and &1.kind != :hunk)))
  end

  defp unplaced?(_composer, _changeset, _generation), do: false

  # "Hand over 2 Drafts": what the next Round carries, a reopened Thread being one of it too.
  defp hand_over_label(threads) do
    count = Reviewing.to_hand_over(threads)
    noun = if Enum.any?(threads, & &1.reopened), do: "item", else: "Draft"
    "Hand over #{count} #{noun}#{if count == 1, do: "", else: "s"}"
  end
end
