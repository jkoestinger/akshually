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
  alias Akshually.Reviewing.Comment
  alias Akshually.Reviewing.Drafts
  alias Akshually.Reviewing.Thread

  defmodule Plan do
    @moduledoc """
    What a Publish would do now, for the Publish dialog: where the review goes (`host` and
    `reference`), the Verdicts the Forge takes (`own?` says the human wrote the Pull Request),
    and the Drafts it sends (`kept`) and leaves out (`discarded`), each Thread with only its
    Drafts.
    """

    @type entry :: {Thread.t(), [Comment.t()]}
    @type t :: %__MODULE__{
            host: String.t(),
            reference: String.t(),
            own?: boolean(),
            verdicts: [Review.verdict()],
            kept: [entry()],
            discarded: [entry()]
          }
    defstruct [:host, :reference, :own?, :verdicts, kept: [], discarded: []]
  end

  @doc """
  Sorts the Drafts of `threads` (with their Comments, by number) into kept and discarded.
  `on_forge` is the set of ids of the Forge's Threads that are still there, or `:all`: replies
  in a Thread that has gone from the Forge stay out of the review.
  """
  @spec sort([Thread.t()], MapSet.t(String.t()) | :all) ::
          %{kept: [Plan.entry()], discarded: [Plan.entry()]}
  def sort(threads, on_forge \\ :all) do
    sorted =
      for thread <- threads,
          drafts = Enum.filter(thread.comments, &(Drafts.draft?(&1) or Drafts.agent_draft?(&1))),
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
    if Enum.all?(drafts, &(&1.author == :human)) and (on_forge == :all or id in on_forge),
      do: {:kept, {thread, drafts}},
      else: {:discarded, {thread, drafts}}
  end

  # A new Thread sends its opening Draft; what follows it stays here.
  defp sort_thread(thread, drafts, _on_forge) do
    [opening | _] = thread.comments

    if Drafts.draft?(opening) and opening.author == :human and not thread.outdated,
      do: {:kept, {thread, [opening]}},
      else: {:discarded, {thread, drafts}}
  end

  @doc """
  The review of `kept` Drafts with `verdict` and the human's `summary`. Drafts on the Review
  as a whole join the summary in its body.
  """
  @spec review(Review.verdict(), String.t(), [Plan.entry()]) :: Review.t()
  def review(verdict, summary, kept) do
    initial = %Review{verdict: verdict}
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
          anchor: anchor(thread),
          body: text,
          suggestion: Enum.find_value(drafts, & &1.suggestion)
        }

        {[comment | comments], replies, notes}
    end
  end

  defp anchor(thread), do: Drafts.anchor(thread)

  @doc "Whether `review` says anything: only an approval may go out with nothing."
  @spec empty?(Review.t()) :: boolean()
  def empty?(%Review{body: "", comments: [], replies: []}), do: true
  def empty?(%Review{}), do: false
end
