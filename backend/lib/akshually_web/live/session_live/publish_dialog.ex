defmodule AkshuallyWeb.SessionLive.PublishDialog do
  @moduledoc """
  The Publish dialog of a Pull Request's page: where the review goes, the Drafts that will be
  sent and the ones left out, the Verdict choice and the summary. Publishing sends them to the
  Forge as one review.

  The plan is read from the Forge (it says which Verdicts it takes), and Publish waits on the
  Forge, so both run off the page's process. A Publish the Forge refuses leaves the Drafts as
  they were, says why in the dialog and lets the human try again. The page is told when the
  dialog closes; a Publish that went through ends the Session, which the page shows.
  """

  use AkshuallyWeb, :live_component

  alias Akshually.Reviewing
  alias AkshuallyWeb.ThreadComponents

  @doc "How a Verdict is named to the human."
  @spec verdict_label(Akshually.Forge.Review.verdict()) :: String.t()
  def verdict_label(:approve), do: "Approve"
  def verdict_label(:request_changes), do: "Request changes"
  def verdict_label(:feedback), do: "Feedback"

  @impl true
  def update(%{session: session}, socket) do
    if Map.has_key?(socket.assigns, :plan) do
      {:ok, assign(socket, :session, session)}
    else
      {:ok,
       socket
       |> assign(session: session, verdict: nil, summary: "", error: nil, busy: false)
       |> assign_async(:plan, fn -> load_plan(session) end)}
    end
  end

  defp load_plan(session) do
    case Reviewing.publish_plan(session) do
      {:ok, plan} -> {:ok, %{plan: plan}}
      {:error, message} -> {:error, message}
    end
  end

  @impl true
  def handle_event("change", params, socket) do
    {:noreply,
     assign(socket,
       verdict: verdict(params["verdict"]) || socket.assigns.verdict,
       summary: params["summary"] || socket.assigns.summary
     )}
  end

  def handle_event("publish", params, socket) do
    socket = handle_change(socket, params)

    case chosen(socket.assigns) do
      nil ->
        {:noreply, assign(socket, :error, "choose a Verdict")}

      verdict ->
        %{session: session, summary: summary} = socket.assigns

        {:noreply,
         socket
         |> assign(busy: true, error: nil)
         |> start_async(:publish, fn -> Reviewing.publish(session, verdict, summary) end)}
    end
  end

  def handle_event("cancel", _params, socket) do
    if not socket.assigns.busy, do: send(self(), {__MODULE__, :closed})
    {:noreply, socket}
  end

  defp handle_change(socket, params) do
    {:noreply, socket} = handle_event("change", params, socket)
    socket
  end

  @impl true
  def handle_async(:publish, {:ok, {:ok, _session}}, socket) do
    send(self(), {__MODULE__, :closed})
    {:noreply, assign(socket, busy: false)}
  end

  def handle_async(:publish, {:ok, {:error, message}}, socket),
    do: {:noreply, assign(socket, busy: false, error: message)}

  def handle_async(:publish, {:exit, _reason}, socket),
    do: {:noreply, assign(socket, busy: false, error: "can't publish: something went wrong")}

  defp verdict("approve"), do: :approve
  defp verdict("request_changes"), do: :request_changes
  defp verdict("feedback"), do: :feedback
  defp verdict(_none), do: nil

  # The Verdict picked, or the only one the Forge offers.
  defp chosen(%{verdict: verdict}) when verdict != nil, do: verdict
  defp chosen(%{plan: %{ok?: true, result: %{verdicts: [only]}}}), do: only
  defp chosen(_none), do: nil

  defp sent_count(%{plan: %{ok?: true, result: plan}}), do: length(plan.kept)
  defp sent_count(_loading), do: 0

  defp button_label(assigns) do
    sent = sent_count(assigns)
    comments = "#{sent} #{if sent == 1, do: "Comment", else: "Comments"}"

    case chosen(assigns) do
      _verdict when assigns.busy -> "Publishing…"
      nil -> "Publish"
      verdict when sent > 0 -> "Publish #{comments} · #{verdict_label(verdict)}"
      verdict -> "Publish · #{verdict_label(verdict)}"
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div id="publish" class="modal modal-open" role="dialog" aria-modal="true">
      <div class="modal-box max-w-2xl">
        <h3 class="text-lg font-semibold">Publish review</h3>
        <.async_result :let={plan} assign={@plan}>
          <:loading>
            <span class="text-sm"><span class="loading loading-spinner"></span> Asking the Forge…</span>
          </:loading>
          <:failed :let={{:error, message}}>
            <div role="alert" class="alert alert-error my-2">{message}</div>
            <button class="btn" phx-click="cancel" phx-target={@myself}>Close</button>
          </:failed>
          <p class="text-sm text-base-content/70">
            Sent to {plan.host} as one review on {plan.reference}, under your name.
          </p>
          <form
            id="publish-form"
            phx-change="change"
            phx-submit="publish"
            phx-target={@myself}
            class="mt-3 flex flex-col gap-3"
          >
            <div class="flex max-h-80 flex-col gap-2 overflow-y-auto">
              <.draft_card
                :for={{thread, comments} <- plan.kept}
                thread={thread}
                comments={comments}
                sent
              />
              <div :if={plan.discarded != []} data-left-out-section class="flex flex-col gap-2">
                <h3 class="mt-2 text-sm font-semibold text-base-content/70">
                  Left out: not sent
                </h3>
                <.draft_card
                  :for={{thread, comments} <- plan.discarded}
                  thread={thread}
                  comments={comments}
                  sent={false}
                />
              </div>
              <p
                :for={{what, threads} <- [{"Resolve", plan.resolve}, {"Reopen", plan.reopen}]}
                :if={threads != []}
                data-resolve-thread
                class="text-sm"
              >
                {what} on the Forge: {Enum.map_join(threads, ", ", &Reviewing.thread_id/1)}
              </p>
              <p
                :if={
                  plan.kept == [] and plan.discarded == [] and plan.resolve == [] and
                    plan.reopen == []
                }
                class="text-sm text-base-content/70"
              >
                No Drafts: only the Verdict and summary go out.
              </p>
            </div>

            <fieldset class="flex flex-wrap gap-4">
              <legend class="text-sm font-semibold text-base-content/70">Verdict</legend>
              <label :for={verdict <- plan.verdicts} class="label cursor-pointer gap-2 text-sm">
                <input
                  type="radio"
                  name="verdict"
                  value={verdict}
                  class="radio radio-sm"
                  checked={chosen(assigns) == verdict}
                />
                {verdict_label(verdict)}
              </label>
            </fieldset>
            <p :if={plan.own?} class="text-xs text-base-content/70">
              Your own Pull Request: the Forge offers only the Verdicts above.
            </p>

            <textarea
              name="summary"
              class="textarea w-full"
              rows="3"
              placeholder="Summary (optional, markdown): the review body"
            >{@summary}</textarea>
            <p class="text-xs text-base-content/70">
              Feedback is published as the Forge's "Comment".
            </p>

            <div :if={@error} role="alert" class="alert alert-error">{@error}</div>

            <div class="modal-action">
              <button type="button" class="btn btn-ghost" phx-click="cancel" phx-target={@myself}>
                Cancel
              </button>
              <button
                type="submit"
                class="btn btn-primary"
                disabled={chosen(assigns) == nil or @busy}
              >
                {button_label(assigns)}
              </button>
            </div>
          </form>
        </.async_result>
      </div>
    </div>
    """
  end

  attr :thread, :map, required: true
  attr :comments, :list, required: true
  attr :sent, :boolean, required: true

  defp draft_card(assigns) do
    ~H"""
    <div
      data-sent={@sent && ""}
      data-left-out={!@sent && ""}
      class="rounded-box border border-base-300 bg-base-100 p-3 text-sm"
    >
      <p class="text-xs font-semibold text-base-content/70">
        {label(@thread)}{if !@sent, do: " (not sent)"}
      </p>
      <div :for={comment <- @comments} class="flex flex-col gap-1">
        <p class={["whitespace-pre-wrap", !@sent && "text-base-content/70"]}>{comment.body}</p>
        <pre
          :if={comment.suggestion}
          class={[
            "overflow-x-auto rounded-field bg-base-200 p-2 text-xs",
            !@sent && "text-base-content/70"
          ]}
        >{comment.suggestion}</pre>
      </div>
    </div>
    """
  end

  defp label(%{forge_id: id} = thread) when is_binary(id),
    do: "Reply in #{Reviewing.thread_id(thread)} on #{where(thread)}"

  defp label(thread), do: where(thread)

  defp where(thread), do: ThreadComponents.describe(Reviewing.anchor(thread))
end
