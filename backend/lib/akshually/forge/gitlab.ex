defmodule Akshually.Forge.GitLab do
  @moduledoc """
  The GitLab adapter, for gitlab.com and self-hosted GitLab: REST v4 for merge requests, their
  diffs and discussions. It maps what GitLab answers to the Forge-neutral types of
  `Akshually.Forge`, where a merge request is a Pull Request; nothing of GitLab's shapes leaves
  this module. It is the Rust adapter, ported.
  """

  @behaviour Akshually.Forge

  require Logger

  alias Akshually.Changeset
  alias Akshually.Changeset.FileDiff
  alias Akshually.Forge.Credentials
  alias Akshually.Forge.Host
  alias Akshually.Forge.Http
  alias Akshually.Forge.PullRequest
  alias Akshually.Forge.RemoteThread
  alias Akshually.Forge.Review

  # GitLab's maximum page size.
  @page 100

  @typep context :: %{host: Host.t(), api: String.t(), token: String.t()}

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
    with {:ok, ctx} <- context(host),
         {:ok, mr} <- get_json(ctx, pull_request_url(ctx, pr, []), pr) do
      pull_request_from(ctx, pr, mr)
    end
  end

  @doc """
  The Pull Request as GitLab has it now, asked conditionally with `etag` where GitLab gave
  one (a 304 says nothing changed). The caller keeps the ETag, so the adapter holds no state.
  """
  @impl Akshually.Forge
  def update(%Host{} = host, %PullRequest{} = pr, etag) do
    with {:ok, ctx} <- context(host),
         {:ok, response} <-
           send_request(ctx, :get, pull_request_url(ctx, pr, []), Http.conditional(etag)) do
      updated(ctx, pr, response)
    end
  end

  defp updated(_ctx, _pr, %{status: 304}), do: {:ok, :unchanged}

  defp updated(ctx, pr, response) do
    with {:ok, mr} <- decode(ctx, response, not_found(pr)),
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
    with {:ok, ctx} <- context(host),
         {:ok, listed} <- pages(ctx, pull_request_url(ctx, pr, ["diffs"]), pr) do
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
      project_url(ctx, pr, ["repository", "files", path, "raw"]) <>
        "?" <> URI.encode_query(ref: sha)

    ctx
    |> send_request(:get, url, [])
    |> Http.file_text(path, &failure(ctx, &1, {:not_found, "#{pr.repo}: #{path}"}))
  end

  @doc """
  The discussions on the diff, as Threads. General comments on the merge request aren't
  Threads and system notes aren't anyone's Comments. A Thread written on an older version of
  the diff is outdated. Every Thread is placed at the file's new path, as the Changeset has
  it, also on its old side.
  """
  @impl Akshually.Forge
  def threads(%Host{} = host, %PullRequest{} = pr) do
    with {:ok, ctx} <- context(host),
         {:ok, discussions} <- pages(ctx, pull_request_url(ctx, pr, ["discussions"]), pr) do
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
    with {:ok, ctx} <- context(host),
         {:ok, %{"username" => login}} <- get_json(ctx, ctx.api <> "/user", Http.host_pr(host)) do
      {:ok, login}
    else
      {:ok, _other} -> {:error, {:unexpected, host, "GitLab answered no username"}}
      {:error, _reason} = error -> error
    end
  end

  # --- Publish ---

  # GitLab 19.2 took `reviewer_state` in bulk publish: before, the API can't request changes.
  @request_changes_since {19, 2}

  # GitLab took file comments (a `file` position) from 17.0.
  @file_comments_since {17, 0}

  @doc """
  Approving as GitLab's approval rules allow (approving again keeps an approval), requesting
  changes from GitLab 19.2 on someone else's Pull Request, feedback always.
  """
  @impl Akshually.Forge
  def verdicts(%Host{} = host, %PullRequest{} = pr, own?) do
    with {:ok, ctx} <- context(host),
         {:ok, version} <- version(ctx, pr),
         {:ok, approvals} <- get_json(ctx, pull_request_url(ctx, pr, ["approvals"]), pr) do
      approve =
        if approvals["user_can_approve"] == true or approvals["user_has_approved"] == true,
          do: [:approve],
          else: []

      changes =
        if version >= @request_changes_since and not own?, do: [:request_changes], else: []

      {:ok, approve ++ changes ++ [:feedback]}
    end
  end

  # GitLab's version, as `{major, minor}`.
  defp version(ctx, pr) do
    with {:ok, %{"version" => version}} <- get_json(ctx, ctx.api <> "/version", pr),
         [major, minor | _] <- String.split(version, [".", "-"]),
         {major, ""} <- Integer.parse(major),
         {minor, ""} <- Integer.parse(minor) do
      {:ok, {major, minor}}
    else
      {:error, _reason} = error -> error
      _other -> {:error, {:unexpected, ctx.host, "GitLab answered no version"}}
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
  def publish(%Host{} = host, %PullRequest{} = pr, %Review{} = review) do
    with {:ok, ctx} <- context(host),
         {:ok, mr} <- get_json(ctx, pull_request_url(ctx, pr, []), pr),
         {:ok, refs} <- diff_refs(ctx, pr, mr),
         :ok <- not_moved(pr, refs),
         {:ok, version} <- version(ctx, pr),
         :ok <- takes_verdict(ctx, review, version),
         :ok <- none_left_in_browser(ctx, pr),
         {:ok, notes} <- notes(ctx, pr, review, refs, version),
         {:ok, approve?} <- approve?(ctx, pr, review) do
      sending = %{
        notes: notes,
        approve_at: if(approve?, do: refs["head_sha"]),
        reviewer_state: reviewer_state(review.verdict, version),
        resolutions: resolutions(review)
      }

      with :ok <- send_review(ctx, pr, sending), do: {:ok, mr["web_url"]}
    end
  end

  defp diff_refs(ctx, pr, mr) do
    case mr["diff_refs"] do
      %{"head_sha" => _head} = refs ->
        {:ok, refs}

      _preparing ->
        {:error,
         {:unexpected, ctx.host, "#{Http.pr_name(pr, "!")} has no diff yet; try again shortly"}}
    end
  end

  defp not_moved(pr, %{"head_sha" => head}) do
    if head == pr.head_sha, do: :ok, else: {:error, {:moved, Http.pr_name(pr, "!")}}
  end

  defp takes_verdict(ctx, %{verdict: :request_changes}, version)
       when version < @request_changes_since,
       do: {:error, {:unsupported, ctx.host, "request changes before GitLab 19.2"}}

  defp takes_verdict(_ctx, _review, _version), do: :ok

  defp none_left_in_browser(ctx, pr) do
    with {:ok, left} <- get_json(ctx, pull_request_url(ctx, pr, ["draft_notes"]), pr) do
      if left == [],
        do: :ok,
        else: {:error, {:drafts_in_browser, Http.pr_name(pr, "!"), length(left)}}
    end
  end

  # The draft notes to create: the summary first, as a general comment, so the review reads in
  # order; then new Threads, then replies.
  defp notes(ctx, pr, review, refs, version) do
    summary = if review.body == "", do: [], else: [%{"note" => review.body}]

    with {:ok, threads} <- new_threads(ctx, pr, review.comments, refs, version) do
      replies = for reply <- review.replies, do: reply_note(reply, review.resolve)

      {:ok, summary ++ threads ++ replies}
    end
  end

  # A reply resolves its Thread as it is published, when the Thread is to be Resolved.
  defp reply_note(reply, resolve) do
    note = %{"note" => reply.body, "in_reply_to_discussion_id" => reply.thread}
    if reply.thread in resolve, do: Map.put(note, "resolve_discussion", true), else: note
  end

  # The Resolved changes beyond what the replies do: `{thread, resolved?}`.
  defp resolutions(review) do
    replied = MapSet.new(review.replies, & &1.thread)

    for(thread <- review.resolve, thread not in replied, do: {thread, true}) ++
      for thread <- review.reopen, do: {thread, false}
  end

  # After the draft notes and before the approval, so a refusal leaves little to undo.
  defp set_resolved(ctx, pr, resolutions, done) do
    Enum.reduce_while(resolutions, {:ok, done}, fn {thread, resolved?}, {:ok, done} ->
      url = pull_request_url(ctx, pr, ["discussions", thread])

      case write(ctx, :put, url, %{"resolved" => resolved?}, pr) do
        {:ok, _response} ->
          {:cont, {:ok, %{done | resolved: done.resolved ++ [{thread, resolved?}]}}}

        {:error, reason} ->
          {:halt, {:error, reason, done}}
      end
    end)
  end

  defp new_threads(_ctx, _pr, [], _refs, _version), do: {:ok, []}

  defp new_threads(ctx, pr, comments, refs, version) do
    with {:ok, diffs} <- pages(ctx, pull_request_url(ctx, pr, ["diffs"]), pr) do
      comments
      |> Enum.reduce_while({:ok, []}, &add_thread(&1, &2, ctx, refs, diffs, version))
      |> case do
        {:ok, done} -> {:ok, Enum.reverse(done)}
        error -> error
      end
    end
  end

  defp add_thread(comment, {:ok, done}, ctx, refs, diffs, version) do
    case new_thread(ctx, comment, refs, diffs, version) do
      {:ok, note} -> {:cont, {:ok, [note | done]}}
      {:error, _reason} = error -> {:halt, error}
    end
  end

  # The draft note opening a new Thread for `comment`, positioned on the merge request's
  # version `refs` through its `diffs`. A Thread is on the file's new path, which is where the
  # Changeset has it also for a renamed file, and a deleted file has the same on both.
  defp new_thread(ctx, comment, refs, diffs, version) do
    {path, side} =
      case comment.anchor do
        %{kind: :lines, path: path, side: side} -> {path, side}
        %{kind: :file, path: path} -> {path, nil}
      end

    case Enum.find(diffs, &on_file?(&1, path, side)) do
      nil ->
        {:error, {:unexpected, ctx.host, "#{path} isn't in the Pull Request's diff"}}

      diff ->
        position = %{
          "base_sha" => refs["base_sha"],
          "start_sha" => refs["start_sha"],
          "head_sha" => refs["head_sha"],
          "old_path" => diff["old_path"],
          "new_path" => diff["new_path"]
        }

        place(ctx, comment, diff, position, version)
    end
  end

  defp on_file?(diff, path, side) do
    diff["new_path"] == path and
      case side do
        :old -> diff["new_file"] != true
        :new -> diff["deleted_file"] != true
        nil -> true
      end
  end

  defp place(ctx, %{anchor: %{kind: :file}} = comment, _diff, position, version) do
    if version < @file_comments_since do
      {:error, {:unsupported, ctx.host, "comment on a whole file before GitLab 17.0"}}
    else
      {:ok, %{"note" => comment.body, "position" => Map.put(position, "position_type", "file")}}
    end
  end

  defp place(_ctx, %{anchor: anchor} = comment, diff, position, _version) do
    %{side: side, start: first, end: last} = anchor
    position = Map.put(position, "position_type", "text")

    # The note sits on the last line; a range also names its first.
    last_line = locate(diff["diff"], side, last)
    position = put_lines(position, last_line)

    position =
      if first < last do
        first_line = locate(diff["diff"], side, first)

        Map.put(position, "line_range", %{
          "start" => range_end(diff, first_line),
          "end" => range_end(diff, last_line)
        })
      else
        position
      end

    # GitLab's suggestion replaces the commented line and the given number above it.
    note =
      case {comment.suggestion, side} do
        {code, :new} when is_binary(code) ->
          Review.with_suggestion(
            comment.body,
            "suggestion:-#{last - first}+0",
            code
          )

        _no_suggestion ->
          comment.body
      end

    {:ok, %{"note" => note, "position" => position}}
  end

  defp put_lines(position, line) do
    position
    |> put_unless_nil("old_line", old_line(line))
    |> put_unless_nil("new_line", new_line(line))
  end

  defp put_unless_nil(map, _key, nil), do: map
  defp put_unless_nil(map, key, value), do: Map.put(map, key, value)

  # Added lines have no old line, removed ones no new line.
  defp old_line(%{kind: :new}), do: nil
  defp old_line(%{old: old}), do: old

  defp new_line(%{kind: :old}), do: nil
  defp new_line(%{new: new}), do: new

  # `line` as one end of a position's `line_range`.
  defp range_end(diff, line) do
    %{
      "line_code" => line_code(diff, line),
      "type" => line.kind && Atom.to_string(line.kind),
      "old_line" => old_line(line),
      "new_line" => new_line(line)
    }
  end

  # GitLab's name for a line of the diff: the SHA-1 of the file's path, then its old and new
  # numbers.
  defp line_code(diff, line) do
    digest = :crypto.hash(:sha, diff["new_path"]) |> Base.encode16(case: :lower)
    "#{digest}_#{line.old}_#{line.new}"
  end

  # Line `line` on `side` of a file's diff: in a hunk as the diff has it, else an unchanged
  # line shifted by the lines added and removed before it. `kind` is `:new` for an added
  # line, `:old` for a removed one, none for an unchanged one. An added line has no old line,
  # and a removed one no new line: there, `old` and `new` are the numbers GitLab's line code
  # counts.
  defp locate(diff, side, line) do
    start = %{old: 0, new: 0, shift: 0}

    case diff |> String.split("\n") |> Enum.reduce_while(start, &step(&1, &2, side, line)) do
      {:found, found} -> found
      %{shift: shift} -> unchanged(side, line, shift)
    end
  end

  defp unchanged(:old, line, shift), do: %{kind: nil, old: line, new: max(line + shift, 0)}
  defp unchanged(:new, line, shift), do: %{kind: nil, old: max(line - shift, 0), new: line}

  @hunk ~r/^@@ -(?<os>\d+)(?:,(?<ol>\d+))? \+(?<ns>\d+)(?:,(?<nl>\d+))? @@/

  defp step("@@ " <> _ = header, state, side, line) do
    case Regex.named_captures(@hunk, header) do
      nil ->
        {:cont, state}

      %{"os" => os, "ol" => ol, "ns" => ns, "nl" => nl} ->
        [os, ol, ns, nl] = Enum.map([os, ol, ns, nl], &count/1)
        # A side without lines names the line before the hunk.
        old_first = if ol == 0, do: os + 1, else: os
        new_first = if nl == 0, do: ns + 1, else: ns

        if line < on(side, old_first, new_first) do
          {:halt, state}
        else
          {:cont, %{old: os, new: ns, shift: new_first + nl - (old_first + ol)}}
        end
    end
  end

  defp step(text, %{old: old, new: new} = state, side, line) do
    at? = on(side, old, new) == line

    case {String.first(text), at?} do
      {" ", true} -> {:halt, {:found, %{kind: nil, old: old, new: new}}}
      {"-", true} when side == :old -> {:halt, {:found, %{kind: :old, old: old, new: new}}}
      {"+", true} when side == :new -> {:halt, {:found, %{kind: :new, old: old, new: new}}}
      {" ", _} -> {:cont, %{state | old: old + 1, new: new + 1}}
      {"-", _} -> {:cont, %{state | old: old + 1}}
      {"+", _} -> {:cont, %{state | new: new + 1}}
      # `\ No newline at end of file`, or the end.
      _other -> {:cont, state}
    end
  end

  defp count(""), do: 1
  defp count(number), do: String.to_integer(number)

  defp on(:old, old, _new), do: old
  defp on(:new, _old, new), do: new

  # Approving again would be refused; the approval stands.
  defp approve?(_ctx, _pr, %{verdict: verdict}) when verdict != :approve, do: {:ok, false}

  defp approve?(ctx, pr, _review) do
    with {:ok, approvals} <- get_json(ctx, pull_request_url(ctx, pr, ["approvals"]), pr),
         do: {:ok, approvals["user_has_approved"] != true}
  end

  defp reviewer_state(:request_changes, _version), do: "requested_changes"

  defp reviewer_state(:feedback, version) when version >= @request_changes_since,
    do: "reviewed"

  # Approving sets the reviewer state itself.
  defp reviewer_state(_verdict, _version), do: nil

  # Creates the draft notes, approves, then bulk publishes the draft notes with the reviewer
  # state; a failure undoes what was sent.
  defp send_review(ctx, pr, sending) do
    done = %{notes: [], approved: false, resolved: []}

    with {:ok, done} <- create_notes(ctx, pr, sending.notes, done),
         {:ok, done} <- set_resolved(ctx, pr, sending.resolutions, done),
         {:ok, done} <- approve(ctx, pr, sending.approve_at, done),
         :ok <- bulk_publish(ctx, pr, sending.reviewer_state, done) do
      :ok
    else
      {:error, reason, done} ->
        undo(ctx, pr, done)
        {:error, reason}
    end
  end

  defp create_notes(ctx, pr, notes, done) do
    url = pull_request_url(ctx, pr, ["draft_notes"])

    Enum.reduce_while(notes, {:ok, done}, fn note, {:ok, done} ->
      case post_json(ctx, url, note, pr) do
        {:ok, %{"id" => id}} -> {:cont, {:ok, %{done | notes: done.notes ++ [id]}}}
        {:ok, _other} -> {:halt, {:error, no_id(ctx), done}}
        {:error, reason} -> {:halt, {:error, reason, done}}
      end
    end)
  end

  defp no_id(ctx), do: {:unexpected, ctx.host, "GitLab answered no id for a draft note"}

  # At the head reviewed: GitLab refuses it if another push came meanwhile.
  defp approve(_ctx, _pr, nil, done), do: {:ok, done}

  defp approve(ctx, pr, head, done) do
    case write(ctx, :post, pull_request_url(ctx, pr, ["approve"]), %{"sha" => head}, pr) do
      {:ok, _response} -> {:ok, %{done | approved: true}}
      {:error, reason} -> {:error, reason, done}
    end
  end

  defp bulk_publish(_ctx, _pr, _state, %{notes: []}), do: :ok

  defp bulk_publish(ctx, pr, state, done) do
    body = if state, do: %{"reviewer_state" => state}, else: %{}

    case write(ctx, :post, pull_request_url(ctx, pr, ["draft_notes", "bulk_publish"]), body, pr) do
      {:ok, _response} ->
        :ok

      {:error, reason} ->
        # Bulk publish may have gone through with its answer lost: undoing would unapprove a
        # review that went out, and a retry would post it twice. Publish checked that no draft
        # notes were left before; none now means they went out. One GitLab can't say about is
        # taken to have failed, as before asking.
        if Akshually.Forge.may_have_gone_through?(reason) and none_left?(ctx, pr),
          do: :ok,
          else: {:error, reason, done}
    end
  end

  defp none_left?(ctx, pr),
    do: match?({:ok, []}, get_json(ctx, pull_request_url(ctx, pr, ["draft_notes"]), pr))

  # Best effort: the error that stopped Publish is the one to report.
  defp undo(ctx, pr, done) do
    for id <- done.notes do
      ctx
      |> write(:delete, pull_request_url(ctx, pr, ["draft_notes", to_string(id)]), nil, pr)
      |> warn_unless_done("delete the draft note #{id}")
    end

    for {thread, resolved?} <- done.resolved do
      ctx
      |> write(
        :put,
        pull_request_url(ctx, pr, ["discussions", thread]),
        %{"resolved" => not resolved?},
        pr
      )
      |> warn_unless_done("take back the Resolved change of #{thread}")
    end

    if done.approved do
      ctx
      |> write(:post, pull_request_url(ctx, pr, ["unapprove"]), %{}, pr)
      |> warn_unless_done("take back the approval")
    end

    :ok
  end

  defp warn_unless_done({:ok, _response}, _what), do: :ok

  defp warn_unless_done({:error, reason}, what),
    do: Logger.warning("can't #{what}: #{Akshually.Forge.error_message(reason)}")

  defp post_json(ctx, url, body, pr) do
    with {:ok, response} <- write(ctx, :post, url, body, pr),
         do: decode(ctx, response, not_found(pr))
  end

  # A request that changes something: any 2xx is done, whatever the body.
  defp write(ctx, method, url, json, pr) do
    with {:ok, response} <- send_request(ctx, method, url, [], json) do
      if response.status in 200..299,
        do: {:ok, response},
        else: {:error, failure(ctx, response, not_found(pr))}
    end
  end

  # --- requests ---

  @spec context(Host.t()) :: {:ok, context()} | {:error, Akshually.Forge.reason()}
  defp context(%Host{} = host) do
    sources = Credentials.from_env()

    case Credentials.gitlab_token(host, sources) do
      {:ok, token} -> {:ok, %{host: host, api: api_base(host), token: token}}
      {:error, :cli_not_found} -> {:error, {:cli_not_found, host, sources.config}}
      {:error, :none} -> {:error, {:no_credentials, host, sources.config}}
    end
  end

  defp api_base(%Host{api_base: base}) when is_binary(base), do: String.trim_trailing(base, "/")
  defp api_base(%Host{host: host}), do: "https://#{host}/api/v4"

  # `projects/:id/...` with the project's path as its id, its slashes encoded; so is a file's
  # path under `repository/files`.
  defp project_url(ctx, pr, segments) do
    path = Enum.map_join([pr.repo | segments], "/", &encode/1)
    ctx.api <> "/projects/" <> path
  end

  defp pull_request_url(ctx, pr, rest),
    do: project_url(ctx, pr, ["merge_requests", to_string(pr.number)] ++ rest)

  defp encode(segment), do: URI.encode(segment, &URI.char_unreserved?/1)

  defp not_found(pr), do: {:not_found, Http.pr_name(pr, "!")}

  defp send_request(ctx, method, url, headers, json \\ nil) do
    # Every token goes as a Bearer token: glab may hold an OAuth token, which needs one, and
    # personal access tokens work either way.
    headers =
      [{"authorization", "Bearer " <> ctx.token}, {"accept", "application/json"}]
      |> Map.new()
      |> Map.merge(Map.new(headers))
      |> Map.to_list()

    Http.request(ctx.host, method, url, headers, json)
  end

  defp get_json(ctx, url, pr) do
    with {:ok, response} <- send_request(ctx, :get, url, []),
         do: decode(ctx, response, not_found(pr))
  end

  # Every page of the list at `url`, following GitLab's `x-next-page` header, on this API only
  # so the token stays on this host.
  defp pages(ctx, url, pr, page \\ "1", acc \\ []) do
    separator = if String.contains?(url, "?"), do: "&", else: "?"
    next = url <> separator <> URI.encode_query(per_page: @page, page: page)

    with {:ok, response} <- send_request(ctx, :get, next, []),
         {:ok, items} when is_list(items) <- decode(ctx, response, not_found(pr)) do
      case response.headers["x-next-page"] |> to_string() |> String.trim() do
        following when following not in ["", page] -> pages(ctx, url, pr, following, acc ++ items)
        _last -> {:ok, acc ++ items}
      end
    else
      {:ok, _not_a_list} -> {:error, {:unexpected, ctx.host, "a page that is not a list"}}
      {:error, _reason} = error -> error
    end
  end

  defp decode(ctx, response, missing),
    do: Http.decode(ctx.host, response, missing, &error_message/1)

  defp failure(ctx, response, missing),
    do: Http.failure(ctx.host, response, missing, &error_message/1)

  # GitLab answers `message` or `error`, and a `message` may be an object of field errors.
  defp error_message(body) do
    case Jason.decode(body) do
      {:ok, %{"message" => message}} -> text(message)
      {:ok, %{"error" => message}} -> text(message)
      _other -> body
    end
  end

  defp text(message) when is_binary(message), do: message
  defp text(message), do: Jason.encode!(message)
end
