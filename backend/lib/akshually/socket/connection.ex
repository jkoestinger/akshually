defmodule Akshually.Socket.Connection do
  @moduledoc """
  Serves one CLI connection: reads its one request, calls the `Akshually.Reviewing` domain
  and writes the reply.

  A `review` call is the one request that waits. While it does, the connection is watched:
  a CLI that goes away stops the wait, and the outcome counts as delivered only once the
  CLI acknowledges it on the same connection, so what it never printed goes to the next
  `review` call.
  """

  alias Akshually.PubSub
  alias Akshually.Reviewing
  alias Akshually.Reviewing.Session
  alias Akshually.Shell
  alias Akshually.Socket
  alias Akshually.Socket.ShellLink

  @version Socket.version()

  # A CLI sends its request the moment it connects; one that doesn't is not a CLI.
  @request_timeout 10_000

  @typep reply :: {:ok, map()} | {:error, atom(), String.t()}

  @doc """
  Serves `socket`, which this process owns, and closes it. Returns when the request is
  answered, or, for `review`, when the outcome is acknowledged or the CLI hangs up.
  """
  @spec serve(:gen_tcp.socket()) :: :ok
  def serve(socket) do
    case read_line(socket, "") do
      {:ok, line, _rest} -> line |> decode() |> dispatch(socket)
      {:error, _closed_or_silent} -> :ok
    end

    :gen_tcp.close(socket)
    :ok
  end

  defp decode(line) do
    case Jason.decode(line) do
      {:ok, %{"v" => version} = request} when version == @version ->
        {:ok, request}

      # Checked before the body, whose shape may differ between versions.
      {:ok, _other_version} ->
        {:error, :version, version_message()}

      {:error, error} ->
        {:error, :bad_request, "can't read the request: #{Exception.message(error)}"}
    end
  end

  defp version_message,
    do: "this akshually speaks protocol #{Socket.version()}; restart akshually"

  defp dispatch({:ok, %{"op" => "review"} = request}, socket), do: review(request, socket)

  defp dispatch({:ok, %{"op" => "walkthrough"} = request}, socket),
    do: walkthrough(request, socket)

  defp dispatch({:ok, %{"op" => "shell"} = request}, socket),
    do: ShellLink.serve(request, socket)

  defp dispatch({:ok, request}, socket), do: send_reply(socket, answer(request))
  defp dispatch({:error, code, message}, socket), do: send_reply(socket, {:error, code, message})

  # The requests that return at once.
  @spec answer(map()) :: reply()
  defp answer(%{"op" => "ack"}),
    do: {:error, :bad_request, "`review` and `ack` need a connection of their own"}

  # Raising the Window is the shell's. A backend without one (headless) has none to raise, which
  # the launch has no use to hear.
  defp answer(%{"op" => "show"} = request) do
    _ = Shell.request(%{event: "show", activation_token: request["activation_token"]})
    {:ok, %{}}
  end

  defp answer(%{"op" => op} = request)
       when op in ["update_available", "update_installed", "update_failed"],
       do: ShellLink.report(request)

  defp answer(%{"op" => "start", "cwd" => cwd}) when is_binary(cwd) do
    case Reviewing.start(cwd) do
      :ok -> {:ok, %{}}
      {:error, error} -> {:error, :failed, message(error)}
    end
  end

  defp answer(%{"op" => "start"}), do: {:error, :bad_request, "`start` needs a `cwd`"}

  defp answer(%{"op" => "reply", "session" => session_id, "thread" => thread, "body" => body})
       when is_binary(session_id) and is_binary(thread) and is_binary(body),
       do: answer_thread(Reviewing.agent_reply_in_session(session_id, thread, body))

  defp answer(%{"op" => "resolve", "session" => session_id, "thread" => thread})
       when is_binary(session_id) and is_binary(thread),
       do: answer_thread(Reviewing.agent_resolve_in_session(session_id, thread))

  defp answer(%{"op" => "reply", "pr" => pr, "thread" => thread, "body" => body})
       when is_binary(pr) and is_binary(thread) and is_binary(body),
       do: answer_thread(Reviewing.agent_reply_in_pull_request(pr, thread, body))

  defp answer(%{"op" => "resolve", "pr" => pr, "thread" => thread})
       when is_binary(pr) and is_binary(thread),
       do: answer_thread(Reviewing.agent_resolve_in_pull_request(pr, thread))

  defp answer(%{"op" => "reply", "cwd" => cwd, "thread" => thread, "body" => body})
       when is_binary(cwd) and is_binary(thread) and is_binary(body),
       do: answer_thread(Reviewing.agent_reply(cwd, thread, body))

  defp answer(%{"op" => "resolve", "cwd" => cwd, "thread" => thread})
       when is_binary(cwd) and is_binary(thread),
       do: answer_thread(Reviewing.agent_resolve(cwd, thread))

  defp answer(%{"op" => op}) when op in ["reply", "resolve"],
    do:
      {:error, :bad_request,
       "`#{op}` needs a `cwd` and a `thread`#{if op == "reply", do: " and a `body`"}"}

  defp answer(%{"op" => "draft", "pr" => pr} = request) when is_binary(pr), do: draft(pr, request)

  defp answer(%{"op" => "draft", "cwd" => cwd} = request) when is_binary(cwd),
    do: draft({:local, cwd}, request)

  defp answer(%{"op" => "draft"}), do: {:error, :bad_request, "`draft` needs a `cwd` or a `pr`"}

  defp answer(%{"op" => "test.state"}), do: test_control(&test_state/0)
  defp answer(%{"op" => "test.human", "cmd" => cmd}), do: test_control(fn -> test_human(cmd) end)
  defp answer(%{"op" => op}), do: {:error, :bad_request, "unknown request `#{op}`"}
  defp answer(_request), do: {:error, :bad_request, "the request has no `op`"}

  defp answer_thread({:ok, _changed}), do: {:ok, %{}}

  defp answer_thread({:error, {:no_session, repo, branch}}),
    do: {:error, :no_session, "no Session for #{repo} on branch #{branch}"}

  # The CLI tells what to run first (`hint` in `main.rs`): said once.
  defp answer_thread({:error, {:no_session, url}}),
    do: {:error, :no_session, "no Session on #{url}"}

  defp answer_thread({:error, {:no_session_id, session_id}}),
    do: {:error, :no_session, "no Session #{session_id}"}

  defp answer_thread({:error, :ended}), do: {:error, :ended, "this Session has ended"}

  defp answer_thread({:error, {:unknown_thread, name}}) do
    {:error, :failed,
     "no Thread #{name} in this Session: run `akshually review` for the Threads the human handed over"}
  end

  defp answer_thread({:error, error}), do: {:error, :failed, message(error)}

  # The co-Reviewer's Draft: opens the Session if need be, which for a Pull Request asks the Forge.
  defp draft(place, %{"anchor" => anchor, "body" => body} = request) when is_binary(body) do
    suggestion = request["suggestion"]

    with {:ok, anchor} <- decode_anchor(anchor),
         true <- is_nil(suggestion) or is_binary(suggestion),
         {:ok, thread} <- add_draft(place, anchor, body, suggestion) do
      {:ok, %{thread: Reviewing.thread_id(thread)}}
    else
      :bad_anchor -> {:error, :bad_request, "`draft` needs an `anchor` it can read"}
      false -> {:error, :bad_request, "a `suggestion` is text"}
      {:error, error} -> {:error, :failed, message(error)}
    end
  end

  defp draft(_place, _request),
    do: {:error, :bad_request, "`draft` needs an `anchor` and a `body`"}

  defp add_draft({:local, cwd}, anchor, body, suggestion),
    do: Reviewing.agent_draft_local(cwd, anchor, body, suggestion)

  defp add_draft(pr, anchor, body, suggestion),
    do: Reviewing.agent_draft(pr, anchor, body, suggestion)

  # The anchor as the CLI writes it (`kind` and the rest, in snake case), without making atoms of its text.
  defp decode_anchor(%{"kind" => "review"}), do: {:ok, %{kind: :review}}

  defp decode_anchor(%{"kind" => "file", "path" => path}) when is_binary(path),
    do: {:ok, %{kind: :file, path: path}}

  defp decode_anchor(%{"kind" => "lines", "path" => path, "side" => side} = anchor)
       when is_binary(path) and side in ["old", "new"] do
    case anchor do
      %{"start" => first, "end" => last} when is_integer(first) and is_integer(last) ->
        side = if side == "old", do: :old, else: :new
        {:ok, %{kind: :lines, path: path, side: side, start: first, end: last}}

      _no_lines ->
        :bad_anchor
    end
  end

  defp decode_anchor(_anchor), do: :bad_anchor

  defp test_control(fun) do
    if Application.get_env(:akshually, :test_control, false),
      do: fun.(),
      else: {:error, :forbidden, "this app was not started for tests"}
  end

  defp test_state do
    sessions =
      for session <- Reviewing.list_sessions!() do
        %{
          id: session.id,
          repo: session.repo,
          branch: session.branch,
          outcome: Reviewing.outcome(session),
          files: changeset_paths(session)
        }
      end

    {:ok, %{pid: List.to_integer(:os.getpid()), sessions: sessions}}
  end

  # The paths of the files the Window shows for the Session, for tests to look at.
  defp changeset_paths(session) do
    case Reviewing.changeset(session) do
      {:ok, changeset} -> Enum.map(changeset.files, & &1.path)
      {:error, _message} -> nil
    end
  end

  defp test_human(%{"approve" => %{"session" => id}}) do
    with {:ok, session} <- Reviewing.get_session(id),
         {:ok, _approved} <- Reviewing.approve(session) do
      {:ok, %{}}
    else
      {:error, error} -> {:error, :failed, message(error)}
    end
  end

  defp test_human(%{"abandon" => %{"session" => id}}) do
    with {:ok, session} <- Reviewing.get_session(id),
         {:ok, _abandoned} <- Reviewing.abandon(session) do
      {:ok, %{}}
    else
      {:error, error} -> {:error, :failed, message(error)}
    end
  end

  defp test_human(_other),
    do: {:error, :failed, "that human action isn't available yet in this version of akshually"}

  # --- review ---

  # The Pull Request's Session is opened from the Forge, which can take a while, in this
  # connection's own process.
  defp review(%{"pr" => url}, socket) when is_binary(url) do
    with {:ok, session} <- Reviewing.open_co_review(url),
         :ok <- wait_on(session.id) do
      PubSub.subscribe("session:" <> session.id)
      Reviewing.agent_asks_for_review(session)
      await_outcome(session.id, socket)
    else
      {:error, :busy} ->
        send_reply(
          socket,
          {:error, :busy, "another agent's `review` call is already waiting on this Session"}
        )

      {:error, error} ->
        send_reply(socket, {:error, :failed, message(error)})
    end
  end

  defp review(%{"cwd" => cwd} = request, socket) when is_binary(cwd) do
    # The claim comes before the options are applied, so a refused call changes nothing.
    options = [{:claim, &wait_on(&1.id)} | review_options(request)]

    with {:ok, session} <- Reviewing.request_review(cwd, options),
         :ok <- wait_on(session.id) do
      PubSub.subscribe("session:" <> session.id)
      Reviewing.agent_asks_for_review(session)
      await_outcome(session.id, socket)
    else
      {:error, :busy} ->
        send_reply(
          socket,
          {:error, :busy, "another agent's `review` call is already waiting on this Session"}
        )

      {:error, error} ->
        send_reply(socket, {:error, :failed, message(error)})
    end
  end

  defp review(_request, socket),
    do: send_reply(socket, {:error, :bad_request, "`review` needs a `cwd`"})

  # --- walkthrough ---

  defp walkthrough(%{"review" => true} = request, socket) do
    send_reply(socket, attach_review_walkthrough(request))
  end

  defp walkthrough(%{"session" => session_id} = request, socket) when is_binary(session_id) do
    with {:ok, %Session{source: :walkthrough} = session} <- Reviewing.get_session(session_id),
         :ok <- check_walkthrough_active(session),
         :ok <- wait_on(session.id),
         :ok <- maybe_update_walkthrough(session, request["walkthrough"]) do
      PubSub.subscribe("session:" <> session.id)
      Reviewing.agent_asks_for_review(session)
      await_outcome(session.id, socket)
    else
      {:ok, _other_session} ->
        send_reply(
          socket,
          {:error, :failed, "Session #{session_id} is not a standalone Walkthrough"}
        )

      {:error, :busy} ->
        send_reply(
          socket,
          {:error, :busy, "another agent's `walkthrough` call is already waiting on this Session"}
        )

      {:error, :ended} ->
        send_reply(socket, {:error, :ended, "this Session has ended"})

      {:error, error} ->
        send_reply(socket, {:error, :failed, message(error)})
    end
  end

  defp walkthrough(%{"cwd" => cwd, "walkthrough" => doc}, socket)
       when is_binary(cwd) and is_map(doc) do
    with {:ok, {session, _walkthrough}} <- Reviewing.open_walkthrough(cwd, doc),
         :ok <- wait_on(session.id) do
      PubSub.subscribe("session:" <> session.id)
      await_outcome(session.id, socket)
    else
      {:error, :busy} ->
        send_reply(
          socket,
          {:error, :busy, "another agent's `walkthrough` call is already waiting on this Session"}
        )

      {:error, error} ->
        send_reply(socket, {:error, :failed, message(error)})
    end
  end

  defp walkthrough(_request, socket),
    do:
      send_reply(
        socket,
        {:error, :bad_request, "`walkthrough` needs `cwd` and `walkthrough`, or `session`"}
      )

  defp attach_review_walkthrough(%{"walkthrough" => doc} = request) when is_map(doc) do
    with {:ok, target} <- walkthrough_review_target(request),
         {:ok, opts} <- walkthrough_review_opts(request),
         {:ok, {_session, wt}} <- Reviewing.attach_walkthrough(target, doc, opts) do
      {:ok, %{walkthrough: Reviewing.walkthrough_id(wt)}}
    else
      {:error, :bad_request, msg} -> {:error, :bad_request, msg}
      {:error, :ended} -> {:error, :ended, "this Session has ended"}
      {:error, error} -> {:error, :failed, message(error)}
    end
  end

  defp attach_review_walkthrough(_request),
    do: {:error, :bad_request, "`walkthrough --review` needs a `walkthrough` document"}

  defp walkthrough_review_target(%{"pr" => pr}) when is_binary(pr), do: {:ok, {:pr, pr}}
  defp walkthrough_review_target(%{"cwd" => cwd}) when is_binary(cwd), do: {:ok, cwd}

  defp walkthrough_review_target(_request),
    do: {:error, :bad_request, "`walkthrough --review` needs a `cwd` or a `pr`"}

  defp walkthrough_review_opts(request) do
    with {:ok, id_opt} <- optional_string_opt(request, "id", :id),
         {:ok, thread_opt} <- optional_string_opt(request, "thread", :thread) do
      {:ok, id_opt ++ thread_opt}
    end
  end

  defp optional_string_opt(request, key, opt_key) do
    case request[key] do
      nil -> {:ok, []}
      val when is_binary(val) -> {:ok, [{opt_key, val}]}
      _other -> {:error, :bad_request, "`#{key}` must be a string"}
    end
  end

  defp check_walkthrough_active(%Session{ending: ending, acknowledged_at: acked})
       when not is_nil(ending) and not is_nil(acked),
       do: {:error, :ended}

  defp check_walkthrough_active(_session), do: :ok

  defp maybe_update_walkthrough(_session, nil), do: :ok

  defp maybe_update_walkthrough(session, doc) when is_map(doc) do
    with {:ok, _walkthrough} <- Reviewing.update_walkthrough(session, doc), do: :ok
  end

  defp maybe_update_walkthrough(_session, _other),
    do: {:error, "Walkthrough document must be a JSON object"}

  # The options the CLI sends when the agent gave them, as `Reviewing.request_review/2` takes them.
  defp review_options(request) do
    [base: request["base"], range: request["range"], untracked: request["untracked"]]
    |> Enum.reject(fn {_option, value} -> is_nil(value) end)
  end

  # One `review` call per Session. The registry drops the entry when this process ends,
  # which is how a call that went away stops being waited on. Waiting twice is the same wait.
  defp wait_on(session_id) do
    case Registry.register(Socket.waiters(), session_id, nil) do
      {:ok, _owner} -> :ok
      {:error, {:already_registered, pid}} when pid == self() -> :ok
      {:error, {:already_registered, _pid}} -> {:error, :busy}
    end
  end

  defp await_outcome(session_id, socket) do
    session = Reviewing.get_session!(session_id)

    # An Ending replaces any Round the agent hasn't got yet.
    with nil <- Reviewing.outcome(session),
         round when not is_nil(round) <- Reviewing.pending_round(session) do
      deliver(Reviewing.wire(round), fn -> Reviewing.acknowledge_round(round) end, socket)
    else
      nil ->
        wait_for_change(session_id, socket)

      outcome ->
        deliver(
          Reviewing.wire_ending(session, outcome),
          fn -> Reviewing.acknowledge(session) end,
          socket
        )
    end
  end

  defp wait_for_change(session_id, socket) do
    # A call that hung up while a change was being read is not a crash.
    case :inet.setopts(socket, active: :once) do
      :ok -> wait_for_message(session_id, socket)
      {:error, _closed} -> :hung_up
    end
  end

  defp wait_for_message(session_id, socket) do
    receive do
      %Phoenix.Socket.Broadcast{} -> await_outcome(session_id, socket)
      {:tcp, ^socket, _unexpected} -> wait_for_change(session_id, socket)
      {:tcp_closed, ^socket} -> :hung_up
      {:tcp_error, ^socket, _reason} -> :hung_up
    end
  end

  # Without the acknowledgement, the Session keeps its outcome or Round for the next
  # `review` call. `acknowledge` records that it was got.
  defp deliver(outcome, acknowledge, socket) do
    # Back to reading on demand before the reply goes: the wait left the socket asking to be
    # told of its data, and an acknowledgement that came as a message would never be read.
    _ = :inet.setopts(socket, active: false)

    with :ok <- send_reply(socket, {:ok, outcome}),
         {:ok, line} <- await_ack(socket),
         {:ok, %{"op" => "ack"}} <- Jason.decode(line) do
      case acknowledge.() do
        {:ok, _acknowledged} -> send_reply(socket, {:ok, %{}})
        {:error, error} -> send_reply(socket, {:error, :failed, message(error)})
      end
    else
      _hung_up_or_not_an_ack -> :hung_up
    end
  end

  defp await_ack(socket) do
    case read_line(socket, "") do
      {:ok, line, _rest} -> {:ok, line}
      {:error, _} -> :error
    end
  end

  # --- wire ---

  # Raw reads, split on the newline here: a packet mode would cut a long line (a Comment's
  # body, later) at its buffer size.
  defp read_line(socket, buffer) do
    case String.split(buffer, "\n", parts: 2) do
      [line, rest] ->
        {:ok, line, rest}

      [_incomplete] ->
        case :gen_tcp.recv(socket, 0, @request_timeout) do
          {:ok, data} -> read_line(socket, buffer <> data)
          {:error, _} = error -> error
        end
    end
  end

  defp send_reply(socket, {:ok, body}), do: write(socket, %{v: Socket.version(), ok: body})

  defp send_reply(socket, {:error, code, message}),
    do: write(socket, %{v: Socket.version(), err: %{code: code, message: message}})

  # The CLI may have gone away while waiting; nothing to do about it.
  defp write(socket, map) do
    case :gen_tcp.send(socket, [Jason.encode_to_iodata!(map), "\n"]) do
      :ok -> :ok
      {:error, _closed} -> :hung_up
    end
  end

  defp message(error) when is_binary(error), do: error
  defp message(error) when is_exception(error), do: Exception.message(error)
  defp message(error), do: inspect(error)
end
