defmodule Akshually.Git do
  @moduledoc """
  A thin wrapper over the `git` command line, so Akshually gives the same answers as the
  user's git (worktrees, ignores, attributes) without linking a git library.

  Arguments are always passed as a list and never through a shell.
  """

  use Boundary, top_level?: true, deps: [], exports: []

  @type result :: {:ok, String.t()} | {:error, String.t()}

  @doc """
  Runs `git args` in `dir` and returns its standard output, or the message git gave.

  Options: `:env`, a list of `{name, value}` pairs for git's environment.
  """
  @spec run(Path.t(), [String.t()], keyword()) :: result()
  def run(dir, args, opts \\ []) do
    # Quoting of unusual file names would make the paths of a Changeset unreadable. Standard
    # error is merged into the output (for the message of a failure), so a warning git prints
    # while it succeeds would be read as an answer: the ambiguous-ref one is turned off.
    full = ["-c", "core.quotepath=off", "-c", "core.warnAmbiguousRefs=false", "--no-pager" | args]

    case System.cmd("git", full,
           cd: dir,
           env: Keyword.get(opts, :env, []),
           stderr_to_stdout: true
         ) do
      {out, 0} -> {:ok, out}
      {out, _status} -> {:error, String.trim(out)}
    end
  rescue
    error in [ErlangError, File.Error] ->
      {:error, "can't run git in #{dir}: #{Exception.message(error)}"}
  end

  @doc """
  The root of the working tree containing `dir`, or an error saying `dir` isn't in one.
  Each worktree is its own root.
  """
  @spec toplevel(Path.t()) :: result()
  def toplevel(dir) do
    case run(dir, ["rev-parse", "--show-toplevel"]) do
      {:ok, out} -> {:ok, String.trim(out)}
      {:error, _} -> {:error, "can't review #{dir}: not a git repository"}
    end
  end

  @doc "The checked-out branch, or `HEAD@<sha>` when HEAD is detached."
  @spec branch(Path.t()) :: result()
  def branch(repo) do
    case answer(repo, ["symbolic-ref", "--short", "-q", "HEAD"]) do
      nil ->
        with {:ok, sha} <- run(repo, ["rev-parse", "--short", "HEAD"]),
             do: {:ok, "HEAD@" <> String.trim(sha)}

      branch ->
        {:ok, branch}
    end
  end

  @doc """
  The repository's default branch: `origin/HEAD` when known, else `init.defaultBranch`,
  `main` or `master`, whichever exists first. `nil` when there is none of those.
  """
  @spec default_branch(Path.t()) :: String.t() | nil
  def default_branch(repo) do
    answer(repo, ["symbolic-ref", "--short", "-q", "refs/remotes/origin/HEAD"]) ||
      local_default_branch(repo)
  end

  defp local_default_branch(repo) do
    candidates =
      Enum.reject([answer(repo, ["config", "init.defaultBranch"]), "main", "master"], &is_nil/1)

    Enum.find(candidates, &answer(repo, ["rev-parse", "--verify", "-q", "refs/heads/#{&1}"]))
  end

  @doc "The commit where HEAD forked from `other`."
  @spec merge_base(Path.t(), String.t()) :: result()
  def merge_base(repo, other) do
    with {:ok, out} <- run(repo, ["merge-base", "--end-of-options", "HEAD", other]),
         do: {:ok, String.trim(out)}
  end

  @doc "The commit where `a` and `b` forked."
  @spec merge_base(Path.t(), String.t(), String.t()) :: result()
  def merge_base(repo, a, b) do
    with {:ok, out} <- run(repo, ["merge-base", "--end-of-options", a, b]),
         do: {:ok, String.trim(out)}
  end

  @doc """
  The id `rev` names, which must exist. A `rev` that looks like an option is a revision
  that doesn't exist, not an option for git.
  """
  @spec rev_parse(Path.t(), String.t()) :: result()
  def rev_parse(repo, rev) do
    with {:ok, out} <- run(repo, ["rev-parse", "--verify", "--end-of-options", rev]),
         do: {:ok, String.trim(out)}
  end

  @doc "The untracked files that aren't ignored, relative to the repository's root."
  @spec untracked(Path.t()) :: {:ok, [String.t()]} | {:error, String.t()}
  def untracked(repo) do
    with {:ok, out} <-
           run(repo, ["ls-files", "--others", "--exclude-standard", "-z", "--full-name", ":/"]),
         do: {:ok, String.split(out, <<0>>, trim: true)}
  end

  @doc "The commit HEAD points at."
  @spec head(Path.t()) :: result()
  def head(repo) do
    with {:ok, out} <- run(repo, ["rev-parse", "HEAD"]), do: {:ok, String.trim(out)}
  end

  @doc """
  Writes the working tree to the object database as a tree and returns its id, without
  touching the repository's own index: tracked files as they are on disk (staged or not),
  plus untracked, non-ignored files.
  """
  @spec working_tree(Path.t()) :: result()
  def working_tree(repo) do
    scratch =
      Path.join(System.tmp_dir!(), "akshually-index-#{System.unique_integer([:positive])}")

    File.mkdir_p!(scratch)
    index = Path.join(scratch, "index")
    env = [{"GIT_INDEX_FILE", index}]

    try do
      with {:ok, real} <-
             run(repo, ["rev-parse", "--path-format=absolute", "--git-path", "index"]),
           :ok <- copy_index(String.trim(real), index),
           {:ok, _} <- run(repo, ["add", "--all", "--", ":/"], env: env),
           {:ok, tree} <- run(repo, ["write-tree"], env: env) do
        {:ok, String.trim(tree)}
      end
    after
      File.rm_rf(scratch)
    end
  end

  # Starts from a copy of the real index, so git reuses its cached stats instead of hashing
  # every file, and what is staged carries over. The copy keeps the original's mtime: git
  # trusts a cached entry only when it is older than the index file (racy git), and a
  # fresh mtime would make it miss a same-size edit made in the same second.
  defp copy_index(real, copy) do
    case File.stat(real, time: :posix) do
      {:ok, %File.Stat{mtime: mtime}} ->
        with :ok <- File.cp(real, copy), do: File.touch(copy, mtime)

      {:error, :enoent} ->
        :ok

      {:error, reason} ->
        {:error, "can't read the git index #{real}: #{:file.format_error(reason)}"}
    end
  end

  # The trimmed output of a command whose failure just means "no".
  defp answer(repo, args) do
    with {:ok, out} <- run(repo, args), trimmed when trimmed != "" <- String.trim(out) do
      trimmed
    else
      _ -> nil
    end
  end
end
