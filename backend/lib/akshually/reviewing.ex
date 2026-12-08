defmodule Akshually.Reviewing do
  @moduledoc """
  The Ash domain for reviewing: Sessions and their Reviews (Rounds, Threads and Comments
  come in later slices).

  Its code interface is the single entry point to the review logic. LiveView and the
  socket call it and never touch the repo or the database. State changes only through its
  actions, named after the glossary's verbs.
  """

  use Ash.Domain, otp_app: :akshually

  alias Akshually.Changeset
  alias Akshually.Git
  alias Akshually.Reviewing.Review
  alias Akshually.Reviewing.Session

  resources do
    resource Session do
      define :open_session, action: :open, args: [:repo, :branch]

      define :current_session,
        action: :current,
        args: [:repo, :branch],
        get?: true,
        not_found_error?: false

      define :get_session, action: :get, args: [:id], get?: true
      define :list_sessions, action: :listed
      define :approve, action: :approve
      define :acknowledge, action: :acknowledge
    end

    resource Review
  end

  @typedoc "How a Session ended, as the agent's `review` call receives it."
  @type outcome :: :approved

  @doc """
  The Session for the agent's `review` call in `cwd`: the current one for the repository's
  branch, or a new one when there is none.

  The current one is a Session that is open, or that ended and whose outcome the agent has
  not acknowledged yet, so an outcome is never lost. Blocks on `git`. Errors when `cwd` is
  not in a git repository.
  """
  @spec request_review(Path.t()) :: {:ok, Session.t()} | {:error, String.t() | Exception.t()}
  def request_review(cwd) do
    with {:ok, repo} <- Git.toplevel(cwd),
         {:ok, branch} <- Git.branch(repo) do
      case current_session(repo, branch) do
        {:ok, nil} -> open_session(repo, branch)
        {:ok, session} -> {:ok, session}
        {:error, error} -> {:error, error}
      end
    end
  end

  @doc "How `session` ended, or `nil` while it is open."
  @spec outcome(Session.t()) :: outcome() | nil
  def outcome(%Session{ending: ending}), do: ending

  @doc "The Reviews of `session`."
  @spec reviews(Session.t()) :: [Review.t()]
  def reviews(%Session{} = session), do: session |> Ash.load!(:reviews) |> Map.fetch!(:reviews)

  @doc """
  The Changeset of `session`, computed from git now: it is never stored, so it follows the
  work as it changes. Blocks on `git`.
  """
  @spec changeset(Session.t()) :: {:ok, Changeset.t()} | {:error, String.t()}
  def changeset(%Session{repo: repo}), do: Changeset.local(repo)
end
