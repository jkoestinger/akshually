#!/usr/bin/env bash
# Starts the built release (no mix) against a throwaway state directory seeded with the old
# app's files, and checks what a human relies on: it serves on loopback only, creates and
# migrates its database, leaves the old files alone, and starts again.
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

# Polls until `url` answers, or fails after `timeout` seconds. No bare sleeps to synchronise.
wait_for() {
  local url="$1" timeout="${2:-60}" deadline
  deadline=$((SECONDS + timeout))
  until curl --silent --fail --output /dev/null --max-time 2 "$url"; do
    kill -0 "$pid" 2>/dev/null || fail "the release exited before answering"
    [ "$SECONDS" -lt "$deadline" ] || fail "no answer from $url within ${timeout}s"
    sleep 0.2
  done
}

start_server() {
  "${run_env[@]}" "$bin" start >"$work/server.log" 2>&1 &
  pid=$!
  wait_for "http://127.0.0.1:$port/"
}

stop_server() {
  # `bin/akshually stop` needs Erlang distribution, which the release leaves off (rel/env.sh.eex).
  kill -TERM "$pid" 2>/dev/null || true
  local deadline=$((SECONDS + 30))
  while kill -0 "$pid" 2>/dev/null; do
    [ "$SECONDS" -lt "$deadline" ] || fail "the release did not stop"
    sleep 0.2
  done
  pid=""
}

# Old app files that must be neither read nor changed.
mkdir -p "$state/sessions" "$work/tmp"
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
mode="$(stat -c %a "$state/install-secret" 2>/dev/null || stat -f %Lp "$state/install-secret")"
[ "$mode" = 600 ] || fail "the install secret is readable by others (mode $mode)"
secret="$(cat "$state/install-secret")"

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
if command -v lsof >/dev/null; then
  listeners="$(lsof -nP -a -p "$pid" -iTCP -sTCP:LISTEN -Fn 2>/dev/null | grep '^n' || true)"
  [ "$listeners" = "n127.0.0.1:$port" ] || fail "expected to listen on 127.0.0.1:$port only, got: $listeners"
elif command -v ss >/dev/null; then
  listeners="$(ss -H -ltnp | grep "pid=$pid," | awk '{print "n" $4}' || true)"
  [ "$listeners" = "n127.0.0.1:$port" ] || fail "expected to listen on 127.0.0.1:$port only, got: $listeners"
else
  echo "note: no lsof or ss, skipped the listening-sockets check" >&2
fi

stop_server

# A second start with nothing to migrate answers again, with the same install secret.
start_server
[ "$(cat "$state/install-secret")" = "$secret" ] || fail "the install secret changed between starts"
stop_server

after="$(cd "$state" && find . -type f -not -name 'akshually.db*' -not -name install-secret -print0 | sort -z | xargs -0 cksum)"
before_old="$(printf '%s\n' "$before")"
[ "$before_old" = "$after" ] || fail "the old app's files changed"

echo "release smoke test passed"
