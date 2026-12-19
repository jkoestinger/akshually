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

  alias Akshually.Git
  alias Akshually.Highlight
  alias Akshually.Markdown

  defmodule FileDiff do
    @moduledoc "One file of a Changeset, with its diff as lines."

    @type line :: %{
            kind: :hunk | :context | :added | :removed | :note,
            text: String.t(),
            old: pos_integer() | nil,
            new: pos_integer() | nil
          }

    @type t :: %__MODULE__{
            path: String.t(),
            status: :added | :deleted | :modified,
            binary?: boolean(),
            generated?: boolean(),
            lines: [line()]
          }

    defstruct path: nil, status: :modified, binary?: false, generated?: false, lines: []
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
          {:ok, %{file | lines: Enum.map(file.lines, &colour_line(&1, old, new))}}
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

  # The whole text of `path` on a side: from the Forge for a Forge's Changeset, else from git
  # at the revision the side was made from.
  defp text(%{read: read}, side, path) when is_function(read, 2) do
    case read.(side, path) do
      {:error, message} -> {:error, message}
      text -> {:ok, text}
    end
  end

  defp text(changeset, side, path),
    do: side(changeset, if(side == :old, do: changeset.base, else: changeset.tree), path)

  # A file missing from a side (added, deleted) has no text there.
  defp side(%{repo: repo}, rev, path) do
    case Git.run(repo, ["show", "#{rev}:#{path}"]) do
      {:ok, text} -> {:ok, text}
      {:error, _missing} -> {:ok, ""}
    end
  end

  defp escape(text), do: text |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()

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
  @type row :: {:full, FileDiff.line()} | {FileDiff.line() | nil, FileDiff.line() | nil}

  @doc """
  The lines of a file as rows of the side-by-side layout. A context line is on both sides; a run
  of removed lines sits across from the run of added lines that follows it, in order, and the
  shorter run leaves its side empty. Hunk headers and notes span both sides.
  """
  @spec side_by_side([FileDiff.line()]) :: [row()]
  def side_by_side(lines), do: rows(lines, [], [], [])

  # `removed` and `added` are the runs seen so far, newest first; `acc` is the rows, newest first.
  defp rows([], removed, added, acc), do: Enum.reverse(flush(removed, added, acc))

  defp rows([%{kind: :removed} = line | rest], removed, [], acc),
    do: rows(rest, [line | removed], [], acc)

  defp rows([%{kind: :removed} = line | rest], removed, added, acc),
    do: rows(rest, [line], [], flush(removed, added, acc))

  defp rows([%{kind: :added} = line | rest], removed, added, acc),
    do: rows(rest, removed, [line | added], acc)

  defp rows([%{kind: :context} = line | rest], removed, added, acc),
    do: rows(rest, [], [], [{line, line} | flush(removed, added, acc)])

  defp rows([line | rest], removed, added, acc),
    do: rows(rest, [], [], [{:full, line} | flush(removed, added, acc)])

  # A removed line after an added one starts a new run.
  defp flush(removed, added, acc) do
    removed = Enum.reverse(removed)
    added = Enum.reverse(added)
    pairs = zip_pad(removed, added)
    Enum.reverse(pairs, acc)
  end

  defp zip_pad([], []), do: []
  defp zip_pad([left | lefts], []), do: [{left, nil} | zip_pad(lefts, [])]
  defp zip_pad([], [right | rights]), do: [{nil, right} | zip_pad([], rights)]
  defp zip_pad([left | lefts], [right | rights]), do: [{left, right} | zip_pad(lefts, rights)]

  @doc "Parses the output of `git diff --no-renames` into a Changeset."
  @spec parse(String.t()) :: t()
  def parse(diff) do
    files =
      diff
      |> String.split(~r/^diff --git /m)
      # What comes before the first file is not one: a warning git printed, or nothing.
      |> tl()
      |> Enum.map(&parse_file(String.split(&1, "\n")))

    %__MODULE__{files: files}
  end

  # There are no renames, so both sides name the same path: the header is `a/<path> b/<path>`,
  # and the path is half of what is left less the ` b/`.
  defp header_path("a/" <> rest), do: binary_part(rest, 0, div(byte_size(rest) - 3, 2))

  # Git quotes a name that holds a quote, a tab, a newline or a backslash, C style:
  # `"a/<path>" "b/<path>"`.
  defp header_path("\"a/" <> rest) do
    [quoted | _second_name] = :binary.split(rest, "\" \"b/")
    unquote_c(quoted, <<>>)
  end

  defp unquote_c(<<"\\", digits::binary-size(3), rest::binary>>, acc)
       when digits >= "000" and digits <= "377",
       do: unquote_c(rest, acc <> <<String.to_integer(digits, 8)>>)

  defp unquote_c(<<"\\", escaped, rest::binary>>, acc),
    do: unquote_c(rest, acc <> <<escape_char(escaped)>>)

  defp unquote_c(<<char, rest::binary>>, acc), do: unquote_c(rest, acc <> <<char>>)
  defp unquote_c(<<>>, acc), do: acc

  defp escape_char(?t), do: ?\t
  defp escape_char(?n), do: ?\n
  defp escape_char(?r), do: ?\r
  defp escape_char(?a), do: 7
  defp escape_char(?b), do: 8
  defp escape_char(?f), do: 12
  defp escape_char(?v), do: 11
  defp escape_char(other), do: other

  defp parse_file([header_line | lines]) do
    path = header_path(header_line)

    {header, body} =
      Enum.split_while(lines, &(not String.starts_with?(&1, ["@@", "Binary files"])))

    status =
      cond do
        Enum.any?(header, &String.starts_with?(&1, "new file mode")) -> :added
        Enum.any?(header, &String.starts_with?(&1, "deleted file mode")) -> :deleted
        true -> :modified
      end

    binary? = match?(["Binary files" <> _ | _], body)

    %FileDiff{
      path: path,
      status: status,
      binary?: binary?,
      lines: if(binary?, do: [], else: hunks(body))
    }
  end

  @doc """
  The lines of a unified diff of one file that has no header, as a Forge gives it: hunks
  from their `@@` lines on.
  """
  @spec parse_patch(String.t()) :: [FileDiff.line()]
  def parse_patch(patch), do: patch |> String.split("\n") |> hunks()

  defp hunks(lines) do
    {parsed, _position} = Enum.flat_map_reduce(lines, {nil, nil}, &hunk_line/2)
    parsed
  end

  defp hunk_line("@@ " <> _ = header, _position), do: {[line(:hunk, header)], hunk_start(header)}
  defp hunk_line("\\" <> _ = note, position), do: {[line(:note, note)], position}

  defp hunk_line("+" <> text, {old, new}) when is_integer(new),
    do: {[line(:added, text, nil, new)], {old, new + 1}}

  defp hunk_line("-" <> text, {old, new}) when is_integer(old),
    do: {[line(:removed, text, old, nil)], {old + 1, new}}

  defp hunk_line(" " <> text, {old, new}) when is_integer(old),
    do: {[line(:context, text, old, new)], {old + 1, new + 1}}

  # The empty string after the diff's last newline.
  defp hunk_line(_other, position), do: {[], position}

  defp line(kind, text, old \\ nil, new \\ nil), do: %{kind: kind, text: text, old: old, new: new}

  # `@@ -3,4 +5,6 @@ context` starts the old side at 3 and the new side at 5.
  defp hunk_start(header) do
    [_, old, new] = Regex.run(~r/^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@/, header)
    {String.to_integer(old), String.to_integer(new)}
  end
end
