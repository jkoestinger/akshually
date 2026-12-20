defmodule Akshually.Changeset do
  @moduledoc """
  The Changeset of a repository's local work: what the Review shows.

  It is this branch against its merge-base with the default branch, plus uncommitted
  changes (staged or not) and untracked, non-ignored files. It is computed by shelling out
  to git each time it is asked for and never stored (see `CODING_STANDARDS.md`).
  """

  use Boundary,
    top_level?: true,
    deps: [
      Akshually.Git,
      Akshually.Highlight,
      Akshually.Markdown
    ],
    exports: [FileDiff]

  alias Akshually.Changeset.Diff
  alias Akshually.Changeset.Expand
  alias Akshually.Git
  alias Akshually.Highlight
  alias Akshually.Markdown

  defmodule FileDiff do
    @moduledoc "One file of a Changeset, with its diff as lines."

    @type line :: %{
            kind: :hunk | :context | :added | :removed | :note | :expand,
            text: String.t(),
            old: pos_integer() | nil,
            new: pos_integer() | nil
          }

    @type source_lines :: %{
            old_count: non_neg_integer(),
            new: tuple()
          }

    @type t :: %__MODULE__{
            path: String.t(),
            status: :added | :deleted | :modified,
            binary?: boolean(),
            generated?: boolean(),
            lines: [line()],
            source_lines: source_lines() | nil
          }

    defstruct path: nil,
              status: :modified,
              binary?: false,
              generated?: false,
              lines: [],
              source_lines: nil
  end

  # `repo`, `base` and `tree` say where each side of a file's text can be read from in a
  # repository. A Forge's Changeset has no repository: its `read` function gives the whole
  # text of a file's side, fetching it from the Forge when asked, or `{:error, message}` when
  # the Forge can't give it.
  @type t :: %__MODULE__{
          files: [FileDiff.t()],
          repo: Path.t() | nil,
          base: String.t() | nil,
          tree: String.t() | nil,
          read: (:old | :new, String.t() -> String.t() | {:error, String.t()}) | nil
        }
  defstruct files: [], repo: nil, base: nil, tree: nil, read: nil

  @typedoc """
  Which local work makes up a Changeset.

  `:base` is a ref to show the changes since HEAD's merge-base with, in place of the
  default branch; `:range` is exactly a commit range, `<from>..<to>` or `<from>...<to>`
  (since their merge-base), which uncommitted work is not part of, and which excludes
  `:base`. `:untracked` says whether untracked, non-ignored files are included (default
  `true`). `:since` is a tree (see `snapshot/1`) to show the changes since instead, which a
  range ignores.
  """
  @type options :: [
          base: String.t() | nil,
          range: String.t() | nil,
          untracked: boolean(),
          since: String.t() | nil
        ]

  @typep source :: {:range, from :: String.t(), to :: String.t()} | {:branch, String.t()}

  @doc """
  The Changeset of the work in `repo`, which must be the root of a working tree: by default
  the branch against its merge-base with the default branch, plus uncommitted changes and
  untracked files; see `t:options/0` for the others.

  Blocks on `git`, so call it from a task, not from a process that must stay responsive.
  """
  @spec local(Path.t(), options()) :: {:ok, t()} | {:error, String.t()}
  def local(repo, opts \\ []) do
    with {:ok, source} <- source(repo, opts) do
      case source do
        {:range, from, to} -> diff(repo, from, to, [])
        {:branch, base} -> branch_diff(repo, base, opts)
      end
    end
  end

  @doc """
  Checks `opts` against `repo` without computing the Changeset: that a base or range exist
  and that the two aren't both given.
  """
  @spec validate(Path.t(), options()) :: :ok | {:error, String.t()}
  def validate(repo, opts) do
    with {:ok, _source} <- source(repo, opts), do: :ok
  end

  @doc """
  Snapshots the working tree of `repo`, untracked non-ignored files included, as a tree
  to compare later work with (the Session base). Returns the tree's id.
  """
  @spec snapshot(Path.t()) :: {:ok, String.t()} | {:error, String.t()}
  def snapshot(repo), do: Git.working_tree(repo)

  @doc "Whether `changeset` came from a Forge rather than a local repository."
  @spec forge?(t()) :: boolean()
  def forge?(%__MODULE__{read: read}), do: is_function(read, 2)

  @doc "The git tree id of `changeset`'s new side, or `nil` for a Forge's Changeset."
  @spec tree(t()) :: String.t() | nil
  def tree(%__MODULE__{tree: tree}), do: tree

  @doc """
  The whole text of one side of `file` in `changeset`: the Changeset's base for the old
  side, its tree for the new one, or what the Forge returns for a Forge's Changeset.
  Returns `{:error, {:no_side, message}}` when the file has no such side, or
  `{:error, message}` when reading it from the Forge fails.
  """
  @spec side_text(t(), FileDiff.t(), :old | :new) ::
          {:ok, String.t()} | {:error, {:no_side, String.t()} | String.t()}
  def side_text(_changeset, %FileDiff{status: :added, path: path}, :old),
    do: {:error, {:no_side, "#{path} has no old side"}}

  def side_text(_changeset, %FileDiff{status: :deleted, path: path}, :new),
    do: {:error, {:no_side, "#{path} has no new side"}}

  def side_text(%__MODULE__{} = changeset, %FileDiff{path: path}, side)
      when side in [:old, :new],
      do: read_side(changeset, side, path)

  @spec source(Path.t(), options()) :: {:ok, source()} | {:error, String.t()}
  defp source(repo, opts) do
    case {opts[:range], opts[:base]} do
      {nil, base} -> branch_source(repo, base)
      {range, nil} -> range_source(repo, range)
      {_range, _base} -> {:error, "give either a base or a commit range, not both"}
    end
  end

  @doc """
  The file of `path` with each of its lines carrying `:html`, safe markup coloured by the
  whole text of the side the line belongs to (the old text for a removed line, the new text
  for the rest), so a string or comment that starts above the lines shown is still coloured.

  Blocks on `git` and on the highlighter, so call it from a task.
  """
  @spec colour(t(), String.t()) :: {:ok, FileDiff.t()} | {:error, String.t()}
  def colour(%__MODULE__{} = changeset, path) do
    case Enum.find(changeset.files, &(&1.path == path)) do
      nil ->
        {:error, "there is no #{path} in the Changeset"}

      %FileDiff{binary?: true} = file ->
        {:ok, file}

      file ->
        with {:ok, old_text} <- text(changeset, :old, path),
             {:ok, new_text} <- text(changeset, :new, path) do
          old = path |> Highlight.lines(old_text) |> List.to_tuple()
          new = path |> Highlight.lines(new_text) |> List.to_tuple()

          source_lines = source_lines(file, old, new)

          {:ok,
           %{
             file
             | lines: Enum.map(file.lines, &colour_line(&1, old, new)),
               source_lines: source_lines
           }}
        end
    end
  end

  @doc """
  The Rendered view of the markdown file of `path`: the blocks of its text (the new version,
  or the old one for a deleted file) and its source lines. A block is `changed?` when one of
  its lines is an added line of the diff; an added file has no tint, being added whole.

  Blocks on `git`, so call it from a task.
  """
  @spec rendered(t(), String.t()) ::
          {:ok, %{blocks: [map()], lines: [String.t()], removed: non_neg_integer()}}
          | {:error, String.t()}
  def rendered(%__MODULE__{} = changeset, path) do
    case Enum.find(changeset.files, &(&1.path == path)) do
      nil ->
        {:error, "there is no #{path} in the Changeset"}

      file ->
        side = if(file.status == :deleted, do: :old, else: :new)
        with {:ok, text} <- text(changeset, side, path), do: {:ok, render(file, text)}
    end
  end

  defp render(file, text) do
    added = for %{kind: :added, new: n} <- file.lines, into: MapSet.new(), do: n
    tint? = file.status == :modified

    blocks =
      for block <- Markdown.blocks(text) do
        changed? = tint? and Enum.any?(block.first..block.last//1, &MapSet.member?(added, &1))
        Map.put(block, :changed?, changed?)
      end

    %{
      blocks: blocks,
      lines: String.split(text, "\n"),
      removed: Enum.count(file.lines, &(&1.kind == :removed))
    }
  end

  defp colour_line(%{kind: :removed, old: n} = line, old, _new), do: put_html(line, old, n)
  defp colour_line(%{new: n} = line, _old, new) when is_integer(n), do: put_html(line, new, n)
  defp colour_line(line, _old, _new), do: Map.put(line, :html, escape(line.text))

  # A side shorter than the diff says (a textconv or a changed file) shows the line plain.
  defp put_html(line, side, n) when n >= 1 and n <= tuple_size(side),
    do: Map.put(line, :html, elem(side, n - 1))

  defp put_html(line, _side, _n), do: Map.put(line, :html, escape(line.text))

  # The whole text of `path` on a side for highlighting/rendering: a Forge error propagates,
  # whereas a file missing from a side in git (added, deleted) has no text there.
  defp text(%__MODULE__{} = changeset, side, path) do
    case read_side(changeset, side, path) do
      {:ok, text} -> {:ok, text}
      {:error, {:no_side, _message}} -> {:ok, ""}
      {:error, message} -> {:error, message}
    end
  end

  defp read_side(%__MODULE__{read: read}, side, path) when is_function(read, 2) do
    case read.(side, path) do
      {:error, message} -> {:error, message}
      text -> {:ok, text}
    end
  end

  defp read_side(%__MODULE__{repo: repo, base: base, tree: tree}, side, path) do
    rev = if side == :old, do: base, else: tree

    case Git.run(repo, ["show", "#{rev}:#{path}"]) do
      {:ok, text} -> {:ok, text}
      {:error, message} -> {:error, {:no_side, message}}
    end
  end

  defp escape(text), do: text |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()

  defp source_lines(%FileDiff{status: :modified}, old, new),
    do: %{old_count: tuple_size(old), new: new}

  defp source_lines(_file, _old, _new), do: nil

  # With no default branch to fork from, the work is whatever differs from HEAD.
  defp branch_source(repo, base) do
    case base || Git.default_branch(repo) do
      nil -> with {:ok, head} <- Git.head(repo), do: {:ok, {:branch, head}}
      ref -> with {:ok, fork} <- Git.merge_base(repo, ref), do: {:ok, {:branch, fork}}
    end
  end

  # An empty side of the range is HEAD.
  defp range_source(repo, range) do
    case {String.split(range, "...", parts: 2), String.split(range, "..", parts: 2)} do
      {[from, to], _two} ->
        with {:ok, fork} <- Git.merge_base(repo, or_head(from), or_head(to)),
             {:ok, tree} <- Git.rev_parse(repo, or_head(to) <> "^{tree}"),
             do: {:ok, {:range, fork, tree}}

      {_one, [from, to]} ->
        with {:ok, commit} <- Git.rev_parse(repo, or_head(from) <> "^{commit}"),
             {:ok, tree} <- Git.rev_parse(repo, or_head(to) <> "^{tree}"),
             do: {:ok, {:range, commit, tree}}

      _no_dots ->
        {:error, "`#{range}` is not a commit range: write `<from>..<to>` or `<from>...<to>`"}
    end
  end

  defp or_head(""), do: "HEAD"
  defp or_head(rev), do: rev

  # Untracked files are always in the tree, as in a Session base, and left out of the files
  # when excluded: otherwise the ones that were there at `start` would show as deleted.
  defp branch_diff(repo, base, opts) do
    with {:ok, tree} <- Git.working_tree(repo),
         {:ok, excluded} <- excluded(repo, Keyword.get(opts, :untracked, true)) do
      diff(repo, opts[:since] || base, tree, excluded)
    end
  end

  defp excluded(_repo, true), do: {:ok, []}
  defp excluded(repo, false), do: Git.untracked(repo)

  defp diff(repo, from, to, excluded) do
    with {:ok, diff} <-
           Git.run(repo, ["diff", "--no-color", "--no-ext-diff", "--no-renames", from, to]) do
      changeset = parse(diff)
      files = Enum.reject(changeset.files, &(&1.path in excluded))
      # `from` and `to` are where each side of a file's text is read from, to colour it.
      {:ok, mark_generated(%{changeset | files: files, repo: repo, base: from, tree: to})}
    end
  end

  # File names that are generated: lock files.
  @generated_names ~w(Cargo.lock package-lock.json npm-shrinkwrap.json yarn.lock pnpm-lock.yaml
    bun.lockb Gemfile.lock composer.lock poetry.lock uv.lock Pipfile.lock go.sum flake.lock
    mix.lock pubspec.lock Package.resolved)

  # Generators put their `@generated` marker in a header comment.
  @marker_lines 5

  @doc """
  Sets `generated?` on each file of `changeset`: a file `.gitattributes` marks
  `linguist-generated` (or, unset, says is not), else a lock file by its name, else one with
  `@generated` in its first lines (as far as the diff shows them). A Changeset without a
  repository has no attributes to ask.
  """
  @spec mark_generated(t()) :: t()
  def mark_generated(%__MODULE__{} = changeset) do
    attributes = generated_attributes(changeset)

    files =
      for file <- changeset.files do
        generated? =
          Map.get_lazy(attributes, file.path, fn -> generated_by_content?(changeset, file) end)

        %{file | generated?: generated?}
      end

    %{changeset | files: files}
  end

  @doc """
  What `path` is in `changeset`, to tell later whether the file changed: the id of its new
  side in git, the same in every view of a repository's Changeset, or, with no repository, a
  hash of its lines in the diff.
  """
  @spec fingerprint(t(), String.t()) :: String.t()
  def fingerprint(%__MODULE__{repo: nil} = changeset, path) do
    lines = for file <- changeset.files, file.path == path, line <- file.lines, do: line
    :sha256 |> :crypto.hash(:erlang.term_to_binary(lines)) |> Base.encode16(case: :lower)
  end

  def fingerprint(%__MODULE__{repo: repo, tree: tree}, path) do
    case Git.run(repo, ["rev-parse", "--verify", "--quiet", "#{tree}:#{path}"]) do
      {:ok, id} -> String.trim(id)
      {:error, _missing} -> "gone"
    end
  end

  defp generated_by_content?(_changeset, %FileDiff{binary?: true}), do: false

  defp generated_by_content?(changeset, file) do
    Path.basename(file.path) in @generated_names or
      Enum.any?(head(changeset, file), &String.contains?(&1, "@generated"))
  end

  # The first lines of the file, as the diff shows them when it starts at the top, else as
  # the file has them: a change far down a file still leaves its header where it was. A
  # Forge's file is not fetched for this.
  defp head(changeset, file) do
    side = if file.status == :deleted, do: :old, else: :new

    in_diff =
      for line <- file.lines,
          number = Map.get(line, side),
          is_integer(number) and number <= @marker_lines,
          do: {number, line.text}

    if Enum.any?(in_diff, &(elem(&1, 0) == 1)) or changeset.repo == nil do
      Enum.map(in_diff, &elem(&1, 1))
    else
      case text(changeset, side, file.path) do
        {:ok, text} ->
          text |> String.split("\n", parts: @marker_lines + 1) |> Enum.take(@marker_lines)

        {:error, _message} ->
          Enum.map(in_diff, &elem(&1, 1))
      end
    end
  end

  # `%{path => true | false}` for the files whose `linguist-generated` attribute is set or unset.
  defp generated_attributes(%{repo: nil}), do: %{}

  defp generated_attributes(%{repo: repo, files: files}) do
    files
    |> Enum.map(& &1.path)
    |> Enum.chunk_every(200)
    |> Enum.flat_map(fn paths ->
      case Git.run(repo, ["check-attr", "-z", "linguist-generated", "--" | paths]) do
        {:ok, out} -> out |> String.split("\0", trim: true) |> Enum.chunk_every(3)
        {:error, _message} -> []
      end
    end)
    |> Enum.reduce(%{}, fn
      [path, _attribute, value], acc when value in ["set", "true"] -> Map.put(acc, path, true)
      [path, _attribute, value], acc when value in ["unset", "false"] -> Map.put(acc, path, false)
      _unspecified, acc -> acc
    end)
  end

  @typedoc "A row of the side-by-side layout: a line across both sides, or the old line and the new."
  @type row :: Diff.row()

  @typedoc "Start lines and line counts of one unified diff hunk header."
  @type hunk_header :: Diff.hunk_header()

  @typedoc "Identifier of an expandable gap in a coloured file."
  @type gap_id :: Expand.gap_id()

  @typedoc "An expandable run of unchanged lines outside a file's diff hunks."
  @type gap :: Expand.gap()

  @typedoc "Per-file expansion state, keyed by `t:gap_id/0`."
  @type expansions :: Expand.expansions()

  @doc "The number of hidden lines revealed per expansion click."
  @spec expand_chunk() :: pos_integer()
  defdelegate expand_chunk(), to: Expand

  @doc """
  Computes the expandable hidden-line gaps of a coloured `file`, keyed by `t:gap_id/0`.
  """
  @spec gaps(FileDiff.t()) :: %{optional(gap_id()) => gap()}
  defdelegate gaps(file), to: Expand

  @doc """
  Advances `expansions` for `gap_id` in `direction` (`:up` or `:down`) by up to one chunk
  (or all remaining lines when a chunk or fewer remain).
  """
  @spec expand_gap(FileDiff.t(), expansions(), gap_id(), :up | :down) :: expansions()
  defdelegate expand_gap(file, expansions, gap_id, direction), to: Expand

  @doc """
  Materialises `expansions` into `lines`, annotating expandable `@@` hunk headers, removing
  fully expanded ones, and appending a trailing footer line when hidden lines remain after
  the last hunk.
  """
  @spec expand_lines(FileDiff.t(), [map()], expansions()) :: [map()]
  defdelegate expand_lines(file, lines, expansions), to: Expand

  @doc """
  The lines of a file as rows of the side-by-side layout. A context line is on both sides; a run
  of removed lines sits across from the run of added lines that follows it, in order, and the
  shorter run leaves its side empty. Hunk headers and notes span both sides.
  """
  @spec side_by_side([FileDiff.line()]) :: [row()]
  defdelegate side_by_side(lines), to: Diff

  @doc "Parses the output of `git diff --no-renames` into a Changeset."
  @spec parse(String.t()) :: t()
  def parse(diff), do: %__MODULE__{files: Diff.parse_files(diff)}

  @doc """
  The lines of a unified diff of one file that has no header, as a Forge gives it: hunks
  from their `@@` lines on.
  """
  @spec parse_patch(String.t()) :: [FileDiff.line()]
  defdelegate parse_patch(patch), to: Diff

  @doc """
  Parses a unified diff hunk header (`@@ -old,count +new,count @@`), returning its old and new
  start lines and counts. Omitted counts default to `1`; explicit `0` counts are preserved.
  """
  @spec hunk_header(String.t()) :: {:ok, hunk_header()} | :error
  defdelegate hunk_header(header), to: Diff
end
