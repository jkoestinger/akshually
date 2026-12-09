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
  alias Akshually.Reviewing.SessionBase

  resources do
    resource Session do
      define :open_session, action: :open
      define :request_again, action: :request_again

      define :current_session,
        action: :current,
        args: [:repo, :branch],
        get?: true,
        not_found_error?: false

      define :get_session, action: :get, args: [:id], get?: true
      define :list_sessions, action: :listed
      define :approve, action: :approve
      define :abandon, action: :abandon
      define :acknowledge, action: :acknowledge
    end

    resource Review

    resource SessionBase do
      define :record_session_base, action: :record, args: [:repo, :branch, :tree]

      define :get_session_base,
        action: :for_branch,
        args: [:repo, :branch],
        get?: true,
        not_found_error?: false

      define :discard_session_base, action: :destroy
    end
  end

  @typedoc "How a Session ended, as the agent's `review` call receives it."
  @type outcome :: :approved | :abandoned

  @doc """
  The Session for the agent's `review` call in `cwd`: the current one for the repository's
  branch, or a new one when there is none.

  The current one is a Session that is open, or that ended and whose outcome the agent has
  not acknowledged yet, so an outcome is never lost. Blocks on `git`. Errors when `cwd` is
  not in a git repository.

  Options say which local work is reviewed (see `Akshually.Changeset`): `:base`, `:range`
  and `:untracked`, which the Session keeps for as long as it is open. A call that attaches
  to an open Session replaces them with its own. Options that can't be used (a ref that
  doesn't exist, a base together with a range) are an error, and no Session is opened. So is
  a config file that can't be used, since the Session could never show its Changeset.

  `:claim` is a function called with an open Session before a call that attaches to it
  replaces its options; when it answers an error, that is the result and the Session is left
  as it was. The socket uses it to refuse a second waiting call.
  """
  @spec request_review(Path.t(), keyword()) ::
          {:ok, Session.t()} | {:error, term()}
  def request_review(cwd, opts \\ []) do
    options = %{base_ref: opts[:base], range: opts[:range], untracked: opts[:untracked]}

    with {:ok, repo} <- Git.toplevel(cwd),
         {:ok, branch} <- Git.branch(repo),
         :ok <- Changeset.validate(repo, Keyword.take(opts, [:base, :range])),
         {:ok, _settings} <- settings() do
      case current_session(repo, branch) do
        {:ok, nil} -> open_session(Map.merge(options, %{repo: repo, branch: branch}))
        {:ok, %Session{ending: nil} = session} -> attach(session, options, opts[:claim])
        {:ok, session} -> {:ok, session}
        {:error, error} -> {:error, error}
      end
    end
  end

  defp attach(session, options, nil), do: request_again(session, options)

  defp attach(session, options, claim) do
    with :ok <- claim.(session), do: request_again(session, options)
  end

  @doc """
  The agent's `start`: snapshots the working tree of the repository containing `cwd` as the
  Session base of its branch, so the Review that follows shows only the changes made after
  it. It is kept until the Session on that branch ends and the agent has its outcome.
  Blocks on `git`.
  """
  @spec start(Path.t()) :: :ok | {:error, String.t() | Exception.t()}
  def start(cwd) do
    with {:ok, repo} <- Git.toplevel(cwd),
         {:ok, branch} <- Git.branch(repo),
         {:ok, tree} <- Changeset.snapshot(repo),
         {:ok, _base} <- record_session_base(repo, branch, tree) do
      :ok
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
  work as it changes. It is made of what the agent's latest `review` call asked for, and
  of untracked files as the human's `untracked` setting says when the call didn't. Blocks
  on `git`.
  """
  @spec changeset(Session.t()) :: {:ok, Changeset.t()} | {:error, String.t()}
  def changeset(%Session{repo: repo} = session) do
    with {:ok, settings} <- settings(),
         {:ok, base} <- get_session_base(repo, session.branch),
         [review | _] <- reviews(session) do
      Changeset.local(repo,
        base: review.base_ref,
        range: review.range,
        untracked: if(is_nil(review.untracked), do: settings.untracked, else: review.untracked),
        since: base && base.tree
      )
    end
  end

  defp settings do
    case Akshually.Config.load_settings() do
      {:ok, settings} -> {:ok, settings}
      {:error, error} -> {:error, message(error)}
    end
  end

  # An Ash error wraps the one message the settings gave; the wrapper's own text is noise.
  defp message(%{errors: [first | _]}), do: Exception.message(first)
  defp message(error), do: Exception.message(error)
end
