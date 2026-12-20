# The backend with fixture data, for the reference screenshots (see README.md beside this file).
#
#     cd backend && MIX_ENV=test mix run --no-start ../design/screenshots/fixtures.exs
#
# It serves the Window on 127.0.0.1:4002 (the test env: fake Forge, throwaway state directory)
# and a control port on 4003 for `capture.mjs`:
#
#     GET /scenario/<name>   empties everything, builds the scenario, answers {"path": ...}
#     GET /act/<name>        something happens in the scenario built last (see Shots.Acts)

# The test env serves no pages (config/test.exs): here it does.
endpoint = Application.fetch_env!(:akshually, AkshuallyWeb.Endpoint)
Application.put_env(:akshually, AkshuallyWeb.Endpoint, Keyword.merge(endpoint, server: true, check_origin: false))
# The page looks at the disk and the Forge this often, so that a change is offered quickly.
Application.put_env(:akshually, :disk_check_ms, 300)
{:ok, _} = Application.ensure_all_started(:akshually)
{:ok, _} = Akshually.Forge.Fake.start_link([])

defmodule Shots.Forge do
  @moduledoc "The fake Forge, which can be made slow so that \"asking the Forge\" stays on screen."

  @behaviour Akshually.Forge

  alias Akshually.Forge.Fake

  def slow(slow?), do: Application.put_env(:akshually, :shots_slow_forge, slow?)

  defdelegate recognise(host, url), to: Fake
  defdelegate pull_request(host, pr), to: Fake
  defdelegate changeset(host, pr), to: Fake
  defdelegate viewer(host), to: Fake
  defdelegate publish(host, pr, review), to: Fake
  defdelegate update(host, pr, etag), to: Fake

  def fail_threads(fail?), do: Application.put_env(:akshually, :shots_fail_threads, fail?)

  def threads(host, pr) do
    if Application.get_env(:akshually, :shots_fail_threads, false),
      do: {:error, {:http, %Akshually.Forge.Host{host: "github.com"}, "closed"}},
      else: Fake.threads(host, pr)
  end

  def verdicts(host, pr, own?) do
    if Application.get_env(:akshually, :shots_slow_forge, false), do: Process.sleep(5_000)
    Fake.verdicts(host, pr, own?)
  end
end

Application.put_env(:akshually, :forges, %{github: Shots.Forge, gitlab: Shots.Forge})

defmodule Shots.Repo do
  @moduledoc "Throwaway git repositories under one root, with paths that read like real ones."

  @root Path.join(System.tmp_dir!(), "work")

  def root, do: @root

  def wipe!, do: File.rm_rf!(@root)

  def init!(name) do
    dir = Path.join(@root, name)
    File.rm_rf!(dir)
    File.mkdir_p!(dir)
    git!(dir, ~w(init -q -b main))
    git!(dir, ~w(config user.email dev@example.com))
    git!(dir, ~w(config user.name Dev))
    dir
  end

  def write!(repo, path, content) do
    full = Path.join(repo, path)
    File.mkdir_p!(Path.dirname(full))
    File.write!(full, content)
  end

  def rm!(repo, path), do: File.rm!(Path.join(repo, path))

  def commit!(repo, message) do
    git!(repo, ~w(add --all))
    git!(repo, ["commit", "-q", "-m", message])
  end

  def branch!(repo, name), do: git!(repo, ["checkout", "-q", "-b", name])

  def git!(repo, args) do
    {out, 0} = System.cmd("git", args, cd: repo, stderr_to_stdout: true)
    out
  end
end

