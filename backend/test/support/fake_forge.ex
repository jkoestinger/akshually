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

  alias Akshually.Changeset
  alias Akshually.Forge.GitHub
  alias Akshually.Forge.PullRequest

  @doc false
  def start_link(_opts), do: Agent.start_link(fn -> initial() end, name: __MODULE__)

  defp initial, do: %{pull_requests: %{}, failures: %{}, calls: []}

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

    pr =
      struct!(
        PullRequest,
        Keyword.merge(
          [host: "github.com", head_sha: "head0", base_sha: "base0", head_branch: "feature"],
          attrs
        )
      )

    Agent.update(__MODULE__, &put_in(&1.pull_requests[key(pr)], {pr, changeset, threads}))
    pr
  end

  @doc "Makes every call about the Pull Request answer `{:error, reason}`."
  @spec fail(PullRequest.t(), Akshually.Forge.reason()) :: :ok
  def fail(pr, reason), do: Agent.update(__MODULE__, &put_in(&1.failures[key(pr)], reason))

  @doc "The calls made, oldest first."
  @spec calls() :: [{atom(), PullRequest.t()}]
  def calls, do: Agent.get(__MODULE__, &Enum.reverse(&1.calls))

  defp key(pr), do: {String.downcase(pr.host), pr.repo, pr.number}

  @impl Akshually.Forge
  def recognise(host, url), do: GitHub.recognise(host, url)

  @impl Akshually.Forge
  def pull_request(_host, pr),
    do: answer(:pull_request, pr, fn {found, _cs, _threads} -> found end)

  @impl Akshually.Forge
  def changeset(_host, pr), do: answer(:changeset, pr, fn {_pr, changeset, _} -> changeset end)

  @impl Akshually.Forge
  def threads(_host, pr), do: answer(:threads, pr, fn {_pr, _cs, threads} -> threads end)

  defp answer(function, pr, pick) do
    Agent.get_and_update(__MODULE__, fn state ->
      state = %{state | calls: [{function, pr} | state.calls]}

      reply =
        with nil <- state.failures[key(pr)],
             {:ok, entry} <- Map.fetch(state.pull_requests, key(pr)) do
          {:ok, pick.(entry)}
        else
          :error -> {:error, {:not_found, "#{pr.repo}##{pr.number}"}}
          reason -> {:error, reason}
        end

      {reply, state}
    end)
  end
end
