#!/usr/bin/env bash
# Starts the built release (no mix) against a throwaway state directory seeded with the old
# app's files, and checks what a human relies on: it serves on loopback only, creates and
# migrates its database privately, leaves the old files alone, starts again, answers no page
# to anyone but the Window (a start without the shell's token serves none), and leaves
# no crash dump behind when it fails to start.
#
# Usage: test/release_smoke.sh [path to the release, default _build/prod/rel/akshually]
set -euo pipefail

release="${1:-$(cd "$(dirname "$0")/.." && pwd)/_build/prod/rel/akshually}"
bin="$release/bin/akshually"
[ -x "$bin" ] || { echo "no release at $release; run MIX_ENV=prod mix release first" >&2; exit 1; }

work="$(mktemp -d)"
state="$work/state"
port="${AKSHUALLY_PORT:-$((20000 + RANDOM % 20000))}"
pid=""

# The release gets a clean environment: nothing a server-style deployment would need. A
# plain command, not a function, so that `$!` is the process that becomes the BEAM.
run_env=(env -u SECRET_KEY_BASE -u DATABASE_PATH -u PHX_HOST -u PHX_SERVER -u PORT
  -u XDG_STATE_HOME -u RELEASE_NODE -u RELEASE_COOKIE
  AKSHUALLY_STATE_DIR="$state" AKSHUALLY_PORT="$port" RELEASE_TMP="$work/tmp")

cleanup() {
  if [ -n "$pid" ]; then kill "$pid" 2>/dev/null || true; fi
  rm -rf "$work"
}
trap cleanup EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

# Polls until the command succeeds, or fails with `message` after 60 seconds. No bare sleeps
# to synchronise.
wait_until() {
  local message="$1" deadline=$((SECONDS + 60))
  shift
  until "$@"; do
    [ "$SECONDS" -lt "$deadline" ] || fail "$message"
    sleep 0.2
  done
}

# Any HTTP answer will do: the pages answer 401 to everyone but the Window.
answers() { curl --silent --output /dev/null --max-time 2 "http://127.0.0.1:$port/"; }
status_of() { curl --silent --output /dev/null --max-time 2 --write-out '%{http_code}' "http://127.0.0.1:$port$1"; }
exited() { ! kill -0 "$1" 2>/dev/null; }
mode_of() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }

# Set to `AKSHUALLY_TOKEN=...` for a start as the shell does it (a headless start has none).
token_env=()

start_server() {
  "${run_env[@]}" ${token_env[@]+"${token_env[@]}"} "$bin" start >"$work/server.log" 2>&1 &
  pid=$!
  wait_until "no answer on port $port" answers
}

stop_server() {
  # `bin/akshually stop` needs Erlang distribution, which the release leaves off (rel/env.sh.eex).
  kill -TERM "$pid" 2>/dev/null || true
  wait_until "the release did not stop" exited "$pid"
  pid=""
}

# Old app files that must be neither read nor changed, in a directory as the old app
# creates it: readable by others.
mkdir -p "$state/sessions" "$work/tmp"
chmod 755 "$state"
printf '{"repo":"abc"}' >"$state/session-bases.json"
printf '[]' >"$state/inbox.json"
printf '"stacked"' >"$state/diff-layout.json"
printf '1234' >"$state/app.lock"
printf 'line\n' >"$state/app.log"
printf '{}' >"$state/sessions/one.json"
before="$(cd "$state" && find . -type f -print0 | sort -z | xargs -0 cksum)"

start_server
[ -s "$state/akshually.db" ] || fail "no database at $state/akshually.db"
[ -s "$state/install-secret" ] || fail "no install secret in $state"
[ "$(mode_of "$state/akshually.db")" = 600 ] || fail "the database is readable by others"
[ "$(mode_of "$state/install-secret")" = 600 ] || fail "the install secret is readable by others"
secret="$(cat "$state/install-secret")"

# Started without the shell's token, the release serves no page to anyone: a prod release is
# never open on loopback, whatever the way it was started.
[ "$(status_of /)" = 401 ] || fail "a release started without a token served its page: $(status_of /)"

# Not reachable on a non-loopback address. Skipped when the machine has none.
other=""
if command -v ip >/dev/null; then
  other="$(ip -4 -o addr show scope global | awk '{print $4}' | cut -d/ -f1 | head -n1)" || true
elif command -v ipconfig >/dev/null; then
  other="$(ipconfig getifaddr en0 2>/dev/null || ipconfig getifaddr en1 2>/dev/null || true)"
fi
if [ -n "$other" ]; then
  if curl --silent --output /dev/null --max-time 3 "http://$other:$port/"; then
    fail "the server answers on $other, which is not loopback"
  fi
else
  echo "note: no non-loopback address found, skipped the reachability check" >&2
fi

# The release listens on loopback and nothing else: no Erlang distribution on any interface.
listeners=""
if command -v lsof >/dev/null; then
  listeners="$(lsof -nP -a -p "$pid" -iTCP -sTCP:LISTEN -Fn 2>/dev/null | grep '^n' || true)"
elif command -v ss >/dev/null; then
  listeners="$(ss -H -ltnp | grep "pid=$pid," | awk '{print "n" $4}' || true)"
fi
if command -v lsof >/dev/null || command -v ss >/dev/null; then
  [ "$listeners" = "n127.0.0.1:$port" ] || fail "expected to listen on 127.0.0.1:$port only, got: $listeners"
else
  echo "note: no lsof or ss, skipped the listening-sockets check" >&2
fi

stop_server

# A second start with nothing to migrate answers again, with the same install secret. This one
# is started as the shell does, with a token: the Window's address trades it for a cookie, and
# a request without either is still refused.
token_env=(AKSHUALLY_TOKEN=smoke-launch-token)
start_server
[ "$(cat "$state/install-secret")" = "$secret" ] || fail "the install secret changed between starts"
[ "$(status_of "/?token=smoke-launch-token")" = 302 ] || fail "the Window's address wasn't accepted"
[ "$(status_of /)" = 401 ] || fail "a request without the token or its cookie wasn't refused"
[ "$(status_of "/?token=guess")" = 401 ] || fail "a wrong token wasn't refused"
stop_server
token_env=()

after="$(cd "$state" && find . -type f -not -name 'akshually.db*' -not -name install-secret -print0 | sort -z | xargs -0 cksum)"
[ "$before" = "$after" ] || fail "the old app's files changed"

# A start that fails (the state directory is a file) leaves no crash dump in the working
# directory, which will later hold Review content.
mkdir "$work/cwd"
: >"$work/not-a-directory"
(cd "$work/cwd" && "${run_env[@]}" AKSHUALLY_STATE_DIR="$work/not-a-directory" "$bin" start >"$work/failed.log" 2>&1) &
pid=$!
wait_until "the release with a broken state directory kept running" exited "$pid"
pid=""
[ ! -e "$work/cwd/erl_crash.dump" ] || fail "a failed start left erl_crash.dump in the working directory"

echo "release smoke test passed"
