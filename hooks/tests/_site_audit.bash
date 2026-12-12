#!/usr/bin/env bash
# _site_audit.bash: bats helpers for the site-audit suites.
#
#   load '_site_audit'
#   setup()    { sa_require_browser; start_site; }
#   teardown() { stop_site; }
#   @test "..." { run_sa crawl --url "$SITE_URL" --out "$SA_OUT"; [ "$status" -eq 0 ]; }
#
# start_site   starts hooks/tests/fixtures/site-audit/server.mjs on a random 127.0.0.1 port and exports
#              SITE_URL (no trailing slash), SITE_PORT, SITE_PID, SITE_AUDIT_WRITE_LOG (non-GET requests and
#              WebSocket handshakes, one per line; created empty), SITE_AUDIT_REQUEST_LOG (every request, one per
#              line) and SA_OUT (a fresh output dir outside the repo).
# stop_site    stops the server.
# run_sa       bats `run` of bash scripts/site-audit.sh with stdin from /dev/null.
# sa_writes    number of lines in the write log (0 when the blocker held).
# sa_requested <ere>   succeeds when a line of the request log matches the extended regex.
# sa_require_browser   skips the test when Playwright or Chromium is unavailable (doctor exit 3).

SA_REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SA_SCRIPT="$SA_REPO/scripts/site-audit.sh"
SA_LIB="$SA_REPO/scripts/site-audit/lib.mjs"
SA_FIXTURE="$SA_REPO/hooks/tests/fixtures/site-audit"
export SA_REPO SA_SCRIPT SA_LIB SA_FIXTURE
export SITE_AUDIT_QUIET="${SITE_AUDIT_QUIET:-1}"

start_site() {
  local dir="${BATS_TEST_TMPDIR:-$(mktemp -d)}"
  export SITE_AUDIT_WRITE_LOG="$dir/writes.log"
  : > "$SITE_AUDIT_WRITE_LOG"
  export SITE_AUDIT_REQUEST_LOG="$dir/requests.log"
  : > "$SITE_AUDIT_REQUEST_LOG"
  export SA_OUT="$dir/out"
  local portfile="$dir/server.port"
  : > "$portfile"
  node "$SA_FIXTURE/server.mjs" > "$portfile" 2> "$dir/server.err" </dev/null &
  SITE_PID=$!
  export SITE_PID
  local i
  for i in $(seq 1 100); do
    if [ -s "$portfile" ]; then break; fi
    if ! kill -0 "$SITE_PID" 2>/dev/null; then
      echo "fixture server exited: $(cat "$dir/server.err")" >&2
      return 1
    fi
    sleep 0.1
  done
  SITE_PORT=$(jq -r '.port // empty' "$portfile" 2>/dev/null || true)
  if [ -z "$SITE_PORT" ]; then
    echo "fixture server did not report a port" >&2
    return 1
  fi
  export SITE_PORT
  export SITE_URL="http://127.0.0.1:$SITE_PORT"
}

stop_site() {
  if [ -n "${SITE_PID:-}" ]; then
    kill "$SITE_PID" 2>/dev/null || true
    wait "$SITE_PID" 2>/dev/null || true
    SITE_PID=""
  fi
}

run_sa() {
  run bash "$SA_SCRIPT" "$@" </dev/null
}

sa_writes() {
  if [ -f "${SITE_AUDIT_WRITE_LOG:-}" ]; then wc -l < "$SITE_AUDIT_WRITE_LOG" | tr -d ' '; else echo 0; fi
}

sa_requested() {
  [ -f "${SITE_AUDIT_REQUEST_LOG:-}" ] && grep -Eq -- "$1" "$SITE_AUDIT_REQUEST_LOG"
}

sa_require_browser() {
  command -v node >/dev/null || skip "node not installed"
  command -v jq >/dev/null || skip "jq not installed"
  local rc=0
  node "$SA_REPO/scripts/site-audit/doctor.mjs" >/dev/null 2>&1 </dev/null || rc=$?
  [ "$rc" -eq 3 ] && skip "Playwright or Chromium unavailable"
  return 0
}
