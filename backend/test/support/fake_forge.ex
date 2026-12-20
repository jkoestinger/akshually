defmodule Akshually.Forge.Fake do
  @moduledoc """
  A Forge for tests, behind the `Akshually.Forge` behaviour: Pull Requests, Changesets and
  Threads that a test programs, and failures it makes any call answer.

  Tests configure it as the adapter of every kind of host (`config/test.exs`), so no test
  reaches a real Forge. It is one process for the whole suite: `reset/0` in `setup`, and no
  async tests. It knows what a call asked for through `calls/0`, as `{function, pr}` pairs.
  """

  @behaviour Akshually.Forge

  use Agent

  use Boundary, top_level?: true, check: [in: false, out: false]

  alias Akshually.Changeset
  alias Akshually.Changeset.FileDiff
  alias Akshually.Forge.GitHub
  alias Akshually.Forge.GitLab
  alias Akshually.Forge.PullRequest
  alias Akshually.Forge.Review

  @doc false
  @spec start_link(term()) :: Agent.on_start()
  def start_link(_opts), do: Agent.start_link(fn -> initial() end, name: __MODULE__)

  defp initial,
    do: %{
      pull_requests: %{},
      files: %{},
      failures: %{},
      publish_failures: %{},
      calls: [],
      viewer: "reviewer",
      published: [],
      pushed: %{},
      hold: nil
    }

  @doc "A patch of `lib.rs` as a Forge sends it: the second line changed and a third added."
  @spec lib_patch() :: String.t()
  def lib_patch, do: "@@ -1,2 +1,3 @@\n fn a() {}\n-fn b() {}\n+fn b() { 1 }\n+fn c() {}\n"

  @doc "The Changeset of that patch, with the text of `lib.rs` on both sides."
  @spec lib_changeset() :: Changeset.t()
  def lib_changeset do
    %Changeset{
      files: [%FileDiff{path: "lib.rs", lines: Changeset.parse_patch(lib_patch())}],
      read: fn
        :old, "lib.rs" -> "fn a() {}\nfn b() {}\n"
        :new, "lib.rs" -> "fn a() {}\nfn b() { 1 }\nfn c() {}\n"
      end
    }
  end

  @doc "Makes the person reviewing known on the Forge as `login`."
  @spec login_as(String.t()) :: :ok
  def login_as(login), do: Agent.update(__MODULE__, &%{&1 | viewer: login})

  @doc "Makes publishing to the Pull Request answer `{:error, reason}`; its other calls work."
  @spec refuse_publish(PullRequest.t(), Akshually.Forge.reason()) :: :ok
  def refuse_publish(pr, reason),
    do: Agent.update(__MODULE__, &put_in(&1.publish_failures[key(pr)], reason))

  @doc """
  Makes a publish wait: it sends `{:publishing, pid}` to `test` and goes on once it is sent
  `:go`, so a test can act while a Publish is under way.
  """
  @spec hold_publish(pid()) :: :ok
  def hold_publish(test), do: Agent.update(__MODULE__, &%{&1 | hold: test})

  @doc "The reviews published, oldest first, as `{pull_request, review}` pairs."
  @spec published() :: [{PullRequest.t(), Review.t()}]
  def published, do: Agent.get(__MODULE__, &Enum.reverse(&1.published))

  @doc "Forgets every Pull Request, failure and call."
  @spec reset() :: :ok
  def reset, do: Agent.update(__MODULE__, fn _ -> initial() end)

  @doc """
  Puts a Pull Request on the Forge. `attrs` fill the `Akshually.Forge.PullRequest` (`repo` and
  `number` are required, `host` is github.com); `:changeset` and `:threads` are what the
  Forge answers for them.
  """
  @spec put(keyword()) :: PullRequest.t()
  def put(attrs) do
    {changeset, attrs} = Keyword.pop(attrs, :changeset, %Changeset{})
    {threads, attrs} = Keyword.pop(attrs, :threads, [])
    {files, attrs} = Keyword.pop(attrs, :files, %{})

    pr =
      struct!(
        PullRequest,
        Keyword.merge(
          [host: "github.com", head_sha: "head0", base_sha: "base0", head_branch: "feature"],
          attrs
        )
      )

    Agent.update(__MODULE__, fn state ->
      state
      |> put_in([:pull_requests, key(pr)], {pr, changeset, threads})
      |> put_in([:files, {key(pr), pr.head_sha}], files)
    end)

    pr
  end

  @doc """
  Something happens to the Pull Request on the Forge: `attrs` replace what it answers (a new
  `:head_sha`, a `:state` of `:merged` or `:closed`), and a `:changeset` is what
  `changeset/2` answers for the head the push made, while the Changeset of the old head stays
  what it was.
  """
  @spec push(PullRequest.t(), keyword()) :: PullRequest.t()
  def push(place, attrs) do
    {changeset, attrs} = Keyword.pop(attrs, :changeset)
    {new_threads, attrs} = Keyword.pop(attrs, :threads)
    {files, attrs} = Keyword.pop(attrs, :files)

    Agent.get_and_update(__MODULE__, fn state ->
      {pr, default, threads} = Map.fetch!(state.pull_requests, key(place))
      threads = new_threads || threads
      pr = struct!(pr, attrs)
      state = put_in(state.pull_requests[key(place)], {pr, default, threads})

      state =
        if changeset,
          do: put_in(state.pushed[{key(place), pr.head_sha}], changeset),
          else: state

      state =
        if is_map(files),
          do: put_in(state.files[{key(place), pr.head_sha}], files),
          else: state

      {pr, state}
    end)
  end

  @doc "Makes every call about the Pull Request answer `{:error, reason}`."
  @spec fail(PullRequest.t(), Akshually.Forge.reason()) :: :ok
  def fail(pr, reason), do: Agent.update(__MODULE__, &put_in(&1.failures[key(pr)], reason))

  @doc "Ends `fail/2`: the Pull Request answers again."
  @spec heal(PullRequest.t()) :: :ok
  def heal(pr),
    do: Agent.update(__MODULE__, &update_in(&1.failures, fn f -> Map.delete(f, key(pr)) end))

  @doc "Forgets the calls made so far."
  @spec reset_calls() :: :ok
  def reset_calls, do: Agent.update(__MODULE__, &%{&1 | calls: []})

  @doc "The calls made, oldest first."
  @spec calls() :: [{atom(), PullRequest.t()}]
  def calls, do: Agent.get(__MODULE__, &Enum.reverse(&1.calls))

  defp key(pr), do: {String.downcase(pr.host), pr.repo, pr.number}

  @impl Akshually.Forge
  def recognise(%{kind: :gitlab} = host, url), do: GitLab.recognise(host, url)
  def recognise(host, url), do: GitHub.recognise(host, url)

  @impl Akshually.Forge
  def pull_request(_host, pr),
    do: answer(:pull_request, pr, fn {found, _cs, _threads}, _state -> found end)

  @impl Akshually.Forge
  def changeset(_host, pr),
    do:
      answer(:changeset, pr, fn {_pr, default, _}, state -> changeset_at(state, pr, default) end)

  # The Changeset a push made, for the head asked about, else the Pull Request's own.
  defp changeset_at(state, pr, default),
    do: Map.get(state.pushed, {key(pr), pr.head_sha}, default)

  @impl Akshually.Forge
  def file(_host, pr, path) do
    Agent.get_and_update(__MODULE__, fn state ->
      state = %{state | calls: [{:file, pr} | state.calls]}

      reply =
        with nil <- state.failures[key(pr)],
             {:ok, _entry} <- Map.fetch(state.pull_requests, key(pr)),
             files = Map.get(state.files, {key(pr), pr.head_sha}, %{}),
             {:ok, text} <- Map.fetch(files, path) do
          {:ok, text}
        else
          :error -> {:error, {:not_found, "#{pr.repo}: #{path}"}}
          reason -> {:error, reason}
        end

      {reply, state}
    end)
  end

  @impl Akshually.Forge
  def threads(_host, pr), do: answer(:threads, pr, fn {_pr, _cs, threads}, _state -> threads end)

  # The ETag is what the Pull Request looks like: head and state, so a poll that was told it
  # already has that gets `:unchanged`.
  @impl Akshually.Forge
  def update(_host, pr, etag) do
    case answer(:update, pr, fn {found, _cs, _threads}, _state -> found end) do
      {:ok, found} ->
        current = "#{found.head_sha}/#{found.state}"
        if etag == current, do: {:ok, :unchanged}, else: {:ok, found, current}

      error ->
        error
    end
  end

  @impl Akshually.Forge
  def viewer(_host), do: {:ok, Agent.get(__MODULE__, & &1.viewer)}

  @impl Akshually.Forge
  def verdicts(_host, _pr, own?),
    do: {:ok, if(own?, do: [:feedback], else: Review.verdicts())}

  @impl Akshually.Forge
  def publish(_host, pr, review) do
    hold = Agent.get(__MODULE__, & &1.hold)

    if hold do
      send(hold, {:publishing, self()})

      receive do
        :go -> :ok
      end
    end

    Agent.get_and_update(__MODULE__, fn state ->
      case state.publish_failures[key(pr)] do
        nil ->
          published = [{pr, review} | state.published]

          url =
            "https://#{pr.host}/#{pr.repo}/pull/#{pr.number}#pullrequestreview-#{length(published)}"

          {{:ok, url}, %{state | published: published}}

        reason ->
          {{:error, reason}, state}
      end
    end)
  end

  defp answer(function, pr, pick) do
    Agent.get_and_update(__MODULE__, fn state ->
      state = %{state | calls: [{function, pr} | state.calls]}

      reply =
        with nil <- state.failures[key(pr)],
             {:ok, entry} <- Map.fetch(state.pull_requests, key(pr)) do
          {:ok, pick.(entry, state)}
        else
          :error -> {:error, {:not_found, "#{pr.repo}##{pr.number}"}}
          reason -> {:error, reason}
        end

      {reply, state}
    end)
  end
end
