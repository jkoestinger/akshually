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
