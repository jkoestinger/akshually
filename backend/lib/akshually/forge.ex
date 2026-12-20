defmodule Akshually.Forge do
  @moduledoc """
  The Forge behaviour, and the dispatcher the domain calls.

  A Forge adapter (`Akshually.Forge.GitHub`) maps its Forge's API to Forge-neutral types
  (`Akshually.Forge.PullRequest`, `Akshually.Changeset`, `Akshually.Forge.RemoteThread`), so
  the domain never sees a GitHub shape. Which adapter serves a kind of host is an
  application setting (`config :akshually, :forges`), which tests point at a fake: no test
  reaches a real Forge.

  Every callback after `recognise/2` blocks on the network, and fails with `{:error, reason}`;
  `error_message/1` words a reason for the person who has to act on it.
  """

  use Boundary,
    top_level?: true,
    deps: [
      Akshually.Changeset,
      Akshually.Config
    ],
    exports: [
      Host,
      PullRequest,
      RemoteThread,
      Review,
      Review.Comment,
      Review.Reply
    ]

  alias Akshually.Changeset
  alias Akshually.Config
  alias Akshually.Config.Settings
  alias Akshually.Forge.Credentials
  alias Akshually.Forge.Host
  alias Akshually.Forge.PullRequest
  alias Akshually.Forge.RemoteThread
  alias Akshually.Forge.Review

  @typedoc "Why a Forge request failed."
  @type reason ::
          {:no_credentials, Host.t(), Path.t()}
          | {:cli_not_found, Host.t(), Path.t()}
          | {:unauthorized, Host.t(), status :: pos_integer()}
          | {:not_found, String.t()}
          | {:api, Host.t(), status :: pos_integer(), message :: String.t()}
          | {:http, Host.t(), message :: String.t()}
          | {:unexpected, Host.t(), message :: String.t()}
          | {:moved, pull_request :: String.t()}
          | {:unsupported, Host.t(), what :: String.t()}
          | {:drafts_in_browser, pull_request :: String.t(), count :: pos_integer()}

  @doc "The Pull Request `url` points at, if it is one on `host`; only its place is filled."
  @callback recognise(Host.t(), url :: String.t()) :: {:ok, PullRequest.t()} | :error

  @doc "The Pull Request's current metadata."
  @callback pull_request(Host.t(), PullRequest.t()) :: {:ok, PullRequest.t()} | {:error, reason()}

  @doc """
  The Pull Request's Changeset at `pr.head_sha`, against the merge-base (what the Forge's own
  diff shows). The texts of each side are read lazily, when a file is coloured.
  """
  @callback changeset(Host.t(), PullRequest.t()) :: {:ok, Changeset.t()} | {:error, reason()}

  @doc "The raw text of `path` in `pr`'s repository at its pinned `pr.head_sha`."
  @callback file(Host.t(), PullRequest.t(), path :: String.t()) ::
              {:ok, String.t()} | {:error, reason()}

  @doc "The Threads already on the Pull Request, from anyone."
  @callback threads(Host.t(), PullRequest.t()) :: {:ok, [RemoteThread.t()]} | {:error, reason()}

  @doc "The login of the person the token belongs to, as the Forge knows them."
  @callback viewer(Host.t()) :: {:ok, String.t()} | {:error, reason()}

  @doc """
  The Verdicts the Forge takes on `pr`, in the order to offer them. `own?` says the person
  reviewing wrote the Pull Request, which GitHub lets leave feedback only. A Forge that has to
  ask what it takes (GitLab: its version and approval rules) blocks on the network.
  """
  @callback verdicts(Host.t(), PullRequest.t(), own? :: boolean()) ::
              {:ok, [Review.verdict()]} | {:error, reason()}

  @doc """
  Sends `review` to the Pull Request as one review and answers its web page. The Pull Request
  is as the Session pinned it: a Forge refuses with `{:moved, name}` when it has new commits
  since, and leaves nothing half-published when it fails.
  """
  @callback publish(Host.t(), PullRequest.t(), Review.t()) ::
              {:ok, url :: String.t()} | {:error, reason()}
  @doc """
  The Pull Request as the Forge has it now, for polling for pushes. `etag` is the one the last
  answer came with (`nil` the first time), and `:unchanged` says nothing changed since, at no
  cost against the Forge's rate limit where it supports that. The caller keeps the ETag.
  """
  @callback update(Host.t(), PullRequest.t(), etag :: String.t() | nil) ::
              {:ok, :unchanged}
              | {:ok, PullRequest.t(), etag :: String.t() | nil}
              | {:error, reason()}

  @github_com "github.com"

  @doc """
  The Forge hosts in use: those of the config file's `[[hosts]]` that are turned on, plus
  github.com first unless an entry names it (one turned off removes it).
  """
  @spec hosts() :: {:ok, [Host.t()]} | {:error, String.t()}
  def hosts do
    case Config.load_settings() do
      {:ok, settings} -> {:ok, with_github_com(settings.hosts)}
      {:error, error} -> {:error, settings_message(error)}
    end
  end

  defp with_github_com(configured) do
    named? = Enum.any?(configured, &(&1["kind"] == "github" and github_com?(&1["host"])))

    hosts =
      for entry <- configured, Map.get(entry, "enabled", true) do
        %Host{
          kind: kind(entry["kind"]),
          host: entry["host"],
          api_base: entry["api_base"],
          token: entry["token"]
        }
      end

    if named?, do: hosts, else: [%Host{kind: :github, host: @github_com} | hosts]
  end

  defp kind("gitlab"), do: :gitlab
  defp kind(_github), do: :github

  defp github_com?(host), do: String.downcase(host) == @github_com

  defp settings_message(%{errors: [first | _]}), do: Exception.message(first)
  defp settings_message(error), do: Exception.message(error)

  @doc """
  The host and the Pull Request, as far as its place goes, that `url` names. An error says
  the URL is not a Pull Request on a Forge akshually serves.
  """
  @spec locate(String.t()) :: {:ok, {Host.t(), PullRequest.t()}} | {:error, String.t()}
  def locate(url) do
    with {:ok, hosts} <- hosts() do
      Enum.find_value(hosts, not_a_pull_request(url, hosts), &recognise_on(&1, url))
    end
  end

  defp recognise_on(host, url) do
    with {:ok, adapter} <- adapter(host),
         {:ok, pr} <- adapter.recognise(host, url) do
      {:ok, {host, pr}}
    else
      _not_on_this_host -> nil
    end
  end

  defp not_a_pull_request(url, hosts) do
    names = Enum.map_join(hosts, ", ", & &1.host)

    {:error,
     "#{url} isn't a Pull Request on a Forge akshually knows (#{names}); " <>
       "check the URL, or add the host as a `[[hosts]]` entry of #{Settings.file()}"}
  end

  @doc "The configured host called `name`, whatever its case."
  @spec host(String.t()) :: {:ok, Host.t()} | {:error, String.t()}
  def host(name) do
    with {:ok, hosts} <- hosts() do
      case Enum.find(hosts, &(String.downcase(&1.host) == String.downcase(name))) do
        nil -> {:error, "#{name} is no longer a Forge host in #{Settings.file()}"}
        host -> {:ok, host}
      end
    end
  end

  @doc """
  Whether `host` accepts Pull Request line comments on unchanged lines outside the diff's
  hunks. GitLab accepts them; GitHub's GraphQL review API rejects comments outside diff hunks.
  """
  @spec comments_outside_hunks?(Host.t()) :: boolean()
  def comments_outside_hunks?(%Host{kind: :gitlab}), do: true
  def comments_outside_hunks?(%Host{kind: :github}), do: false

  @doc "The Pull Request's current metadata. Blocks on the network."
  @spec pull_request(Host.t(), PullRequest.t()) :: {:ok, PullRequest.t()} | {:error, reason()}
  def pull_request(host, pr), do: call(host, :pull_request, pr)

  @doc "The Pull Request's Changeset. Blocks on the network."
  @spec changeset(Host.t(), PullRequest.t()) :: {:ok, Changeset.t()} | {:error, reason()}
  def changeset(host, pr), do: call(host, :changeset, pr)

  @doc "The raw text of `path` in `pr`'s repository at `pr.head_sha`. Blocks on the network."
  @spec file(Host.t(), PullRequest.t(), String.t()) :: {:ok, String.t()} | {:error, reason()}
  def file(host, pr, path), do: call(host, :file, [pr, path])

  @doc "The Threads already on the Pull Request. Blocks on the network."
  @spec threads(Host.t(), PullRequest.t()) :: {:ok, [RemoteThread.t()]} | {:error, reason()}
  def threads(host, pr), do: call(host, :threads, pr)

  @doc "The Pull Request as the Forge has it now, if it changed since `etag`. Blocks on the network."
  @spec update(Host.t(), PullRequest.t(), String.t() | nil) ::
          {:ok, :unchanged} | {:ok, PullRequest.t(), String.t() | nil} | {:error, reason()}
  def update(host, pr, etag) do
    case adapter(host) do
      {:ok, adapter} -> adapter.update(host, pr, etag)
      {:error, message} -> {:error, {:unexpected, host, message}}
    end
  end

  @doc "The login of the person the credentials for `host` belong to. Blocks on the network."
  @spec viewer(Host.t()) :: {:ok, String.t()} | {:error, reason()}
  def viewer(host), do: call(host, :viewer, [])

  @doc "The Verdicts `host` takes on `pr`, see the `c:verdicts/3` callback."
  @spec verdicts(Host.t(), PullRequest.t(), boolean()) ::
          {:ok, [Review.verdict()]} | {:error, reason()}
  def verdicts(host, pr, own?) do
    with {:ok, adapter} <- adapter_for(host), do: adapter.verdicts(host, pr, own?)
  end

  @doc "Sends `review` to `pr` as one review and answers its web page. Blocks on the network."
  @spec publish(Host.t(), PullRequest.t(), Review.t()) ::
          {:ok, String.t()} | {:error, reason()}
  def publish(host, pr, review), do: call(host, :publish, [pr, review])

  defp call(host, function, pr) when not is_list(pr), do: call(host, function, [pr])

  defp call(host, function, args) do
    with {:ok, adapter} <- adapter_for(host), do: apply(adapter, function, [host | args])
  end

  defp adapter_for(host) do
    case adapter(host) do
      {:ok, adapter} -> {:ok, adapter}
      {:error, message} -> {:error, {:unexpected, host, message}}
    end
  end

  defp adapter(%Host{kind: kind} = host) do
    case Map.fetch(Application.get_env(:akshually, :forges, %{}), kind) do
      {:ok, adapter} -> {:ok, adapter}
      :error -> {:error, "akshually can't read #{host.host} yet: no #{kind} adapter"}
    end
  end

  @doc """
  Whether the request that failed with `reason` may still have done its work, as the Rust
  adapters decided: its answer was lost (no connection, a server error, an answer that makes
  no sense), rather than refused.
  """
  @spec may_have_gone_through?(reason()) :: boolean()
  def may_have_gone_through?({:http, _host, _message}), do: true
  def may_have_gone_through?({:unexpected, _host, _message}), do: true
  def may_have_gone_through?({:api, _host, status, _message}), do: status >= 500
  def may_have_gone_through?(_reason), do: false

  @doc "A Forge failure, worded for the person who reads it, with what to check."
  @spec error_message(reason()) :: String.t()
  def error_message({:no_credentials, %Host{} = host, config}), do: no_credentials(host, config)
  def error_message({:cli_not_found, %Host{} = host, config}), do: cli_not_found(host, config)

  def error_message({:unauthorized, host, status}) do
    "#{host.host} refused the token (HTTP #{status}); " <>
      "check it is valid and can read this repository"
  end

  def error_message({:not_found, what}),
    do: "#{what} doesn't exist, or the token can't see it"

  def error_message({:api, host, status, message}),
    do: "#{host.host} answered HTTP #{status}: #{message}"

  def error_message({:http, host, message}),
    do: "couldn't reach #{host.host}: #{message}; check your network connection"

  def error_message({:unexpected, host, message}),
    do: "unexpected answer from #{host.host}: #{message}"

  def error_message({:moved, what}),
    do: "#{what} has new commits since it was opened: reload it, then Publish"

  def error_message({:unsupported, host, what}),
    do: "akshually can't #{what} on #{host.host} yet"

  def error_message({:drafts_in_browser, what, count}) do
    "you have #{count} unpublished comment(s) on #{what} in the browser, which GitLab would " <>
      "publish with this review: submit or delete them there first"
  end

  defp no_credentials(%Host{host: hostname} = host, config) do
    {cli, env, name} = cli_and_env_guidance(host)

    "no credentials for #{hostname}: log in with `#{cli} auth login --hostname #{hostname}`, " <>
      "#{env}, " <> config_fallback(name, hostname, config)
  end

  defp cli_not_found(%Host{host: hostname} = host, config) do
    {cli, env, name} = cli_and_env_guidance(host)
    fallback_dirs = Enum.join(Credentials.default_fallback_dirs(), ", ")

    "no credentials for #{hostname}: `#{cli}` wasn't found on PATH; make sure `#{cli}` is on " <>
      "PATH (or in #{fallback_dirs}) and logged in, #{env}, " <>
      config_fallback(name, hostname, config)
  end

  defp cli_and_env_guidance(%Host{kind: :gitlab}),
    do: {"glab", "set GITLAB_TOKEN (with GITLAB_HOST for a host other than gitlab.com)", "gitlab"}

  defp cli_and_env_guidance(%Host{kind: :github, host: hostname}) do
    env = if github_com?(hostname), do: "set GITHUB_TOKEN", else: "set GH_ENTERPRISE_TOKEN"
    {"gh", env, "github"}
  end

  defp config_fallback(name, host, config) do
    "or paste a token into #{config}:\n\n" <>
      ~s([[hosts]]\nkind = "#{name}"\nhost = "#{host}"\ntoken = "<your token>"\n\n) <>
      "then restart akshually"
  end
end