defmodule Shots.Content do
  @moduledoc "The sample project: one code sample, one markdown sample, and the odd files."

  def retry_old do
    ~S'''
    defmodule Relay.Retry do
      @moduledoc """
      Runs a function again when it fails.
      """

      @max_attempts 3

      @type result :: {:ok, term()} | {:error, term()}

      @doc "Runs `fun` until it answers `{:ok, value}`, at most three times."
      @spec run((-> result())) :: result()
      def run(fun) do
        attempt(fun, 1)
      end

      defp attempt(fun, count) do
        case fun.() do
          {:ok, value} ->
            {:ok, value}

          {:error, reason} when count < @max_attempts ->
            Process.sleep(100)
            attempt(fun, count + 1)

          {:error, reason} ->
            {:error, reason}
        end
      end

      # Whether the failure is worth another attempt.
      defp transient?(:timeout), do: true
      defp transient?(:closed), do: true
      defp transient?(_reason), do: false

      def describe(count) do
        "gave up after #{count} attempts"
      end
    end
    '''
  end

  def retry_new do
    ~S'''
    defmodule Relay.Retry do
      @moduledoc """
      Runs a function again when it fails, waiting longer before each attempt.
      """

      alias Relay.Backoff

      @max_attempts 5

      @type result :: {:ok, term()} | {:error, term()}

      @doc "Runs `fun` until it answers `{:ok, value}`, at most `:attempts` times."
      @spec run((-> result()), keyword()) :: result()
      def run(fun, opts \\ []) do
        attempt(fun, 1, Keyword.get(opts, :attempts, @max_attempts))
      end

      defp attempt(fun, count, max) do
        case fun.() do
          {:ok, value} ->
            {:ok, value}

          {:error, reason} when count < max ->
            if transient?(reason), do: Process.sleep(Backoff.delay(count, base: 100, cap: 5_000, jitter: 0.2)), else: :ok
            attempt(fun, count + 1, max)

          {:error, reason} ->
            {:error, {reason, describe(count)}}
        end
      end

      # Whether the failure is worth another attempt.
      defp transient?(:timeout), do: true
      defp transient?(:closed), do: true
      defp transient?({:status, status}) when status in 500..599, do: true
      defp transient?(_reason), do: false

      def describe(count) do
        "gave up after #{count} attempts"
      end
    end
    '''
  end

  # What the agent makes of it after the first Round: `describe/1` is gone.
  def retry_newer do
    retry_new()
    |> String.replace(
      "\n  def describe(count) do\n    \"gave up after \#{count} attempts\"\n  end\n",
      ""
    )
    |> String.replace("{:error, {reason, describe(count)}}", "{:error, {reason, count}}")
  end

  def backoff do
    ~S'''
    defmodule Relay.Backoff do
      @moduledoc "How long to wait before an attempt: twice as long each time, up to a cap."

      @doc "The delay in milliseconds before attempt `count + 1`."
      @spec delay(pos_integer(), keyword()) :: non_neg_integer()
      def delay(count, opts) do
        base = Keyword.fetch!(opts, :base)
        cap = Keyword.get(opts, :cap, 30_000)
        jitter = Keyword.get(opts, :jitter, 0.0)

        raw = min(cap, base * Integer.pow(2, count - 1))
        round(raw * (1 + jitter * (:rand.uniform() - 0.5)))
      end
    end
    '''
  end

  def legacy do
    ~S'''
    defmodule Relay.Legacy do
      @moduledoc false

      def retry_forever(fun) do
        case fun.() do
          {:ok, value} -> value
          _error -> retry_forever(fun)
        end
      end
    end
    '''
  end

  def readme_old do
    ~S'''
    # Relay

    Relay sends webhooks and tries again when the receiver is down.

    ## Retries

    A delivery that fails is tried three times, 100 ms apart.

    - `timeout`: the receiver did not answer in time
    - `closed`: the receiver closed the connection

    Anything else is given up on at once.

    ## Configuration

    | Key | Default | Meaning |
    | --- | --- | --- |
    | `attempts` | 3 | How many times a delivery is tried |

    ```elixir
    Relay.Retry.run(fn -> deliver(hook) end)
    ```

    ## Legacy

    `Relay.Legacy.retry_forever/1` never gives up. Do not use it in new code.

    > Deliveries are not ordered: a retry can arrive after a newer event.

    See the [changelog](CHANGELOG.md) for what changed.
    '''
  end

  def readme_new do
    ~S'''
    # Relay

    Relay sends webhooks and tries again when the receiver is down.

    ## Retries

    A delivery that fails is tried up to five times. The wait doubles after each attempt, from 100 ms up to 5 s, with a little jitter so that deliveries don't come back all at once.

    - `timeout`: the receiver did not answer in time
    - `closed`: the receiver closed the connection
    - a `5xx` status: the receiver is having a bad moment

    Anything else is given up on at once.

    ## Configuration

    | Key | Default | Meaning |
    | --- | --- | --- |
    | `attempts` | 5 | How many times a delivery is tried |
    | `base` | 100 | The first wait, in milliseconds |
    | `cap` | 5000 | The longest wait, in milliseconds |

    ```elixir
    Relay.Retry.run(fn -> deliver(hook) end, attempts: 8)
    ```

    > Deliveries are not ordered: a retry can arrive after a newer event.

    See the [changelog](CHANGELOG.md) for what changed.
    '''
  end

  def lock(version) do
    ~s'''
    {
      "name": "relay-docs",
      "lockfileVersion": 3,
      "packages": {
        "node_modules/markdown-it": {
          "version": "#{version}",
          "resolved": "https://registry.npmjs.org/markdown-it/-/markdown-it-#{version}.tgz"
        }
      }
    }
    '''
  end

  def words(count), do: Enum.map_join(1..count, &"word-#{&1}\n")

  def png(seed), do: <<0x89, "PNG", 13, 10, 26, 10, 0, 0, 0, seed, 0, 255, 0, 1, 2, 3>>
