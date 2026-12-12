#!/usr/bin/env bats
# Tests for scripts/loop-run.sh: the unattended `claude -p` tick driver.
# A fake claude on PATH plays the ticks from $FAKE_TICKS_DIR/<n>.out and, unless
# FAKE_NO_HOOKS=1, recreates .cc-sessions/hooks-alive the way session-start.sh does.
load '_helpers'

setup() {
  setup_fake_repo
  git init -q .
  LR="$HOOKS_DIR/../../scripts/loop-run.sh"
  export FAKE_TICKS_DIR="$FAKE_REPO/ticks"; mkdir -p "$FAKE_TICKS_DIR" "$FAKE_REPO/bin"
  cat > "$FAKE_REPO/bin/claude" <<'SH'
#!/usr/bin/env bash
n=$(( $(cat "$FAKE_TICKS_DIR/count" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$FAKE_TICKS_DIR/count"
printf '%s\n' "$*" >> "$FAKE_TICKS_DIR/args"
[ "${FAKE_NO_HOOKS:-0}" = "1" ] || date -u +%FT%TZ > .cc-sessions/hooks-alive
cat "$FAKE_TICKS_DIR/$n.out" 2>/dev/null || echo '{"type":"result","is_error":false,"result":"dispatched build","total_cost_usd":0.25}'
cat "$FAKE_TICKS_DIR/$n.err" 2>/dev/null >&2
exit "$(cat "$FAKE_TICKS_DIR/$n.rc" 2>/dev/null || echo 0)"
SH
  chmod +x "$FAKE_REPO/bin/claude"
  export PATH="$FAKE_REPO/bin:$PATH"
}
teardown() { teardown_fake_repo; }
# tick <n> <marker> [cost]: a -p JSON result whose structured_output carries the marker
tick() { printf '{"type":"result","is_error":false,"result":"done","structured_output":{"marker":"%s","row":2,"summary":"s"},"total_cost_usd":%s}\n' "$2" "${3:-0.5}" > "ticks/$1.out"; }
lr() { run bash "$LR" --defer-wait 0 "$@"; }

@test "stops with 0 on LOOP_DONE and passes the unattended flags" {
  tick 1 TICK; tick 2 LOOP_DONE
  lr; [ "$status" -eq 0 ]
  [ "$(cat ticks/count)" = "2" ]
  grep -q -- '-p /blitz:next --loop --permission-mode auto --permission-prompts none --max-turns 80 --max-budget-usd 8 --output-format json --json-schema {' ticks/args
}

@test "LOOP_ESCALATE exits 10" {
  tick 1 LOOP_ESCALATE
  lr; [ "$status" -eq 10 ]
}

@test "exits 3 when the tick did not run blitz hooks (bare mode)" {
  FAKE_NO_HOOKS=1 lr; [ "$status" -eq 3 ]
  [[ "$output" == *"hooks did not run"* ]]
}

@test "kill switch stops before the next tick" {
  touch .cc-sessions/STOP
  lr; [ "$status" -eq 4 ]
  [ ! -f ticks/count ]
}

@test "tick cap exits 5" {
  lr --max-ticks 2; [ "$status" -eq 5 ]
  [ "$(cat ticks/count)" = "2" ]
}

@test "LOOP_DEFER keeps ticking" {
  tick 1 LOOP_DEFER; tick 2 LOOP_DONE
  lr; [ "$status" -eq 0 ]; [ "$(cat ticks/count)" = "2" ]
}

@test "three failed ticks with no marker exit 6" {
  for i in 1 2 3; do echo "boom" > "ticks/$i.out"; echo 1 > "ticks/$i.rc"; done
  lr; [ "$status" -eq 6 ]
}

@test "refuses --bare and permission overrides as extra flags" {
  lr -- --bare; [ "$status" -eq 2 ]
  lr -- --permission-mode=bypassPermissions; [ "$status" -eq 2 ]
  lr -- --output-format stream-json; [ "$status" -eq 2 ]
  lr -- --json-schema=x; [ "$status" -eq 2 ]
  lr -- --print; [ "$status" -eq 2 ]
  [ ! -f ticks/count ]
}

@test "budget and turns flags reach claude; extra flags pass through" {
  tick 1 LOOP_DONE
  lr --budget 3 --max-turns 40 -- --model sonnet; [ "$status" -eq 0 ]
  grep -q -- '--max-turns 40 --max-budget-usd 3 --output-format json' ticks/args
  grep -q -- '"additionalProperties":false} --model sonnet$' ticks/args
}

@test "falls back to the .result text when structured_output is absent" {
  echo '{"type":"result","is_error":false,"result":"all plans verified. LOOP_DONE","total_cost_usd":0.1}' > ticks/1.out
  lr; [ "$status" -eq 0 ]; [ "$(cat ticks/count)" = "1" ]
}

@test "a marker in stderr or in a non-JSON stdout does not stop the loop" {
  echo 'tool said LOOP_DONE' > ticks/1.err
  echo 'LOOP_ESCALATE in plain text' > ticks/2.out
  tick 3 LOOP_DONE
  lr; [ "$status" -eq 0 ]; [ "$(cat ticks/count)" = "3" ]
}

@test "structured_output wins over a marker quoted in .result" {
  echo '{"type":"result","is_error":false,"result":"next run may print LOOP_ESCALATE","structured_output":{"marker":"TICK"},"total_cost_usd":0.1}' > ticks/1.out
  tick 2 LOOP_DONE
  lr; [ "$status" -eq 0 ]; [ "$(cat ticks/count)" = "2" ]
}

@test "total budget sums total_cost_usd and exits 7" {
  tick 1 TICK 1.5; tick 2 TICK 1.5; tick 3 TICK 1.5
  lr --total-budget 3; [ "$status" -eq 7 ]
  [ "$(cat ticks/count)" = "2" ]
  [[ "$output" == *"total budget"* ]]
}

@test "a terminated tick (exit 143) and is_error results count toward the failure stop" {
  echo '' > ticks/1.out; echo 143 > ticks/1.rc
  echo '{"type":"result","subtype":"error_max_budget_usd","is_error":true,"total_cost_usd":8}' > ticks/2.out
  echo '' > ticks/3.out; echo 143 > ticks/3.rc
  lr; [ "$status" -eq 6 ]
  [[ "$output" == *"exit 143"* ]]
}

@test "SIGTERM to the driver stops the running tick and exits 143" {
  cat > bin/claude <<'SH'
#!/usr/bin/env bash
date -u +%FT%TZ > .cc-sessions/hooks-alive
exec sleep 30
SH
  bash "$LR" --defer-wait 0 & pid=$!
  sleep 1; kill -TERM "$pid"
  rc=0; wait "$pid" || rc=$?
  [ "$rc" -eq 143 ]
  ! pgrep -f 'sleep 30' >/dev/null
}
