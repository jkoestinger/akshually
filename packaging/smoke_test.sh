#!/usr/bin/env bash
# Starts a packaged release asset as a user would get it and checks that it works: the app starts
# headless with no backend named in the environment, migrates its database in a fresh state
# directory, and answers a `review` call, which the test then approves. This is what proves the
# SQLite native library in a packaged build, on each target.
#
#   packaging/smoke_test.sh linux <asset.tar.gz>
#   packaging/smoke_test.sh macos <asset.zip>
#
# Needs git, curl-free tools only, and `python3` to speak to the app's socket. Never touches the
# real `HOME`, state or runtime directories.
set -euo pipefail

if [[ $# -ne 2 ]] || [[ $1 != linux && $1 != macos ]]; then
    echo "usage: $0 linux|macos <asset>" >&2
    exit 2
fi
# The socket protocol's version (`Akshually.Socket.version/0`), which every request carries.
protocol=3
platform=$1 asset=$(cd "$(dirname "$2")" && pwd)/$(basename "$2")

# Under /tmp, not TMPDIR (long on macOS): a unix socket's path is limited to about 104 bytes.
work=$(mktemp -d /tmp/akshually-smoke.XXXXXX)
app_pid=""
review_pid=""
cleanup() {
    if [[ -n $review_pid ]]; then kill "$review_pid" 2>/dev/null || true; fi
    if [[ -n $app_pid ]]; then kill "$app_pid" 2>/dev/null || true; fi
    rm -rf "$work"
}
trap cleanup EXIT

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

# Polls until the command succeeds, or fails with `message` after 90 seconds (a first start unpacks
# and migrates). No bare sleeps to synchronise.
wait_until() {
    local message=$1 deadline=$((SECONDS + 90))
    shift
    until "$@"; do
        [[ $SECONDS -lt $deadline ]] || fail "$message"
        sleep 0.2
    done
}

# Sends one line of JSON to the app's socket and prints its reply.
socket_call() {
    python3 -I - "$work/run/akshually.sock" "$1" <<'PY'
import socket, sys
sock = socket.socket(socket.AF_UNIX)
sock.settimeout(10)
sock.connect(sys.argv[1])
sock.sendall(sys.argv[2].encode() + b"\n")
reply = b""
while not reply.endswith(b"\n"):
    chunk = sock.recv(65536)
    if not chunk:
        break
    reply += chunk
sys.stdout.write(reply.decode())
PY
}

# Prints a field of the JSON on stdin: `json_field sessions.0.id`.
json_field() {
    python3 -I -c '
import json, sys
value = json.load(sys.stdin)["ok"]
for part in sys.argv[1].split("."):
    value = value[int(part)] if part.isdigit() else value[part]
print(value)
' "$1"
}

has_session() { [[ $(socket_call "{\"v\":$protocol,\"op\":\"test.state\"}" 2>/dev/null) == *'"repo"'* ]]; }

mkdir -p "$work/pkg" "$work/home" "$work/state" "$work/run" "$work/repo"
case $platform in
linux)
    tar -xzf "$asset" -C "$work/pkg"
    bin=$(echo "$work"/pkg/akshually-*/akshually)
    ;;
macos)
    ditto -x -k "$asset" "$work/pkg"
    bin="$work/pkg/Akshually.app/Contents/MacOS/akshually"
    ;;
esac
[[ -x $bin ]] || fail "no akshually binary in the asset"
"$bin" --version

# No backend is named: the app must find the one that ships with it. Headless, and with the
# socket's test control on, so the test can stand in for the human.
unset AKSHUALLY_BACKEND AKSHUALLY_SHELL AKSHUALLY_NO_LAUNCH
export HOME="$work/home" AKSHUALLY_STATE_DIR="$work/state" AKSHUALLY_RUNTIME_DIR="$work/run"
export AKSHUALLY_HEADLESS=1 AKSHUALLY_TEST_CONTROL=1

git -C "$work/repo" init -q -b main
git -C "$work/repo" -c user.name=smoke -c user.email=smoke@example.com commit -q --allow-empty -m base
echo changed >"$work/repo/file.txt"

(cd "$work/repo" && exec "$bin" review >"$work/review.out" 2>"$work/review.err") &
review_pid=$!

wait_until "the review call never reached the app (see $work/state/app.log)" has_session
state=$(socket_call "{\"v\":$protocol,\"op\":\"test.state\"}")
app_pid=$(json_field pid <<<"$state")
session=$(json_field sessions.0.id <<<"$state")

[[ -s $work/state/akshually.db ]] || fail "the app made no database in the state directory"
if [[ $platform == linux ]]; then
    unpacked=$(echo "$work"/state/backend/*/release/bin/akshually)
    [[ -x $unpacked ]] || fail "the backend wasn't unpacked under the state directory"
fi

approved=$(socket_call "{\"v\":$protocol,\"op\":\"test.human\",\"cmd\":{\"approve\":{\"session\":\"$session\"}}}")
[[ $approved == *'"ok"'* ]] || fail "approving the Session failed: $approved"
wait "$review_pid" || fail "review exited $?: $(cat "$work/review.err")"
review_pid=""
[[ $(head -n1 "$work/review.out") == "Approved." ]] || fail "review printed: $(cat "$work/review.out")"

kill "$app_pid"
wait_until "the app didn't stop" bash -c "! kill -0 $app_pid 2>/dev/null"
app_pid=""

echo "smoke test passed: $platform"