end

defmodule Shots.Scenarios do
  @moduledoc "Each function builds one scenario from nothing and answers what the driver needs."

  alias Akshually.Changeset
  alias Akshually.Forge.Fake
  alias Akshually.Forge.RemoteThread
  alias Akshually.Reviewing
  alias Shots.Content
  alias Shots.Repo

  @pr_url "https://github.com/acme/relay/pull/482"

  @doc "The sample project on a branch, with every kind of file changed."
  def project!(name \\ "relay", opts \\ []) do
    repo = Repo.init!(name)
    Repo.write!(repo, "lib/relay/retry.ex", Content.retry_old())
    Repo.write!(repo, "lib/relay/legacy.ex", Content.legacy())
    Repo.write!(repo, "README.md", Content.readme_old())
    Repo.write!(repo, "docs/package-lock.json", Content.lock("14.0.0"))
    Repo.write!(repo, "docs/logo.png", Content.png(1))
    Repo.commit!(repo, "Relay")
    Repo.branch!(repo, Keyword.get(opts, :branch, "retry-backoff"))

    Repo.write!(repo, "lib/relay/retry.ex", Content.retry_new())
    Repo.write!(repo, "lib/relay/backoff.ex", Content.backoff())
    Repo.rm!(repo, "lib/relay/legacy.ex")
    Repo.write!(repo, "README.md", Content.readme_new())
    Repo.write!(repo, "docs/package-lock.json", Content.lock("14.1.0"))
    Repo.write!(repo, "docs/logo.png", Content.png(2))
    if Keyword.get(opts, :large, true), do: Repo.write!(repo, "priv/words.txt", Content.words(2_400))
    repo
  end

  defp small!(name, branch) do
    repo = Repo.init!(name)
    Repo.write!(repo, "lib/app.ex", "defmodule App do\n  def run, do: :ok\nend\n")
    Repo.commit!(repo, "first")
    Repo.branch!(repo, branch)
    Repo.write!(repo, "lib/app.ex", "defmodule App do\n  def run, do: {:ok, :done}\nend\n")
    repo
  end

  defp lines(path, side, first, last),
    do: %{kind: :lines, path: path, side: side, start: first, end: last}

  defp session!(repo) do
    {:ok, session} = Reviewing.request_review(repo)
    session
  end

  defp path(session), do: "/sessions/#{session.id}"

  defp agent_takes_round!(session) do
    {:ok, _round} = Reviewing.hand_over_round(session)
    {:ok, _round} = session |> Reviewing.pending_round() |> Reviewing.acknowledge_round()
  end

  defp agent_asks_again!(session) do
    {:ok, session} = Reviewing.request_review(session.repo)
    :ok = Reviewing.agent_asks_for_review(session)
    Reviewing.get_session!(session.id)
  end

  # --- no Session ---

  def empty, do: %{path: "/"}

  # --- local work ---

  @doc "Local work, the first Round, nothing written yet."
  def local_untouched do
    session = session!(project!())
    %{path: path(session), repo: session.repo, session: session.id}
  end

  @doc "Local work, the first Round: the human's Drafts on lines, a file and the Review."
  def local_first do
    session = session!(project!())
    retry = "lib/relay/retry.ex"

    {:ok, _} =
      Reviewing.start_thread(
        session,
        lines(retry, :new, 24, 24),
        "This line is too long to read. Compute the delay on a line of its own.",
        "        if transient?(reason) do\n          Process.sleep(Backoff.delay(count, base: 100, cap: 5_000, jitter: 0.2))\n        end\n"
      )

    {:ok, _} =
      Reviewing.start_thread(
        session,
        lines(retry, :old, 6, 6),
        "Why did three stop being enough? The README says **five** now, but not why."
      )

    {:ok, _} =
      Reviewing.start_thread(
        session,
        %{kind: :file, path: "README.md"},
        "The Legacy section is gone, but `CHANGELOG.md` doesn't say so."
      )

    {:ok, _} =
      Reviewing.start_thread(
        session,
        %{kind: :review},
        "Good direction. Two things before I approve:\n\n- the long line in `attempt/3`\n- a test for the `5xx` case"
      )

    %{path: path(session), repo: session.repo, session: session.id}
  end

  @doc """
  Local work in its second Round: the agent answered, resolved and changed the code, and the
  human went on. Every state of a local Thread is in it.
  """
  def local_second do
    session = session!(project!())
    repo = session.repo
    retry = "lib/relay/retry.ex"

    # T1: answered by the agent, then the human's reply as a Draft.
    {:ok, t1} =
      Reviewing.start_thread(
        session,
        lines(retry, :new, 24, 24),
        "This line is too long to read. Compute the delay on a line of its own."
      )

    # T2: resolved by the agent.
    {:ok, _t2} =
      Reviewing.start_thread(
        session,
        lines(retry, :new, 8, 8),
        "Five attempts by default is a lot for a webhook. Is that what we want?"
      )

    # T3: on code the agent then removes, so it becomes Outdated.
    {:ok, _t3} =
      Reviewing.start_thread(
        session,
        lines(retry, :new, 38, 40),
        "`describe/1` is public but only used in this module."
      )

    # T4: resolved by the human.
    {:ok, t4} =
      Reviewing.start_thread(
        session,
        lines("lib/relay/backoff.ex", :new, 11, 11),
        "Does `Integer.pow/2` overflow for a large count?"
      )

    # T5: resolved by the agent and reopened by the human.
    {:ok, t5} =
      Reviewing.start_thread(
        session,
        %{kind: :file, path: "README.md"},
        "The Legacy section is gone, but `CHANGELOG.md` doesn't say so."
      )

    # T6: on the Review, answered.
    {:ok, _t6} =
      Reviewing.start_thread(session, %{kind: :review}, "Is there a test for the `5xx` case?")

    agent_takes_round!(session)

    {:ok, _} =
      Reviewing.agent_reply(
        repo,
        "T1",
        "It is long, yes. I can split it, or move the options into a module attribute:\n\n```elixir\n@backoff [base: 100, cap: 5_000, jitter: 0.2]\n```\n\nWhich do you prefer?"
      )

    {:ok, _} = Reviewing.agent_reply(repo, "T2", "Lowered in the docs and kept at five in code, as discussed with ops.")
    {:ok, _} = Reviewing.agent_resolve(repo, "T2")
    {:ok, _} = Reviewing.agent_reply(repo, "T3", "Removed it; the error carries the count now.")
    {:ok, _} = Reviewing.agent_reply(repo, "T4", "No: integers don't overflow in Elixir, and the cap bounds the result.")
    {:ok, _} = Reviewing.agent_reply(repo, "T5", "Added a line to the changelog.")
    {:ok, _} = Reviewing.agent_resolve(repo, "T5")
    {:ok, _} = Reviewing.agent_reply(repo, "T6", "Not yet. I added one in `test/relay/retry_test.exs`.")

    Repo.write!(repo, retry, Content.retry_newer())

    Repo.write!(
      repo,
      "test/relay/retry_test.exs",
      "defmodule Relay.RetryTest do\n  use ExUnit.Case, async: true\n\n  test \"a 5xx status is tried again\" do\n    assert {:error, {{:status, 503}, 2}} =\n             Relay.Retry.run(fn -> {:error, {:status, 503}} end, attempts: 2)\n  end\nend\n"
    )

    session = agent_asks_again!(session)

    {:ok, _} = Reviewing.resolve_thread(Reviewing.get_thread!(t4.id))
    {:ok, _} = Reviewing.reopen_thread(Reviewing.get_thread!(t5.id))
    {:ok, _} = Reviewing.reply_in_thread(Reviewing.get_thread!(t1.id), "The attribute. Then `attempt/3` reads in one go.")

    {:ok, _} =
      Reviewing.start_thread(
        session,
        lines("test/relay/retry_test.exs", :new, 4, 7),
        "Also assert that it slept between the two attempts."
      )

    %{path: path(session), repo: repo, session: session.id}
  end

  @doc "Local work handed over: the agent's Turn."
  def local_agent_turn do
    %{session: id} = result = local_first()
    {:ok, _round} = Reviewing.hand_over_round(Reviewing.get_session!(id))
    result
  end

  @doc "A co-review of local work: the agent's Drafts, with a suggestion."
  def local_co_review do
    repo = project!()

    {:ok, _} =
      Reviewing.agent_draft_local(
        repo,
        lines("lib/relay/retry.ex", :new, 24, 24),
        "This line does three things. Split it.",
        "        if transient?(reason) do\n          Process.sleep(Backoff.delay(count, base: 100, cap: 5_000, jitter: 0.2))\n        end\n"
      )

    {:ok, _} =
      Reviewing.agent_draft_local(
        repo,
        lines("lib/relay/backoff.ex", :new, 12, 12),
        "With `jitter: 0.2` the result can be above `cap` by 10 %. Clamp after the jitter?"
      )

    {:ok, _} = Reviewing.agent_draft_local(repo, %{kind: :review}, "Small and clear. Two remarks on the delay.")
    session = List.first(Reviewing.list_sessions!())
    :ok = Reviewing.agent_asks_for_review(session)
    %{path: path(session), repo: repo, session: session.id}
  end

  @doc "Local work after the agent's `start`: a Session base, so the whole branch is on offer too."
  def local_whole_branch do
    repo = Repo.init!("relay")
    Repo.write!(repo, "lib/relay/retry.ex", Content.retry_old())
    Repo.write!(repo, "README.md", Content.readme_old())
    Repo.commit!(repo, "Relay")
    Repo.branch!(repo, "retry-backoff")
    Repo.write!(repo, "README.md", Content.readme_new())
    Repo.commit!(repo, "Describe the backoff")
    :ok = Reviewing.start(repo)
    Repo.write!(repo, "lib/relay/retry.ex", Content.retry_new())
    Repo.write!(repo, "lib/relay/backoff.ex", Content.backoff())
    session = session!(repo)
    %{path: path(session), repo: repo, session: session.id}
  end

  @doc "A Session whose work has no changes."
  def local_no_changes do
    repo = Repo.init!("relay")
    Repo.write!(repo, "README.md", "hello\n")
    Repo.commit!(repo, "first")
    Repo.branch!(repo, "retry-backoff")
    session = session!(repo)
    %{path: path(session), repo: repo, session: session.id}
  end

  @doc "A Session whose repository is gone: the Changeset can't be read."
  def local_unreadable do
    session = session!(project!())
    File.rm_rf!(session.repo)
    %{path: path(session), repo: session.repo, session: session.id}
  end

  # --- a Pull Request ---

  defp remote(overrides) do
    struct!(
      %RemoteThread{
        id: "PRT_1",
        kind: :lines,
        path: "lib/relay/retry.ex",
        side: :new,
        start_line: 8,
        end_line: 8,
        comments: [
          %RemoteThread.Comment{
            author: "bob",
            body: "Five attempts by default is a lot for a webhook. Is that what we want?"
          },
          %RemoteThread.Comment{author: "maria", body: "Ops asked for it: see **#471**."}
        ]
      },
      overrides
    )
  end

  defp remote_threads do
    [
      remote(%{}),
      remote(%{
        id: "PRT_2",
        path: "lib/relay/backoff.ex",
        start_line: 11,
        end_line: 11,
        resolved_by: "carol",
        comments: [
          %RemoteThread.Comment{author: "carol", body: "Does `Integer.pow/2` overflow for a large count?"},
          %RemoteThread.Comment{author: "maria", body: "No, and the cap bounds it."}
        ]
      }),
      remote(%{
        id: "PRT_3",
        start_line: 52,
        end_line: 52,
        outdated: true,
        diff_hunk: "@@ -50,3 +50,3 @@\n   def describe(count) do\n-    \"gave up\"\n+    \"gave up after \#{count} attempts\"",
        comments: [%RemoteThread.Comment{author: "dave", body: "Say how many attempts."}]
      }),
      remote(%{
        id: "PRT_4",
        kind: :file,
        path: "README.md",
        side: nil,
        start_line: nil,
        end_line: nil,
        comments: [%RemoteThread.Comment{author: "erin", body: "Mention the jitter in the table too."}]
      })
    ]
  end

  # The Pull Request's Changeset is the sample project's, read from its repository.
  defp put_pull_request!(attrs \\ []) do
    repo = project!("relay", large: false)
    {:ok, changeset} = Changeset.local(repo)

    Fake.login_as("lee")

    Fake.put(
      Keyword.merge(
        [
          repo: "acme/relay",
          number: 482,
          title: "Back off between retries",
          author: "maria",
          head_branch: "retry-backoff",
          changeset: changeset,
          threads: remote_threads()
        ],
        attrs
      )
    )
  end

  @doc "A Pull Request without an agent, with the Forge's Threads and nothing of the human's."
  def pr do
    pr = put_pull_request!()
    {:ok, session} = Reviewing.open_pull_request(@pr_url)
    Shots.State.put(:pr, pr)
    %{path: path(session), session: session.id}
  end

  @doc "The same with the human's Drafts: on lines, on the Review, in a Thread of the Forge, and a resolution."
  def pr_drafts do
    %{session: id} = result = pr()
    session = Reviewing.get_session!(id)
    {:ok, threads} = Reviewing.remote_threads(session)
    by_id = Map.new(threads, &{&1.id, &1})

    {:ok, _} =
      Reviewing.start_thread(
        session,
        lines("lib/relay/retry.ex", :new, 24, 24),
        "This line is too long to read. Compute the delay on a line of its own.",
        "        if transient?(reason) do\n          Process.sleep(Backoff.delay(count, base: 100, cap: 5_000, jitter: 0.2))\n        end\n"
      )

    {:ok, _} = Reviewing.start_thread(session, %{kind: :review}, "Is there a test for the `5xx` case?")
    {:ok, _} = Reviewing.reply_in_forge_thread(session, by_id["PRT_1"], "Then say so in the moduledoc.")
    {:ok, _} = Reviewing.set_forge_resolution(session, by_id["PRT_1"], true)
    {:ok, _} = Reviewing.set_forge_resolution(session, by_id["PRT_2"], false)
    result
  end

  @doc "A Pull Request the human wrote: no Verdict to choose from but a comment."
  def pr_own do
    pr = put_pull_request!(author: "lee")
    {:ok, session} = Reviewing.open_pull_request(@pr_url)
    Shots.State.put(:pr, pr)
    {:ok, _} = Reviewing.start_thread(session, %{kind: :review}, "Note to self: squash before merging.")
    %{path: path(session), session: session.id}
  end

  @doc "A Pull Request whose Forge can't give its Threads."
  def pr_threads_fail do
    result = pr()
    Shots.Forge.fail_threads(true)
    result
  end

  @doc "A Pull Request with a co-Reviewer: its Drafts, and the human's Turn."
  def pr_co_review do
    pr = put_pull_request!()
    Shots.State.put(:pr, pr)

    {:ok, _} =
      Reviewing.agent_draft(
        @pr_url,
        lines("lib/relay/retry.ex", :new, 24, 24),
        "This line does three things. Split it.",
        "        if transient?(reason) do\n          Process.sleep(Backoff.delay(count, base: 100, cap: 5_000, jitter: 0.2))\n        end\n"
      )

    {:ok, _} =
      Reviewing.agent_draft(
        @pr_url,
        lines("lib/relay/backoff.ex", :new, 12, 12),
        "With `jitter: 0.2` the result can be above `cap` by 10 %. Clamp after the jitter?"
      )

    {:ok, _} = Reviewing.agent_draft(@pr_url, %{kind: :review}, "Small and clear. Two remarks on the delay.")
    {:ok, session} = Reviewing.open_co_review(@pr_url)
    :ok = Reviewing.agent_asks_for_review(session)
    %{path: path(session), session: session.id}
  end

  # --- the sidebar ---

  @doc "Sessions in every state a sidebar row has; the page shows the local one waiting on the human."
  def sidebar do
    shown = session!(project!())

    agent = session!(small!("billing", "fix-rounding"))
    {:ok, _} = Reviewing.start_thread(agent, %{kind: :review}, "Why?")
    {:ok, _} = Reviewing.hand_over_round(agent)

    needs = session!(small!("docs-site", "search-index"))
    {:ok, _} = Reviewing.start_thread(needs, %{kind: :review}, "Why?")
    {:ok, _} = Reviewing.hand_over_round(needs)

    approved = session!(small!("relay-cli", "flags"))
    {:ok, _} = Reviewing.approve(approved)

    abandoned = session!(small!("infra", "terraform-upgrade"))
    {:ok, _} = Reviewing.abandon(abandoned)

    put_pull_request!()
    {:ok, pull_request} = Reviewing.open_pull_request(@pr_url)

    Shots.State.put(:needs, needs.id)
    %{path: path(shown), session: shown.id, pull_request: path(pull_request)}
  end
