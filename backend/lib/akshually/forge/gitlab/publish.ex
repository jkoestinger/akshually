defmodule Akshually.Forge.GitLab.Publish do
  @moduledoc """
  Publishes a finished Review to GitLab: creates draft notes for the summary, new Threads and
  replies, applies Resolved changes, approves when asked, and bulk-publishes the draft notes
  as one review. Checks preconditions before writing and undoes partial work on failure.
  """

  require Logger

  alias Akshually.Changeset
  alias Akshually.Forge
  alias Akshually.Forge.GitLab.Client
  alias Akshually.Forge.Host
  alias Akshually.Forge.Http
  alias Akshually.Forge.PullRequest
  alias Akshually.Forge.Review

  # GitLab 19.2 took `reviewer_state` in bulk publish: before, the API can't request changes.
  @request_changes_since {19, 2}

  # GitLab took file comments (a `file` position) from 17.0.
  @file_comments_since {17, 0}

  @doc """
  The GitLab version `{major, minor}` from which bulk publish accepts `reviewer_state` for
  requesting changes.
  """
  @spec request_changes_since() :: {pos_integer(), non_neg_integer()}
  def request_changes_since, do: @request_changes_since

  @doc """
  Publishes `review` to `pr` on `host` as one GitLab review and returns the merge request's
  web URL. Checks that `pr` has not moved, that GitLab supports the Verdict and Anchors, and
  that no draft notes were left in the browser before writing anything.
  """
  @spec publish(Host.t(), PullRequest.t(), Review.t()) ::
          {:ok, String.t()} | {:error, Forge.reason()}
  def publish(%Host{} = host, %PullRequest{} = pr, %Review{} = review) do
    with {:ok, ctx} <- Client.context(host),
         {:ok, mr} <- Client.get_json(ctx, Client.pull_request_url(ctx, pr, []), pr),
         {:ok, refs} <- diff_refs(ctx, pr, mr),
         :ok <- not_moved(pr, refs),
         {:ok, version} <- Client.version(ctx, pr),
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
    with {:ok, left} <-
           Client.get_json(ctx, Client.pull_request_url(ctx, pr, ["draft_notes"]), pr) do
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
      url = Client.pull_request_url(ctx, pr, ["discussions", thread])

      case Client.write(ctx, :put, url, %{"resolved" => resolved?}, pr) do
        {:ok, _response} ->
          {:cont, {:ok, %{done | resolved: done.resolved ++ [{thread, resolved?}]}}}

        {:error, reason} ->
          {:halt, {:error, reason, done}}
      end
    end)
  end

  defp new_threads(_ctx, _pr, [], _refs, _version), do: {:ok, []}

  defp new_threads(ctx, pr, comments, refs, version) do
    with {:ok, diffs} <- Client.pages(ctx, Client.pull_request_url(ctx, pr, ["diffs"]), pr) do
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

  defp step("@@ " <> _ = header, state, side, line) do
    case Changeset.hunk_header(header) do
      :error ->
        {:cont, state}

      {:ok,
       %{
         old_start: old_start,
         old_count: old_count,
         new_start: new_start,
         new_count: new_count
       }} ->
        # A side without lines names the line before the hunk.
        old_first = if old_count == 0, do: old_start + 1, else: old_start
        new_first = if new_count == 0, do: new_start + 1, else: new_start

        if line < on(side, old_first, new_first) do
          {:halt, state}
        else
          {:cont,
           %{
             old: old_start,
             new: new_start,
             shift: new_first + new_count - (old_first + old_count)
           }}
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

  defp on(:old, old, _new), do: old
  defp on(:new, _old, new), do: new

  # Approving again would be refused; the approval stands.
  defp approve?(_ctx, _pr, %{verdict: verdict}) when verdict != :approve, do: {:ok, false}

  defp approve?(ctx, pr, _review) do
    with {:ok, approvals} <-
           Client.get_json(ctx, Client.pull_request_url(ctx, pr, ["approvals"]), pr),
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
    url = Client.pull_request_url(ctx, pr, ["draft_notes"])

    Enum.reduce_while(notes, {:ok, done}, fn note, {:ok, done} ->
      case Client.post_json(ctx, url, note, pr) do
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
    url = Client.pull_request_url(ctx, pr, ["approve"])

    case Client.write(ctx, :post, url, %{"sha" => head}, pr) do
      {:ok, _response} -> {:ok, %{done | approved: true}}
      {:error, reason} -> {:error, reason, done}
    end
  end

  defp bulk_publish(_ctx, _pr, _state, %{notes: []}), do: :ok

  defp bulk_publish(ctx, pr, state, done) do
    body = if state, do: %{"reviewer_state" => state}, else: %{}
    url = Client.pull_request_url(ctx, pr, ["draft_notes", "bulk_publish"])

    case Client.write(ctx, :post, url, body, pr) do
      {:ok, _response} ->
        :ok

      {:error, reason} ->
        # Bulk publish may have gone through with its answer lost: undoing would unapprove a
        # review that went out, and a retry would post it twice. Publish checked that no draft
        # notes were left before; none now means they went out. One GitLab can't say about is
        # taken to have failed, as before asking.
        if Forge.may_have_gone_through?(reason) and none_left?(ctx, pr),
          do: :ok,
          else: {:error, reason, done}
    end
  end

  defp none_left?(ctx, pr),
    do:
      match?(
        {:ok, []},
        Client.get_json(ctx, Client.pull_request_url(ctx, pr, ["draft_notes"]), pr)
      )

  # Best effort: the error that stopped Publish is the one to report.
  defp undo(ctx, pr, done) do
    for id <- done.notes do
      url = Client.pull_request_url(ctx, pr, ["draft_notes", to_string(id)])

      ctx
      |> Client.write(:delete, url, nil, pr)
      |> warn_unless_done("delete the draft note #{id}")
    end

    for {thread, resolved?} <- done.resolved do
      url = Client.pull_request_url(ctx, pr, ["discussions", thread])

      ctx
      |> Client.write(:put, url, %{"resolved" => not resolved?}, pr)
      |> warn_unless_done("take back the Resolved change of #{thread}")
    end

    if done.approved do
      ctx
      |> Client.write(:post, Client.pull_request_url(ctx, pr, ["unapprove"]), %{}, pr)
      |> warn_unless_done("take back the approval")
    end

    :ok
  end

  defp warn_unless_done({:ok, _response}, _what), do: :ok

  defp warn_unless_done({:error, reason}, what),
    do: Logger.warning("can't #{what}: #{Forge.error_message(reason)}")
end
