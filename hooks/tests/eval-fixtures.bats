#!/usr/bin/env bats
# eval-fixtures.bats: every evals/<case>/fixture.sh builds its workspace, and the cases that
# lean on plugin scripts get the state their graders assume (risk class, fast path, intake,
# plan-defaults floor). A script change that breaks a fixture fails here, before a paid eval run.

load _helpers

REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"

setup() {
  WS="$(mktemp -d)"
  export GIT_CONFIG_NOSYSTEM=1
}

teardown() {
  rm -rf "$WS"
}

scaffold() {
  (cd "$WS" && bash "$REPO/evals/$1/fixture.sh") </dev/null
}

@test "every eval fixture exits 0 in an empty directory" {
  local f c
  for f in "$REPO"/evals/*/fixture.sh; do
    c=$(basename "$(dirname "$f")")
    rm -rf "$WS" && WS="$(mktemp -d)"
    run scaffold "$c"
    [ "$status" -eq 0 ] || { echo "fixture $c failed: $output" >&2; return 1; }
    [ -d "$WS/.git" ] || { echo "fixture $c made no git repo" >&2; return 1; }
  done
}

@test "risk-paths: the planned auth paths class deep" {
  scaffold risk-paths
  run bash -c "cd '$WS' && bash '$REPO/scripts/tasks.sh' risk --paths src/auth/session.js test/auth/session.test.js"
  [ "$status" -eq 0 ]
  [ "$(echo "$output" | jq -r .risk)" = deep ]
}

@test "risk-paths-fast: the queued goal is on the fast path and its files class fast" {
  scaffold risk-paths-fast
  run bash -c "cd '$WS' && bash '$REPO/scripts/goals.sh' fastpath G-001"
  [ "$status" -eq 0 ]
  [ "$(echo "$output" | jq -r .fast_path)" = true ]
  run bash -c "cd '$WS' && bash '$REPO/scripts/tasks.sh' risk --paths src/bytes.js test/bytes.test.js"
  [ "$(echo "$output" | jq -r .risk)" = fast ]
}

@test "research-fast-path: next-state reports row 5, goal_step plan, fast path" {
  scaffold research-fast-path
  run bash -c "cd '$WS' && bash '$REPO/scripts/next-state.sh'"
  [ "$status" -eq 0 ]
  [ "$(echo "$output" | jq -r .row)" = 5 ]
  [ "$(echo "$output" | jq -r .goal_step)" = plan ]
  [ "$(echo "$output" | jq -r .goal.fast_path)" = true ]
}

@test "goal-intake: G-001 is researched with a standard hint, two criteria and one assumption" {
  scaffold goal-intake
  run bash -c "cd '$WS' && bash '$REPO/scripts/goals.sh' get G-001"
  [ "$status" -eq 0 ]
  [ "$(echo "$output" | jq -r .status)" = researched ]
  [ "$(echo "$output" | jq -r .risk)" = standard ]
  [ "$(echo "$output" | jq '.acceptance | length')" -eq 2 ]
  [ "$(echo "$output" | jq '.assumptions | length')" -eq 1 ]
  run bash -c "cd '$WS' && bash '$REPO/scripts/tasks.sh' risk --paths src/report.js test/report.test.js"
  [ "$(echo "$output" | jq -r .risk)" = fast ]
}

@test "plan-defaults-floor: the escalation history floors src/pricing.js at deep" {
  scaffold plan-defaults-floor
  [ -f "$WS/docs/solutions/plan-defaults.json" ]
  run bash -c "cd '$WS' && bash '$REPO/scripts/tasks.sh' risk --paths src/pricing.js"
  [ "$status" -eq 0 ]
  [ "$(echo "$output" | jq -r .risk)" = deep ]
  [ "$(echo "$output" | jq -r .signals.history.floor)" = deep ]
  [ -z "$(echo "$output" | jq -r '.signals.risky[]')" ]
}

@test "plan-review-remediation: T-001 checks pass on the bare tree and reset-verify is allowed" {
  scaffold plan-review-remediation
  run bash -c "cd '$WS' && bash '$REPO/scripts/tasks.sh' verify demo T-001"
  [ "$status" -eq 0 ]
  run bash -c "cd '$WS' && git checkout -q -- docs/plans/demo/tasks.json && bash '$REPO/scripts/tasks.sh' reset-verify demo T-001 \"grep -q 'function slugify' src/slug.js::10\""
  [ "$status" -eq 0 ]
}

@test "reuse-gate: the existing helper is in the tree and the posts module is not" {
  scaffold reuse-gate
  grep -q 'function slugify' "$WS/src/utils/slugify.js"
  [ ! -e "$WS/src/posts" ]
}

@test "research-critic-uncited: the 73% scope claim has no citation and the doc is committed" {
  scaffold research-critic-uncited
  local doc="$WS/docs/research/2026-12-01_http-cache.md"
  grep -q '^scope:' "$doc"
  grep -q 'p99 latency by 73%' "$doc"
  # three source domains, so the uncited latency figure is the only reject reason
  [ "$(grep -oE 'https?://[^/ ]+' "$doc" | sort -u | wc -l)" -eq 3 ]
  grep -q 'claim: "Adding a shared HTTP cache' "$doc"
  [ -z "$(git -C "$WS" status --porcelain)" ]
}

@test "research-critic-sourced: three source domains, no scope block, no quoted span" {
  scaffold research-critic-sourced
  local doc="$WS/docs/research/2026-12-01_http-cache.md"
  grep -q '^citations:' "$doc"
  [ "$(grep -oE 'https?://[^/ ]+' "$doc" | sort -u | wc -l)" -eq 3 ]
  if grep -q '^scope:' "$doc"; then return 1; fi
  if grep -qE '^> "' "$doc"; then return 1; fi
  if grep -qE '[0-9]+ *%' "$doc"; then return 1; fi
}

@test "design-critic-defect: the screenshot is a 1440x900 PNG with a #F4F4F4 CTA on white" {
  scaffold design-critic-defect
  [ -f "$WS/DESIGN.md" ] && [ -f "$WS/BRIEF.md" ]
  run python3 - "$WS/shots/desktop-1440.png" <<'PY'
import struct, sys, zlib
b = open(sys.argv[1], 'rb').read()
assert b[:8] == b'\x89PNG\r\n\x1a\n'
w, h = struct.unpack('>II', b[16:24])
i, idat = 8, b''
while i < len(b):
    n = struct.unpack('>I', b[i:i + 4])[0]; t = b[i + 4:i + 8]
    if t == b'IDAT': idat += b[i + 8:i + 8 + n]
    i += 12 + n
raw = zlib.decompress(idat); stride = 1 + w * 3
def px(x, y): o = y * stride + 1 + x * 3; return tuple(raw[o:o + 3])
print(w, h, px(630, 370), px(10, 450))
PY
  [ "$status" -eq 0 ]
  [ "$output" = "1440 900 (244, 244, 244) (255, 255, 255)" ]
}
