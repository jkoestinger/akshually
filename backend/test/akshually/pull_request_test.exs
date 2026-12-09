defmodule Akshually.PullRequestTest do
  # Sessions on a Pull Request, through the domain's code interface and a fake Forge. The
  # behaviour is the Rust core's (`open_pull_request`, `pull_request_threads`).
  use Akshually.DataCase

  alias Akshually.Forge.Fake
  alias Akshually.Forge.RemoteThread
  alias Akshually.Reviewing

  @url "https://github.com/acme/web/pull/482"

  setup do
    Fake.reset()

    pr =
      Fake.put(
        repo: "acme/web",
        number: 482,
        title: "Add retries",
        head_branch: "retries",
        head_sha: "abc123",
        base_sha: "def456"
      )

    {:ok, pr: pr}
  end

  defp attrs(pr, extra), do: pr |> Map.from_struct() |> Map.to_list() |> Keyword.merge(extra)

  describe "opening a Pull Request" do
    test "gives a Session named after the Pull Request, with its title" do
      {:ok, session} = Reviewing.open_pull_request(@url)

      assert Reviewing.name(session) == "acme/web #482"
      assert session.title == "Add retries"
      assert [listed] = Reviewing.list_sessions!()
      assert listed.id == session.id
    end

    test "gives the same Session for any page of the same Pull Request" do
      {:ok, first} = Reviewing.open_pull_request(@url)
      {:ok, again} = Reviewing.open_pull_request(@url <> "/files#diff-1")
      {:ok, shouted} = Reviewing.open_pull_request("https://GitHub.com/acme/web/pull/482")

      assert [again.id, shouted.id] == [first.id, first.id]
      assert length(Reviewing.list_sessions!()) == 1
    end

    test "gives one Session to calls made at the same time" do
      sessions =
        1..8
        |> Task.async_stream(fn _ -> Reviewing.open_pull_request(@url) end)
        |> Enum.map(fn {:ok, {:ok, session}} -> session.id end)

      assert length(Enum.uniq(sessions)) == 1
      assert length(Reviewing.list_sessions!()) == 1
    end

    test "fails on a URL that is no Pull Request of a known Forge" do
      assert {:error, message} = Reviewing.open_pull_request("https://example.org/a/b/pull/1")

      assert message =~ "isn't a Pull Request on a Forge akshually knows"
      assert message =~ "github.com"
    end

    test "fails with what to check when the Forge can't be reached or read", %{pr: pr} do
      Fake.fail(pr, {:not_found, "github.com/acme/web#482"})

      assert {:error, message} = Reviewing.open_pull_request(@url)

      assert message == "github.com/acme/web#482 doesn't exist, or the token can't see it"
      assert Reviewing.list_sessions!() == []
    end

    test "fails with how to give a token when there is none", %{pr: pr} do
      {:ok, [host | _]} = Akshually.Forge.hosts()
      Fake.fail(pr, {:no_credentials, host, "/home/me/config.toml"})

      assert {:error, message} = Reviewing.open_pull_request(@url)

      assert message =~ "gh auth login --hostname github.com"
      assert message =~ "[[hosts]]"
    end
  end

  describe "the Forge hosts of config.toml" do
    @describetag :tmp_dir

    setup %{tmp_dir: dir} do
      file = Path.join(dir, "config.toml")
      previous = Application.fetch_env!(:akshually, :config_file)
      Application.put_env(:akshually, :config_file, file)
      on_exit(fn -> Application.put_env(:akshually, :config_file, previous) end)
      {:ok, config: file}
    end

    test "serve a Pull Request on a self-hosted GitHub", %{config: config} do
      File.write!(config, ~s([[hosts]]\nkind = "github"\nhost = "github.example.com"\n))
      Fake.put(host: "github.example.com", repo: "acme/web", number: 1, title: "On premises")

      assert {:ok, session} =
               Reviewing.open_pull_request("https://github.example.com/acme/web/pull/1")

      assert {session.forge_host, session.title} == {"github.example.com", "On premises"}
      assert {:ok, _} = Reviewing.open_pull_request(@url)
    end

    test "serve a GitLab merge request as a Pull Request, named like any other", %{config: config} do
      File.write!(config, ~s([[hosts]]\nkind = "gitlab"\nhost = "gitlab.example.com"\n))

      Fake.put(
        host: "gitlab.example.com",
        repo: "platform/infra",
        number: 97,
        title: "Rotate credentials",
        url: "https://gitlab.example.com/platform/infra/-/merge_requests/97"
      )

      url = "https://gitlab.example.com/platform/infra/-/merge_requests/97/diffs"
      assert {:ok, session} = Reviewing.open_pull_request(url)

      assert {session.forge_host, session.repo, session.number, session.title} ==
               {"gitlab.example.com", "platform/infra", 97, "Rotate credentials"}

      assert Reviewing.name(session) == "platform/infra !97"
      assert {:ok, same} = Reviewing.open_pull_request(String.replace_suffix(url, "/diffs", ""))
      assert same.id == session.id
    end

    test "serve no GitLab unless it is configured, gitlab.com included", %{config: config} do
      File.write!(config, "")
      Fake.put(host: "gitlab.com", repo: "platform/infra", number: 97)

      assert {:error, message} =
               Reviewing.open_pull_request(
                 "https://gitlab.com/platform/infra/-/merge_requests/97"
               )

      assert message =~ "isn't a Pull Request on a Forge akshually knows"
    end

    test "that has no GitLab token say how to give one, in GitLab's words", %{config: config} do
      File.write!(config, ~s([[hosts]]\nkind = "gitlab"\nhost = "gitlab.example.com"\n))
      pr = Fake.put(host: "gitlab.example.com", repo: "platform/infra", number: 97)
      {:ok, hosts} = Akshually.Forge.hosts()
      host = Enum.find(hosts, &(&1.host == "gitlab.example.com"))
      Fake.fail(pr, {:no_credentials, host, "/home/me/config.toml"})

      assert {:error, message} =
               Reviewing.open_pull_request(
                 "https://gitlab.example.com/platform/infra/-/merge_requests/97"
               )

      assert message =~ "glab auth login --hostname gitlab.example.com"
      assert message =~ ~s(kind = "gitlab")
    end

    test "can turn github.com off", %{config: config} do
      File.write!(config, ~s([[hosts]]\nkind = "github"\nhost = "github.com"\nenabled = false\n))

      assert {:error, message} = Reviewing.open_pull_request(@url)

      assert message =~ "isn't a Pull Request on a Forge akshually knows"
    end

    test "that can't be read fail with the config file named", %{config: config} do
      File.write!(config, "untracked = 3\n")

      assert {:error, message} = Reviewing.open_pull_request(@url)

      assert message =~ config
    end
  end

  describe "a Pull Request Session" do
    setup do
      {:ok, session} = Reviewing.open_pull_request(@url)
      {:ok, session: session}
    end

    test "has its Threads from the Forge, read when asked", %{pr: pr, session: session} do
      thread = %RemoteThread{
        id: "PRT_1",
        kind: :lines,
        path: "lib.rs",
        side: :new,
        start_line: 2,
        end_line: 3,
        resolved_by: "carol",
        comments: [%RemoteThread.Comment{author: "bob", body: "Why?"}]
      }

      Fake.put(attrs(pr, threads: [thread]))

      assert {:ok, [^thread]} = Reviewing.remote_threads(session)
    end

    test "has the Changeset the Forge answers, pinned to the head it was opened at", %{
      pr: pr,
      session: session
    } do
      changeset = %Akshually.Changeset{files: [%Akshually.Changeset.FileDiff{path: "lib.rs"}]}
      Fake.put(attrs(%{pr | head_sha: "moved"}, changeset: changeset))

      assert {:ok, ^changeset} = Reviewing.changeset(session)

      assert {:changeset, %{head_sha: "abc123", base_sha: "def456"}} =
               List.last(Fake.calls())
    end

    test "can't be approved: a Verdict on a Pull Request is Published", %{session: session} do
      assert {:error, _error} = Reviewing.approve(session)
      assert Reviewing.outcome(Reviewing.get_session!(session.id)) == nil
    end

    test "can be closed, which abandons it", %{session: session} do
      {:ok, closed} = Reviewing.abandon(session)

      assert Reviewing.outcome(closed) == :abandoned
    end
  end
end
