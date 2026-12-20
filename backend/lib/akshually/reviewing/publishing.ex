defmodule Akshually.Reviewing.Publishing do
  @moduledoc """
  What Publish sends from a Pull Request Session: which Drafts are kept and which are left
  out, and the review made of them. Pure over the Session's Threads; the domain does the
  rest (asking the Forge, writing the result).

  The rules are the Rust core's: only the opening Draft of a new Thread goes out, and only
  the human's; a new Thread gone Outdated stays; every reply Draft in a Thread already on the
  Forge goes out as one reply; Drafts on the Review as a whole join the summary.
  """

  alias Akshually.Forge.Review
  alias Akshually.Reviewing.Anchor
  alias Akshually.Reviewing.Comment
  alias Akshually.Reviewing.ConversationRules
  alias Akshually.Reviewing.Thread

  defmodule Plan do
    @moduledoc """
    What a Publish would do now, for the Publish dialog: where the review goes (`host` and
    `reference`), the Verdicts the Forge takes (`own?` says the human wrote the Pull Request),
    and the Drafts it sends (`kept`) and leaves out (`discarded`), each Thread with only its
    Drafts. `resolve` and `reopen` are the Threads on the Forge it marks Resolved there, or
    reopens.
    """

    @type entry :: {Thread.t(), [Comment.t()]}
    @type t :: %__MODULE__{
            host: String.t(),
            reference: String.t(),
            own?: boolean(),
            verdicts: [Review.verdict()],
            kept: [entry()],
            discarded: [entry()],
            resolve: [Thread.t()],
            reopen: [Thread.t()]
          }
    defstruct [
      :host,
      :reference,
      :own?,
      :verdicts,
      kept: [],
      discarded: [],
      resolve: [],
      reopen: []
    ]
  end

  @typedoc "The Forge's Threads still there, by id, and whether each is Resolved there; or `:all`."
  @type on_forge :: %{optional(String.t()) => boolean()} | :all

  @doc """
  The Threads on the Forge that Publish marks Resolved there and those it reopens: the ones
  the human asked for, where the Forge's Thread isn't in that state already (someone may have
  done it meanwhile) and is still there.
  """
  @spec resolutions([Thread.t()], on_forge()) :: %{resolve: [Thread.t()], reopen: [Thread.t()]}
  def resolutions(_threads, :all), do: %{resolve: [], reopen: []}

  def resolutions(threads, on_forge) do
    asked = fn want, resolved_on_forge? ->
      for %Thread{forge_id: id, forge_resolution: ^want} = thread <- threads,
          Map.get(on_forge, id) == resolved_on_forge?,
          do: thread
    end

    %{resolve: asked.(:resolve, false), reopen: asked.(:reopen, true)}
  end

  @doc """
  Sorts the Drafts of `threads` (with their Comments, by number) into kept and discarded.
  `on_forge` says, by id, which of the Forge's Threads are still there and whether each is
  Resolved there, or is `:all` when not asked: replies
  in a Thread that has gone from the Forge stay out of the review.
  """
  @spec sort([Thread.t()], on_forge()) ::
          %{kept: [Plan.entry()], discarded: [Plan.entry()]}
  def sort(threads, on_forge \\ :all) do
    sorted =
      for thread <- threads,
          drafts =
            Enum.filter(
              thread.comments,
              &(ConversationRules.draft?(&1) or ConversationRules.agent_draft?(&1))
            ),
          drafts != [] do
        sort_thread(thread, drafts, on_forge)
      end

    %{
      kept: for({:kept, entry} <- sorted, do: entry),
      discarded: for({:discarded, entry} <- sorted, do: entry)
    }
  end

  # A reply: the Thread is there on the Forge whatever became of its code.
  defp sort_thread(%Thread{forge_id: id} = thread, drafts, on_forge) when is_binary(id) do
    if Enum.all?(drafts, &(&1.author == :human)) and
         (on_forge == :all or is_map_key(on_forge, id)),
       do: {:kept, {thread, drafts}},
       else: {:discarded, {thread, drafts}}
  end

  # A new Thread sends its opening Draft; what follows it stays here.
  defp sort_thread(thread, drafts, _on_forge) do
    [opening | _] = thread.comments

    if ConversationRules.draft?(opening) and opening.author == :human and not thread.outdated,
      do: {:kept, {thread, [opening]}},
      else: {:discarded, {thread, drafts}}
  end

  @doc """
  The review of `kept` Drafts with `verdict` and the human's `summary`. Drafts on the Review
  as a whole join the summary in its body.
  """
  @spec review(Review.verdict(), String.t(), [Plan.entry()], %{
          optional(:resolve) => [Thread.t()],
          optional(:reopen) => [Thread.t()]
        }) :: Review.t()
  def review(verdict, summary, kept, resolutions \\ %{}) do
    initial = %Review{
      verdict: verdict,
      resolve: Enum.map(Map.get(resolutions, :resolve, []), & &1.forge_id),
      reopen: Enum.map(Map.get(resolutions, :reopen, []), & &1.forge_id)
    }

    {comments, replies, notes} = Enum.reduce(kept, {[], [], []}, &add/2)

    body = Enum.reject([String.trim(summary) | Enum.reverse(notes)], &(&1 == ""))

    %{
      initial
      | body: Enum.join(body, "\n\n"),
        comments: Enum.reverse(comments),
        replies: Enum.reverse(replies)
    }
  end

  defp add({thread, drafts}, {comments, replies, notes}) do
    text = Enum.map_join(drafts, "\n\n", &String.trim(&1.body))

    case thread do
      %Thread{forge_id: id} when is_binary(id) ->
        {comments, [%Review.Reply{thread: id, body: text} | replies], notes}

      %Thread{kind: :review} ->
        {comments, replies, [text | notes]}

      %Thread{} ->
        comment = %Review.Comment{
          anchor: Anchor.of(thread),
          body: text,
          suggestion: Enum.find_value(drafts, & &1.suggestion)
        }

        {[comment | comments], replies, notes}
    end
  end

  @doc "Whether `review` says anything: only an approval may go out with nothing."
  @spec empty?(Review.t()) :: boolean()
  def empty?(%Review{body: "", comments: [], replies: []}), do: true
  def empty?(%Review{}), do: false
end
