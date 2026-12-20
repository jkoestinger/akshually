defmodule Akshually.Forge.GitLab do
  @moduledoc """
  The GitLab adapter, for gitlab.com and self-hosted GitLab: REST v4 for merge requests, their
  diffs and discussions. It maps what GitLab answers to the Forge-neutral types of
  `Akshually.Forge`, where a merge request is a Pull Request; nothing of GitLab's shapes leaves
  this module. It is the Rust adapter, ported.
  """

  @behaviour Akshually.Forge

  alias Akshually.Changeset
  alias Akshually.Changeset.FileDiff
  alias Akshually.Forge.GitLab.Client
  alias Akshually.Forge.GitLab.Publish
  alias Akshually.Forge.Host
  alias Akshually.Forge.Http
  alias Akshually.Forge.PullRequest
  alias Akshually.Forge.RemoteThread

  @doc """
  The Pull Request a `https://HOST/GROUP/PROJECT/-/merge_requests/N` page names, if `host`
  serves it. Groups nest, so the project is everything before `/-/merge_requests`; a GitLab
  installed under a path (`/gitlab`) has that path dropped. Anything after the number is
  ignored, so every page of one merge request names it the same.
  """
  @impl Akshually.Forge
  def recognise(%Host{host: host} = gitlab, url) do
    with %URI{path: path} = uri when is_binary(path) <- URI.parse(url),
         true <- Host.serves?(gitlab, uri),
         {:ok, segments} <- under_root(gitlab, String.split(path, "/", trim: true)),
         {project, ["-", "merge_requests", number | _]} <-
           Enum.split_while(segments, &(&1 != "-")),
         true <- length(project) >= 2,
         {number, ""} when number > 0 <- Integer.parse(number) do
      {:ok, %PullRequest{host: host, repo: Enum.join(project, "/"), number: number}}
    else
      _other -> :error
    end
  end

  # The path GitLab is installed under is the API base's before `/api/v4`.
  defp under_root(host, segments) do
    root =
      with base when is_binary(base) <- host.api_base,
           %URI{path: path} when is_binary(path) <- URI.parse(base),
           root when is_binary(root) <-
             path |> String.trim_trailing("/") |> trim_suffix("/api/v4") do
        String.split(root, "/", trim: true)
      else
        _derived -> []
      end

    if Enum.take(segments, length(root)) == root,
      do: {:ok, Enum.drop(segments, length(root))},
      else: :error
  end

  defp trim_suffix(string, suffix) do
    if String.ends_with?(string, suffix), do: String.replace_suffix(string, suffix, ""), else: nil
  end

  @impl Akshually.Forge
  def pull_request(%Host{} = host, %PullRequest{} = pr) do
    with {:ok, ctx} <- Client.context(host),
         {:ok, mr} <- Client.get_json(ctx, Client.pull_request_url(ctx, pr, []), pr) do
      pull_request_from(ctx, pr, mr)
    end
  end

  @doc """
  The Pull Request as GitLab has it now, asked conditionally with `etag` where GitLab gave
  one (a 304 says nothing changed). The caller keeps the ETag, so the adapter holds no state.
  """
  @impl Akshually.Forge
  def update(%Host{} = host, %PullRequest{} = pr, etag) do
    with {:ok, ctx} <- Client.context(host),
         {:ok, response} <-
           Client.send_request(
             ctx,
             :get,
             Client.pull_request_url(ctx, pr, []),
             Http.conditional(etag)
           ) do
      updated(ctx, pr, response)
    end
  end

  defp updated(_ctx, _pr, %{status: 304}), do: {:ok, :unchanged}

  defp updated(ctx, pr, response) do
    with {:ok, mr} <- Client.decode(ctx, response, Client.not_found(pr)),
         {:ok, current} <- pull_request_from(ctx, pr, mr) do
      {:ok, current, response.headers["etag"]}
    end
  end

  defp pull_request_from(ctx, pr, mr) do
    case mr["diff_refs"] do
      %{"head_sha" => head, "base_sha" => base} ->
        {:ok,
         %{
           pr
           | url: mr["web_url"],
             title: mr["title"],
             author: get_in(mr, ["author", "username"]),
             head_branch: mr["source_branch"],
             head_sha: head,
             # GitLab's diff is against the merge-base, which it names.
             base_sha: base,
             base_branch: mr["target_branch"],
             state: state(mr["state"])
         }}

      _preparing ->
        {:error,
         {:unexpected, ctx.host, "#{Http.pr_name(pr, "!")} has no diff yet; try again shortly"}}
    end
  end

  defp state("merged"), do: :merged
  defp state(state) when state in ["closed", "locked"], do: :closed
  defp state(_opened), do: :open

  @doc """
  The Changeset against the merge-base: each file with the lines of GitLab's own diff, so a
  Thread's line is the line GitLab shows. A file's text is read from GitLab when it is asked
  for (`Changeset.read`). A file with no diff is shown as binary, unless it was only renamed.
  A renamed file is one entry at its new path, whose old text is read from the old path.
  """
  @impl Akshually.Forge
  def changeset(%Host{} = host, %PullRequest{} = pr) do
    with {:ok, ctx} <- Client.context(host),
         {:ok, listed} <- Client.pages(ctx, Client.pull_request_url(ctx, pr, ["diffs"]), pr) do
      files = listed |> Enum.map(&file_diff/1) |> Enum.sort_by(& &1.path)
      read = reader(ctx, pr, listed)
      {:ok, Changeset.mark_generated(%Changeset{files: files, base: pr.base_sha, read: read})}
    end
  end

  # Reads a side of a file at the merge-base (old) or the head (new), from where the file is
  # on that side: a renamed file's old side is at its old path.
  defp reader(ctx, pr, listed) do
    paths = Map.new(listed, &{&1["new_path"], sides(&1)})
    revisions = %{old: pr.base_sha, new: pr.head_sha}

    fn side, path ->
      case paths[path][side] do
        nil -> ""
        file -> read_file(ctx, pr, file, revisions[side])
      end
    end
  end

  # Where a file's text is on each side.
  defp sides(%{"new_file" => true, "new_path" => path}), do: %{old: nil, new: path}
  defp sides(%{"deleted_file" => true, "old_path" => path}), do: %{old: path, new: nil}
  defp sides(%{"old_path" => old, "new_path" => new}), do: %{old: old, new: new}

  defp file_diff(%{"new_path" => path} = file) do
    diff = file["diff"] || ""

    %FileDiff{
      path: path,
      status: status(file),
      binary?: diff == "" and file["renamed_file"] != true,
      lines: Changeset.parse_patch(diff)
    }
  end

  defp status(%{"new_file" => true}), do: :added
  defp status(%{"deleted_file" => true}), do: :deleted
  defp status(_modified), do: :modified

  # The text of a file, or `{:error, message}` the reader of a Changeset passes on.
  defp read_file(ctx, pr, path, sha) do
    url =
      Client.project_url(ctx, pr, ["repository", "files", path, "raw"]) <>
        "?" <> URI.encode_query(ref: sha)

    ctx
    |> Client.send_request(:get, url, [])
    |> Http.file_text(path, &Client.failure(ctx, &1, {:not_found, "#{pr.repo}: #{path}"}))
  end

  @doc """
  The discussions on the diff, as Threads. General comments on the merge request aren't
  Threads and system notes aren't anyone's Comments. A Thread written on an older version of
  the diff is outdated. Every Thread is placed at the file's new path, as the Changeset has
  it, also on its old side.
  """
  @impl Akshually.Forge
  def threads(%Host{} = host, %PullRequest{} = pr) do
    with {:ok, ctx} <- Client.context(host),
         {:ok, discussions} <-
           Client.pages(ctx, Client.pull_request_url(ctx, pr, ["discussions"]), pr) do
      {:ok, Enum.flat_map(discussions, &List.wrap(remote_thread(&1, pr.head_sha)))}
    end
  end

  defp remote_thread(%{"id" => id, "notes" => notes}, head_sha) do
    notes = Enum.reject(notes, & &1["system"])

    with [first | _] <- notes,
         %{} = position <- first["position"],
         {:ok, anchor} <- anchor(position) do
      Map.merge(
        %RemoteThread{
          id: id,
          outdated: position["head_sha"] != head_sha,
          resolved_by: resolved_by(first, notes),
          comments:
            Enum.map(notes, &%RemoteThread.Comment{author: login(&1["author"]), body: &1["body"]})
        },
        anchor
      )
    else
      _not_on_the_diff -> nil
    end
  end

  # Who resolved it, if it is resolved: the first note that says so.
  defp resolved_by(%{"resolved" => true}, notes) do
    case Enum.find(notes, & &1["resolved"]) do
      %{"resolved_by" => user} -> login(user)
      _none -> nil
    end
  end

  defp resolved_by(_first, _notes), do: nil

  # Added lines have only a new line, removed ones only an old line, unchanged ones both;
  # a range ends on its `end`. An image's position is a point on it, the file as far as a
  # Thread goes.
  defp anchor(%{"position_type" => type, "new_path" => path}) when type != "text",
    do: {:ok, %{kind: :file, path: path}}

  defp anchor(%{"new_path" => path} = position) do
    {first, last} =
      case position["line_range"] do
        %{"start" => first, "end" => last} -> {first, last}
        _single -> {position, position}
      end

    case {last["old_line"], last["new_line"]} do
      {_old, new} when is_integer(new) ->
        {:ok, lines(path, :new, first["new_line"], new)}

      {old, nil} when is_integer(old) ->
        {:ok, lines(path, :old, first["old_line"], old)}

      {nil, nil} ->
        :error
    end
  end

  defp lines(path, side, first, last) do
    start = if is_integer(first) and first <= last, do: first, else: last
    %{kind: :lines, path: path, side: side, start_line: start, end_line: last}
  end

  # GitLab shows a deleted account as "ghost".
  defp login(%{"username" => login}), do: login
  defp login(_deleted), do: "ghost"

  @impl Akshually.Forge
  def viewer(%Host{} = host) do
    with {:ok, ctx} <- Client.context(host),
         {:ok, %{"username" => login}} <-
           Client.get_json(ctx, ctx.api <> "/user", Http.host_pr(host)) do
      {:ok, login}
    else
      {:ok, _other} -> {:error, {:unexpected, host, "GitLab answered no username"}}
      {:error, _reason} = error -> error
    end
  end

  @doc """
  Approving as GitLab's approval rules allow (approving again keeps an approval), requesting
  changes from GitLab 19.2 on someone else's Pull Request, feedback always.
  """
  @impl Akshually.Forge
  def verdicts(%Host{} = host, %PullRequest{} = pr, own?) do
    with {:ok, ctx} <- Client.context(host),
         {:ok, version} <- Client.version(ctx, pr),
         {:ok, approvals} <-
           Client.get_json(ctx, Client.pull_request_url(ctx, pr, ["approvals"]), pr) do
      approve =
        if approvals["user_can_approve"] == true or approvals["user_has_approved"] == true,
          do: [:approve],
          else: []

      changes =
        if version >= Publish.request_changes_since() and not own?,
          do: [:request_changes],
          else: []

      {:ok, approve ++ changes ++ [:feedback]}
    end
  end

  @doc """
  A draft note per new Thread, reply and the summary, then the approval, then bulk publish
  sends the draft notes with the reviewer state as one review. Everything that can be refused
  is checked before anything is sent: a push since `pr` was pinned, a Verdict or file comment
  this GitLab can't take, and draft notes the human left in the browser, which bulk publish
  would send too. A failure on the way deletes the draft notes and takes the approval back.
  """
  @impl Akshually.Forge
  defdelegate publish(host, pr, review), to: Publish
end
