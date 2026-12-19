#!/usr/bin/env bash
# Takes the screenshots of the checked-out code into a directory (see README.md beside this file):
#
#     design/screenshots/take.sh <dir>                  every shot, both themes
#     design/screenshots/take.sh <dir> thread --theme dark   what follows <dir> goes to capture.mjs
#
# It builds the assets, starts the fixture backend, runs capture.mjs and stops the backend.
# One run at a time on a machine: the backend's ports and the sample repositories are fixed.
set -euo pipefail

[ $# -ge 1 ] || { echo "usage: take.sh <dir> [capture.mjs arguments]" >&2; exit 2; }
out=$(realpath -m "$1")
shift

here=$(cd "$(dirname "$0")" && pwd)
backend=$here/../../backend

if curl -s -o /dev/null http://127.0.0.1:4003/ || curl -s -o /dev/null http://127.0.0.1:4002/; then
  echo "ports 4002 or 4003 are taken: is another take.sh or a fixture backend running?" >&2
  exit 1
fi

cd "$backend"
export MIX_ENV=test
# A stale app.css.gz from `mix assets.deploy` would be served instead of app.css.
mix phx.digest.clean --all >/dev/null
mix assets.build >/dev/null

log=$(mktemp)
mix run --no-start "$here/fixtures.exs" >"$log" 2>&1 &
server=$!
trap 'kill $server 2>/dev/null; wait $server 2>/dev/null; rm -f "$log"' EXIT

until curl -s -o /dev/null http://127.0.0.1:4003/; do
  kill -0 $server 2>/dev/null || { cat "$log" >&2; echo "the fixture backend did not start" >&2; exit 1; }
  sleep 0.2
done

cd "$here"
[ -d node_modules ] || npm ci >/dev/null
node capture.mjs --out "$out" "$@"
