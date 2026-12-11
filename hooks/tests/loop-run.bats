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
cat "$FAKE_TICKS_DIR/$n.out" 2>/dev/null || echo "dispatched build"
exit "$(cat "$FAKE_TICKS_DIR/$n.rc" 2>/dev/null || echo 0)"
SH
  chmod +x "$FAKE_REPO/bin/claude"
  export PATH="$FAKE_REPO/bin:$PATH"
}
teardown() { teardown_fake_repo; }
lr() { run bash "$LR" --defer-wait 0 "$@"; }

@test "stops with 0 on LOOP_DONE and passes the unattended flags" {
  echo "tick one" > ticks/1.out; echo "LOOP_DONE" > ticks/2.out
  lr; [ "$status" -eq 0 ]
  [ "$(cat ticks/count)" = "2" ]
  grep -q -- '-p /blitz:next --loop --permission-mode auto --permission-prompts none --max-turns 80 --max-budget-usd 8' ticks/args
}

@test "LOOP_ESCALATE exits 10" {
  echo "LOOP_ESCALATE" > ticks/1.out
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
  echo "LOOP_DEFER" > ticks/1.out; echo "LOOP_DONE" > ticks/2.out
  lr; [ "$status" -eq 0 ]; [ "$(cat ticks/count)" = "2" ]
}

@test "three failed ticks with no marker exit 6" {
  for i in 1 2 3; do echo "boom" > "ticks/$i.out"; echo 1 > "ticks/$i.rc"; done
  lr; [ "$status" -eq 6 ]
}

@test "refuses --bare and permission overrides as extra flags" {
  lr -- --bare; [ "$status" -eq 2 ]
  lr -- --permission-mode=bypassPermissions; [ "$status" -eq 2 ]
  [ ! -f ticks/count ]
}

@test "budget and turns flags reach claude; extra flags pass through" {
  echo "LOOP_DONE" > ticks/1.out
  lr --budget 3 --max-turns 40 -- --model sonnet; [ "$status" -eq 0 ]
  grep -q -- '--max-turns 40 --max-budget-usd 3 --model sonnet' ticks/args
}