end

defmodule Shots.Acts do
  @moduledoc "Things that happen while a page is open."

  alias Akshually.Forge.Fake
  alias Akshually.Reviewing
  alias Akshually.Updates
  alias Shots.Repo

  def update_available, do: Updates.available("0.2.0")

  def update_installing do
    :ok = Akshually.Shell.attach(Shots.State.pid())
    Updates.available("0.2.0")
    Updates.install()
  end

  def update_installed_shell do
    :ok = Akshually.Shell.attach(Shots.State.pid())
    Updates.installed("0.2.0")
  end

  def update_installed, do: Updates.installed("0.2.0")

  # An agent waits in `akshually review` on the Session: Restart would end its call.
  def update_installed_agent_waiting do
    dir = Path.join(System.tmp_dir!(), "ak-shots")
    File.rm_rf!(dir)
    File.mkdir_p!(dir)
    {:ok, _} = Supervisor.start_child(Akshually.Supervisor, {Akshually.Socket, runtime_dir: dir})

    Shots.State.run(fn ->
      client = Akshually.SocketClient.connect(dir)

      Akshually.SocketClient.send_line(client, %{
        v: Akshually.Socket.version(),
        op: "review",
        cwd: Path.join(Repo.root(), "relay")
      })
    end)

    Process.sleep(500)
    :ok = Akshually.Shell.attach(Shots.State.pid())
    Updates.installed("0.2.0")
  end

  def update_failed do
    :ok = Akshually.Shell.attach(Shots.State.pid())
    Updates.available("0.2.0")
    Updates.install()
    Updates.failed("can't write to /opt/akshually, install it with the install script")
  end

  # The Session that waits in the sidebar becomes the human's Turn: "Needs you".
  def needs_you do
    {:ok, _} = Reviewing.give_turn_to_human(Reviewing.get_session!(Shots.State.get(:needs)))
    :ok
  end

  # The agent goes on working while the human reads.
  def disk_change do
    Repo.write!(Path.join(Repo.root(), "relay"), "lib/relay/extra.ex", "defmodule Relay.Extra do\nend\n")
    :ok
  end

  def push do
    Fake.push(Shots.State.get(:pr), head_sha: "head1")
    :ok
  end

  def merged do
    Fake.push(Shots.State.get(:pr), state: :merged)
    :ok
  end

  def closed do
    Fake.push(Shots.State.get(:pr), state: :closed)
    :ok
  end

  def fail_forge do
    Fake.fail(Shots.State.get(:pr), {:http, %Akshually.Forge.Host{host: "github.com"}, "closed"})
    :ok
  end

  def refuse_publish do
    Fake.refuse_publish(Shots.State.get(:pr), {:http, %Akshually.Forge.Host{host: "github.com"}, "closed"})
    :ok
  end

  def slow_forge, do: Shots.Forge.slow(true)

  # A Publish waits until `release_publish`, so that "Publishing…" can be captured.
  def hold_publish, do: Fake.hold_publish(Shots.State.pid())

  def release_publish do
    Shots.State.release()
    :ok
  end

  # Has every open page look at the Forge now.
  def check_forge do
    for %{pid: pid} <- Phoenix.LiveView.Debug.list_liveviews(), do: send(pid, :check_forge)
    :ok
  end
