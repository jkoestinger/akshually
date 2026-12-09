defmodule Akshually.Forge.RemoteThread do
  @moduledoc """
  A Thread already on the Forge, from anyone, in Forge-neutral terms.

  It carries the placement fields the Window's diff already uses for Threads (`kind`,
  `path`, `side`, `end_line`), so it is drawn where a Thread of the Session would be. For an
  `outdated` Thread the lines are those it was written on, which the Changeset may no
  longer have, and `diff_hunk` is the code it was written against.
  """

  defmodule Comment do
    @moduledoc "A Comment in a Thread on the Forge: who wrote it and its markdown."

    @type t :: %__MODULE__{author: String.t(), body: String.t()}
    defstruct [:author, :body]
  end

  @type t :: %__MODULE__{
          id: String.t(),
          kind: :lines | :file,
          path: String.t(),
          side: :old | :new | nil,
          start_line: pos_integer() | nil,
          end_line: pos_integer() | nil,
          outdated: boolean(),
          resolved_by: String.t() | nil,
          diff_hunk: String.t(),
          comments: [Comment.t()],
          drafts: [Akshually.Reviewing.Comment.t()],
          replying?: boolean(),
          repliable?: boolean(),
          resolution: :resolve | :reopen | nil
        }

  defstruct [
    :id,
    :kind,
    :path,
    :side,
    :start_line,
    :end_line,
    :resolved_by,
    outdated: false,
    diff_hunk: "",
    comments: [],
    # What the Window adds to show the human's side of it: their reply Drafts in it (Comments
    # of the Session), whether a reply is being written, and whether it takes replies.
    drafts: [],
    replying?: false,
    repliable?: false,
    # What the human asked Publish to do to its Resolved state on the Forge, if anything.
    resolution: nil
  ]
end
