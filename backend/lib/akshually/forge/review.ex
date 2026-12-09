defmodule Akshually.Forge.Review do
  @moduledoc """
  A finished Review as the Forge receives it at Publish, in Forge-neutral terms: the Verdict,
  the human's summary with any Drafts on the Review as a whole, one Comment per new Thread
  and one reply per Thread already on the Forge. Each adapter maps it to its Forge's own.
  """

  defmodule Comment do
    @moduledoc """
    A new Thread's opening Comment in a Review: its Anchor (`%{kind: :lines, path:, side:,
    start:, end:}` or `%{kind: :file, path:}`), markdown, and code that replaces the anchored
    lines (new side only), which the adapter writes as the Forge's own suggestion.
    """

    @type t :: %__MODULE__{
            anchor: map(),
            body: String.t(),
            suggestion: String.t() | nil
          }
    defstruct [:anchor, :body, :suggestion]
  end

  defmodule Reply do
    @moduledoc "A reply in a Thread already on the Forge: its id (`RemoteThread.id`) and markdown."

    @type t :: %__MODULE__{thread: String.t(), body: String.t()}
    defstruct [:thread, :body]
  end

  @typedoc "How the human ends a Review of a Pull Request. Feedback is the Forge's \"Comment\"."
  @type verdict :: :approve | :request_changes | :feedback

  @type t :: %__MODULE__{
          verdict: verdict(),
          body: String.t(),
          comments: [Comment.t()],
          replies: [Reply.t()],
          resolve: [String.t()],
          reopen: [String.t()]
        }

  # `resolve` and `reopen` are ids of Threads already on the Forge to mark Resolved there, or
  # to reopen, beyond what the replies do.
  defstruct [:verdict, body: "", comments: [], replies: [], resolve: [], reopen: []]

  @doc "Every Verdict, in the order to offer them."
  @spec verdicts() :: [verdict()]
  def verdicts, do: [:approve, :request_changes, :feedback]

  @doc """
  `body` followed by a native suggestion of `code` for the commented lines: a code block whose
  info string is `info` (`suggestion` on GitHub), in a fence longer than any backtick run in
  `code`. Empty `code` suggests deleting the lines.
  """
  @spec with_suggestion(String.t(), String.t(), String.t()) :: String.t()
  def with_suggestion(body, info, code) do
    fence = fence_for(code)
    newline = if code == "" or String.ends_with?(code, "\n"), do: "", else: "\n"
    block = "#{fence}#{info}\n#{code}#{newline}#{fence}"
    if body == "", do: block, else: "#{body}\n\n#{block}"
  end

  # A fence of backticks longer than any run in `code` (at least three).
  defp fence_for(code) do
    longest =
      ~r/`+/
      |> Regex.scan(code)
      |> Enum.map(fn [run] -> String.length(run) end)
      |> Enum.max(fn -> 0 end)

    String.duplicate("`", max(3, longest + 1))
  end
end