end

defmodule Shots.State do
  @moduledoc "What a scenario leaves for its acts, and the process that stands in for the shell."

  use GenServer

  def start_link(_), do: GenServer.start_link(__MODULE__, %{}, name: __MODULE__)
  def pid, do: Process.whereis(__MODULE__)
  def put(key, value), do: GenServer.call(__MODULE__, {:put, key, value})
  def get(key), do: GenServer.call(__MODULE__, {:get, key})
  def clear, do: GenServer.call(__MODULE__, :clear)
  def release, do: GenServer.call(__MODULE__, :release)
  def run(fun), do: GenServer.call(__MODULE__, {:run, fun}, 30_000)

  @impl true
  def init(state), do: {:ok, state}

  @impl true
  def handle_call({:put, key, value}, _from, state), do: {:reply, :ok, Map.put(state, key, value)}
  def handle_call({:get, key}, _from, state), do: {:reply, Map.get(state, key), state}
  def handle_call(:clear, _from, _state), do: {:reply, :ok, %{}}
  def handle_call({:run, fun}, _from, state), do: {:reply, fun.(), state}

  def handle_call(:release, _from, state) do
    for pid <- Map.get(state, :held, []), do: send(pid, :go)
    {:reply, :ok, Map.put(state, :held, [])}
  end

  @impl true
  def handle_info({:publishing, pid}, state),
    do: {:noreply, Map.update(state, :held, [pid], &[pid | &1])}

  # What the backend asks of the shell (install, restart) is taken and dropped.
  def handle_info(_other, state), do: {:noreply, state}
