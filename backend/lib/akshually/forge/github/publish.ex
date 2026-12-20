defmodule Akshually.Forge.GitHub.Publish do
  @moduledoc """
  Publishes a finished Review to GitHub via GraphQL: creates a pending review at the pinned
  head commit, adds new Threads, replies and Resolved changes, submits with the Verdict, and
  undoes partial work if anything fails before submission.
  """

  require Logger

  alias Akshually.Forge
  alias Akshually.Forge.GitHub.Client
  alias Akshually.Forge.Host
  alias Akshually.Forge.Http
  alias Akshually.Forge.PullRequest
  alias Akshually.Forge.Review

  @pull_request_id_query """
  query($owner: String!, $repo: String!, $number: Int!) {
    repository(owner: $owner, name: $repo) { pullRequest(number: $number) { id headRefOid } }
  }
  """

  @start_review """
  mutation($input: AddPullRequestReviewInput!) {
    addPullRequestReview(input: $input) { pullRequestReview { id } }
  }
  """

  @add_thread """
  mutation($input: AddPullRequestReviewThreadInput!) {
    addPullRequestReviewThread(input: $input) { thread { id } }
  }
  """

  @add_reply """
  mutation($input: AddPullRequestReviewThreadReplyInput!) {
    addPullRequestReviewThreadReply(input: $input) { comment { id } }
  }
  """

  @submit_review """
  mutation($input: SubmitPullRequestReviewInput!) {
    submitPullRequestReview(input: $input) { pullRequestReview { url } }
  }
  """

  @review_state_query """
  query($id: ID!) {
    node(id: $id) { ... on PullRequestReview { state url } }
  }
  """

  @delete_review """
  mutation($input: DeletePullRequestReviewInput!) {
    deletePullRequestReview(input: $input) { pullRequestReview { id } }
  }
  """

  @resolve_thread """
  mutation($input: ResolveReviewThreadInput!) {
    resolveReviewThread(input: $input) { thread { id } }
  }
  """

  @unresolve_thread """
  mutation($input: UnresolveReviewThreadInput!) {
    unresolveReviewThread(input: $input) { thread { id } }
  }
  """

  @doc """
  Publishes `review` to `pr` on `host` as a single GitHub review and returns its URL. Refuses
  with `{:moved, name}` if new commits arrived since `pr` was pinned, and deletes the pending
  review (and reverts Resolved changes) on failure.
  """
  @spec publish(Host.t(), PullRequest.t(), Review.t()) ::
          {:ok, String.t()} | {:error, Forge.reason()}
  def publish(%Host{} = host, %PullRequest{} = pr, %Review{} = review) do
    with {:ok, ctx} <- Client.context(host),
         {:ok, pr_id} <- pull_request_id(ctx, pr),
         {:ok, review_id} <- start_review(ctx, pr_id, pr) do
      case fill_and_submit(ctx, review_id, review) do
        {:ok, url} -> {:ok, url}
        {:error, reason, done} -> undo(ctx, review_id, reason, done)
      end
    end
  end

  # What the Threads and replies and then the Verdict do, with the Resolved changes made on
  # the way (`{thread, resolved?}`) when it fails, to be undone.
  defp fill_and_submit(ctx, review_id, review) do
    with :ok <- fill(ctx, review_id, review) |> no_changes_yet(),
         {:ok, done} <- set_resolved(ctx, review) do
      case submit(ctx, review_id, review) do
        {:ok, url} -> {:ok, url}
        {:error, reason} -> {:error, reason, done}
      end
    end
  end

  defp no_changes_yet(:ok), do: :ok
  defp no_changes_yet({:error, reason}), do: {:error, reason, []}

  # Each Thread to resolve, then each to reopen; stops at the first that fails.
  defp set_resolved(ctx, review) do
    changes = Enum.map(review.resolve, &{&1, true}) ++ Enum.map(review.reopen, &{&1, false})

    Enum.reduce_while(changes, {:ok, []}, fn {thread, resolved?}, {:ok, done} ->
      case set_resolved(ctx, thread, resolved?) do
        :ok -> {:cont, {:ok, [{thread, resolved?} | done]}}
        {:error, reason} -> {:halt, {:error, reason, done}}
      end
    end)
  end

  defp set_resolved(ctx, thread, resolved?) do
    {mutation, field} =
      if resolved?,
        do: {@resolve_thread, "resolveReviewThread"},
        else: {@unresolve_thread, "unresolveReviewThread"}

    with {:ok, data} <- Client.graphql(ctx, mutation, %{"input" => %{"threadId" => thread}}),
         {:ok, _id} <- Client.string_at(ctx, data, [field, "thread", "id"]) do
      :ok
    end
  end

  # The submit may have gone through with its answer lost: deleting would take back a review
  # that went out, and undoing the Resolved changes would undo what it sent. Ask; only a
  # review still pending failed, and is deleted with the Resolved changes made taken back
  # (best effort: the error that stopped Publish is the one to report).
  defp undo(ctx, review_id, reason, done) do
    case Forge.may_have_gone_through?(reason) && submitted_url(ctx, review_id) do
      {:ok, url} ->
        {:ok, url}

      _failed ->
        Enum.each(done, &take_back(ctx, &1))

        with {:error, failed} <-
               Client.graphql(ctx, @delete_review, %{
                 "input" => %{"pullRequestReviewId" => review_id}
               }) do
          Logger.warning(
            "can't delete the pending review #{review_id}: #{Forge.error_message(failed)}"
          )
        end

        {:error, reason}
    end
  end

  defp take_back(ctx, {thread, resolved?}) do
    with {:error, failed} <- set_resolved(ctx, thread, not resolved?) do
      Logger.warning(
        "can't take back the Resolved change of #{thread}: #{Forge.error_message(failed)}"
      )
    end
  end

  defp pull_request_id(ctx, pr) do
    [owner, repo] = String.split(pr.repo, "/", parts: 2)
    variables = %{"owner" => owner, "repo" => repo, "number" => pr.number}

    with {:ok, data} <- Client.graphql(ctx, @pull_request_id_query, variables),
         %{"id" => id, "headRefOid" => head} <- get_in(data, ["repository", "pullRequest"]) do
      # GitHub would take the review against the old head, its Threads on lines that moved:
      # refuse, so the human reloads first.
      if head == pr.head_sha, do: {:ok, id}, else: {:error, {:moved, Http.pr_name(pr, "#")}}
    else
      {:error, _reason} = error -> error
      _missing -> {:error, {:not_found, Http.pr_name(pr, "#")}}
    end
  end

  defp start_review(ctx, pr_id, pr) do
    input = %{"pullRequestId" => pr_id, "commitOID" => pr.head_sha}

    with {:ok, data} <- Client.graphql(ctx, @start_review, %{"input" => input}) do
      Client.string_at(ctx, data, ["addPullRequestReview", "pullRequestReview", "id"])
    end
  end

  # Each new Thread, then each reply, into the pending review.
  defp fill(ctx, review_id, review) do
    threads = Enum.map(review.comments, &{@add_thread, &1})
    replies = Enum.map(review.replies, &{@add_reply, &1})

    Enum.reduce_while(threads ++ replies, :ok, fn {mutation, item}, :ok ->
      {input, path} = fill_input(mutation, review_id, item)

      with {:ok, data} <- Client.graphql(ctx, mutation, %{"input" => input}),
           {:ok, _id} <- Client.string_at(ctx, data, path) do
        {:cont, :ok}
      else
        {:error, _reason} = error -> {:halt, error}
      end
    end)
  end

  defp fill_input(@add_thread, review_id, %Review.Comment{} = comment) do
    base =
      case comment.anchor do
        %{kind: :lines, path: path, side: side, start: first, end: last} ->
          side = if side == :old, do: "LEFT", else: "RIGHT"
          lines = %{"path" => path, "subjectType" => "LINE", "line" => last, "side" => side}

          if first < last,
            do: Map.merge(lines, %{"startLine" => first, "startSide" => side}),
            else: lines

        %{kind: :file, path: path} ->
          %{"path" => path, "subjectType" => "FILE"}
      end

    body =
      case comment.suggestion do
        nil -> comment.body
        code -> Review.with_suggestion(comment.body, "suggestion", code)
      end

    input = Map.merge(base, %{"pullRequestReviewId" => review_id, "body" => body})
    {input, ["addPullRequestReviewThread", "thread", "id"]}
  end

  defp fill_input(@add_reply, review_id, %Review.Reply{} = reply) do
    input = %{
      "pullRequestReviewId" => review_id,
      "pullRequestReviewThreadId" => reply.thread,
      "body" => reply.body
    }

    {input, ["addPullRequestReviewThreadReply", "comment", "id"]}
  end

  defp submit(ctx, review_id, review) do
    # akshually's feedback is GitHub's "Comment".
    event =
      case review.verdict do
        :approve -> "APPROVE"
        :request_changes -> "REQUEST_CHANGES"
        :feedback -> "COMMENT"
      end

    input = %{"pullRequestReviewId" => review_id, "event" => event, "body" => review.body}

    with {:ok, data} <- Client.graphql(ctx, @submit_review, %{"input" => input}) do
      Client.string_at(ctx, data, ["submitPullRequestReview", "pullRequestReview", "url"])
    end
  end

  # The web page of the review if it was submitted; `nil` while it is pending or unknown.
  defp submitted_url(ctx, review_id) do
    with {:ok, data} <- Client.graphql(ctx, @review_state_query, %{"id" => review_id}),
         %{"state" => state, "url" => url} when state != "PENDING" and is_binary(url) <-
           data["node"] do
      {:ok, url}
    else
      _pending_or_unknown -> nil
    end
  end
end