end

defmodule Shots.Control do
  @moduledoc false
  use Plug.Router

  plug :match
  plug :dispatch

  get "/scenario/:name" do
    Shots.Control.reset!()
    answer(conn, apply(Shots.Scenarios, String.to_existing_atom(name), []))
  end

  get "/act/:name" do
    apply(Shots.Acts, String.to_existing_atom(name), [])
    answer(conn, %{ok: true})
  end

  match _ do
    send_resp(conn, 404, "no such thing")
  end

  defp answer(conn, map) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(200, Jason.encode!(map))
  end

  def reset! do
    Akshually.DataCase.empty_tables()
    Akshually.Forge.Fake.reset()
    Shots.Forge.slow(false)
    Shots.Forge.fail_threads(false)
    Shots.State.release()
    Shots.State.clear()
    Shots.Repo.wipe!()

    # The update notice and the Window's memory (sidebar, attention) live as long as their
    # processes do.
    if Akshually.Shell.attached?(), do: restart!(Akshually.Shell)
    Supervisor.terminate_child(Akshually.Supervisor, Akshually.Socket)
    Supervisor.delete_child(Akshually.Supervisor, Akshually.Socket)
    restart!(Akshually.Updates)
    restart!(Akshually.WindowState)
  end

  defp restart!(child) do
    :ok = Supervisor.terminate_child(Akshually.Supervisor, child)
    {:ok, _pid} = Supervisor.restart_child(Akshually.Supervisor, child)
  end
end

{:ok, _} = Shots.State.start_link([])
{:ok, _} = Bandit.start_link(plug: Shots.Control, ip: {127, 0, 0, 1}, port: 4003)
IO.puts("fixtures: the Window on http://127.0.0.1:4002, control on http://127.0.0.1:4003")
Process.sleep(:infinity)
