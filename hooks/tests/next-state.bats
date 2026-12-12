#!/usr/bin/env bats
# Tests for scripts/next-state.sh: Observe step for /blitz:next (loop.md rows 0–5)
load '_helpers'

setup()    { command -v jq >/dev/null || skip "jq not installed"; setup_fake_repo; export BLITZ_PLANS_DIR="$FAKE_REPO/docs/plans"; TASKS="$HOOKS_DIR/../../scripts/tasks.sh"; NS="$HOOKS_DIR/../../scripts/next-state.sh"; }
teardown() { teardown_fake_repo; }
ns() { run bash "$NS" --plans-dir "$BLITZ_PLANS_DIR" --sessions-dir "$FAKE_REPO/.cc-sessions" --no-agent-view; }
spec() { mkdir -p "$BLITZ_PLANS_DIR/$1"; printf -- '---\nstatus: %s\npriority: %s\ncreated: 2026-09-19\n---\n# %s\n' "$2" "${3:-10}" "$1" > "$BLITZ_PLANS_DIR/$1/spec.md"; }

@test "row 5 when no plans exist" {
  ns; [ "$status" -eq 0 ]; [ "$(printf '%s' "$output" | jq -r .row)" = "5" ]
}

@test "row 2 with the next ready task" {
  spec demo active
  bash "$TASKS" add demo --id T-001 --title "a" --verify-cmd "true" >/dev/null
  bash "$TASKS" add demo --id T-002 --title "b" --depends T-001 --verify-cmd "true" >/dev/null
  ns; [ "$(printf '%s' "$output" | jq -r .row)" = "2" ]
  [ "$(printf '%s' "$output" | jq -r .next_task.id)" = "T-001" ]
  [ "$(printf '%s' "$output" | jq -r .active_plan)" = "demo" ]
}

@test "row 3 when all tasks done and no check report" {
  spec demo active
  bash "$TASKS" add demo --id T-001 --title "a" --verify-cmd "true" >/dev/null
  bash "$TASKS" verify demo T-001 >/dev/null
  ns; [ "$(printf '%s' "$output" | jq -r .row)" = "3" ]
}

@test "row 4 when check report is a fresh PASS" {
  spec demo active
  bash "$TASKS" add demo --id T-001 --title "a" --verify-cmd "true" >/dev/null
  bash "$TASKS" verify demo T-001 >/dev/null
  printf -- '---\nresult: PASS\nts: 2999-01-01T00:00:00Z\n---\n' > "$BLITZ_PLANS_DIR/demo/check-report.md"
  ns; [ "$(printf '%s' "$output" | jq -r .row)" = "4" ]
}

@test "row 1 when a task is blocked on a human-only reason" {
  spec demo active
  bash "$TASKS" add demo --id T-001 --title "a" --verify-cmd "true" >/dev/null
  bash "$TASKS" set demo T-001 blocked_reason=hard_spec >/dev/null
  ns; [ "$(printf '%s' "$output" | jq -r .row)" = "1" ]
  [ "$(printf '%s' "$output" | jq -r '.escalate[0].id')" = "T-001" ]
}

@test "row 0 when the inbox has a pending item or the kill switch is set" {
  spec demo active
  bash "$TASKS" add demo --id T-001 --title "a" --verify-cmd "true" >/dev/null
  echo '{"ts":"t","id":"inb-1","kind":"needs_input","status":"pending","text":"x"}' > "$FAKE_REPO/.cc-sessions/inbox.jsonl"
  ns; [ "$(printf '%s' "$output" | jq -r .row)" = "0" ]
  rm "$FAKE_REPO/.cc-sessions/inbox.jsonl"; touch "$FAKE_REPO/.cc-sessions/STOP"
  ns; [ "$(printf '%s' "$output" | jq -r .row)" = "0" ]; [ "$(printf '%s' "$output" | jq -r .kill_switch)" = "true" ]
}

@test "paused plans are reported and never selected; priority orders active plans" {
  spec low active 50; spec high active 1; spec off paused
  bash "$TASKS" add low --id T-001 --title "a" --verify-cmd "true" >/dev/null
  bash "$TASKS" add high --id T-001 --title "a" --verify-cmd "true" >/dev/null
  bash "$TASKS" add off --id T-001 --title "a" --verify-cmd "true" >/dev/null
  ns; [ "$(printf '%s' "$output" | jq -r .active_plan)" = "high" ]
  [ "$(printf '%s' "$output" | jq -r '.paused_plans[0]')" = "off" ]
}

@test "active plans order by priority, then created, then slug; plan_priority is null off rows 2-4" {
  mkdir -p "$BLITZ_PLANS_DIR/older" "$BLITZ_PLANS_DIR/newer"
  printf -- '---\nstatus: active\npriority: P1\ncreated: 2026-09-18\n---\n' > "$BLITZ_PLANS_DIR/newer/spec.md"
  printf -- '---\nstatus: active\npriority: P1\ncreated: 2026-09-01\n---\n' > "$BLITZ_PLANS_DIR/older/spec.md"
  bash "$TASKS" add newer --id T-001 --title "a" --verify-cmd "true" >/dev/null
  bash "$TASKS" add older --id T-001 --title "a" --verify-cmd "true" >/dev/null
  ns; [ "$(printf '%s' "$output" | jq -r .active_plan)" = "older" ]
  [ "$(printf '%s' "$output" | jq -r .plan_priority)" = "1" ]
  rm -rf "$BLITZ_PLANS_DIR/older" "$BLITZ_PLANS_DIR/newer"
  ns; [ "$(printf '%s' "$output" | jq -r .row)" = "5" ]
  [ "$(printf '%s' "$output" | jq -r '.plan_priority')" = "null" ]
}

@test "plans larger than one argv string (128 KiB) still produce state" {
  spec big active
  bash "$TASKS" add big --id T-001 --title "a" --verify-cmd "true" >/dev/null
  head -c 200000 /dev/zero | tr '\0' x > "$BATS_TEST_TMPDIR/pad"
  jq --rawfile pad "$BATS_TEST_TMPDIR/pad" '.tasks[0].notes = $pad' "$BLITZ_PLANS_DIR/big/tasks.json" > "$BATS_TEST_TMPDIR/tasks.json"
  mv "$BATS_TEST_TMPDIR/tasks.json" "$BLITZ_PLANS_DIR/big/tasks.json"
  [ "$(stat -c %s "$BLITZ_PLANS_DIR/big/tasks.json")" -gt 131072 ]
  ns; [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r .row)" = "2" ]
  [ "$(printf '%s' "$output" | jq -r .next_task.id)" = "T-001" ]
}

tick() {  # tick <row> <progress> <error>
  mkdir -p "$FAKE_REPO/.cc-sessions"
  jq -nc --argjson r "$1" --argjson p "$2" --arg e "$3" '{row:$r, plan:"demo", task:"T-001", progress:$p, error:(if $e == "" then null else $e end)}' \
    >> "$FAKE_REPO/.cc-sessions/loop-ticks.jsonl"
}

@test "loop breaker: three build ticks without progress open it (row 1, before open work)" {
  spec demo active
  bash "$TASKS" add demo --id T-001 --title "a" --verify-cmd "false" >/dev/null
  tick 2 false ""; tick 2 false ""; tick 2 false ""
  ns; [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r .row)" = "1" ]
  printf '%s' "$output" | jq -e '.loop_breaker.open and (.reason | startswith("loop circuit breaker"))'
}

@test "loop breaker: a progress tick resets the no-progress run" {
  spec demo active
  bash "$TASKS" add demo --id T-001 --title "a" --verify-cmd "true" >/dev/null
  tick 2 false ""; tick 2 false ""; tick 2 true ""; tick 2 false ""
  ns; [ "$(printf '%s' "$output" | jq -r .row)" = "2" ]
  [ "$(printf '%s' "$output" | jq -r .loop_breaker.no_progress)" = "1" ]
}

@test "loop breaker: the same error five ticks running opens it even with progress" {
  BLITZ_LOOP_NO_PROGRESS_MAX=99
  export BLITZ_LOOP_NO_PROGRESS_MAX
  for i in 1 2 3 4 5; do tick 2 true "T-001:tsc TS2322"; done
  ns; [ "$(printf '%s' "$output" | jq -r .row)" = "1" ]
  [ "$(printf '%s' "$output" | jq -r .loop_breaker.same_error)" = "5" ]
}

@test "loop breaker: a reset line discards earlier ticks; rows 0/4/5 never count" {
  tick 2 false ""; tick 2 false ""; tick 2 false ""
  printf '{"reset":true}\n' >> "$FAKE_REPO/.cc-sessions/loop-ticks.jsonl"
  tick 5 false ""; tick 0 false ""; tick 2 false ""
  ns; [ "$(printf '%s' "$output" | jq -r .loop_breaker.open)" = "false" ]
  [ "$(printf '%s' "$output" | jq -r .loop_breaker.no_progress)" = "1" ]
}

@test "loop breaker: a corrupt ledger line is skipped, not fatal" {
  tick 2 false ""
  printf 'not json\n' >> "$FAKE_REPO/.cc-sessions/loop-ticks.jsonl"
  ns; [ "$status" -eq 0 ]
  printf '%s' "$output" | jq -e '.loop_breaker.no_progress == 1'
}

done_plan() { spec demo active; bash "$TASKS" add demo --id T-001 --title "a" --verify-cmd "true" >/dev/null; bash "$TASKS" verify demo T-001 >/dev/null; }

@test "row 1 when all done and the fresh check report is CONDITIONAL" {
  done_plan
  printf -- '---\nresult: CONDITIONAL\nts: 2999-01-01T00:00:00Z\n---\n' > "$BLITZ_PLANS_DIR/demo/check-report.md"
  ns; [ "$(printf '%s' "$output" | jq -r .row)" = "1" ]
  [ "$(printf '%s' "$output" | jq -r .reason)" = "check CONDITIONAL needs a ruling: demo" ]
  [ "$(printf '%s' "$output" | jq -r .active_plan)" = "demo" ]
}

@test "row 3 when all done and the fresh check report is FAIL" {
  done_plan
  printf -- '---\nresult: FAIL\nts: 2999-01-01T00:00:00Z\n---\n' > "$BLITZ_PLANS_DIR/demo/check-report.md"
  ns; [ "$(printf '%s' "$output" | jq -r .row)" = "3" ]
}

@test "row 3 when the CONDITIONAL report is older than the last tasks.json change" {
  done_plan
  printf -- '---\nresult: CONDITIONAL\nts: 2000-01-01T00:00:00Z\n---\n' > "$BLITZ_PLANS_DIR/demo/check-report.md"
  ns; [ "$(printf '%s' "$output" | jq -r .row)" = "3" ]
}

@test "row 0 with an inbox item still names the plan and next task" {
  spec demo active
  bash "$TASKS" add demo --id T-001 --title "a" --verify-cmd "true" >/dev/null
  echo '{"ts":"t","id":"inb-1","kind":"needs_input","status":"pending","text":"x"}' > "$FAKE_REPO/.cc-sessions/inbox.jsonl"
  ns; [ "$(printf '%s' "$output" | jq -r .row)" = "0" ]
  [ "$(printf '%s' "$output" | jq -r .active_plan)" = "demo" ]
  [ "$(printf '%s' "$output" | jq -r .next_task.id)" = "T-001" ]
}

verified_plan() {  # verified_plan <slug>: one verified task
  spec "$1" active
  bash "$TASKS" add "$1" --id T-001 --title "a" --verify-cmd "true" >/dev/null
  bash "$TASKS" verify "$1" T-001 >/dev/null
}
write_report() {  # write_report <slug> <result> [filed-line]
  printf -- '---\nresult: %s\nts: 2999-01-01T00:00:00Z\n%s\n---\n' "$2" "${3:-}" > "$BLITZ_PLANS_DIR/$1/check-report.md"
}

@test "a check-recurring blocked task escalates (row 1)" {
  spec demo active
  bash "$TASKS" add demo --id T-001 --title "a" --verify-cmd "true" >/dev/null
  bash "$TASKS" set demo T-001 blocked_reason=check-recurring >/dev/null
  ns; [ "$(printf '%s' "$output" | jq -r .row)" = "1" ]
  printf '%s' "$output" | jq -r .reason | grep -q check-recurring
}

@test "fresh FAIL that filed nothing escalates instead of re-checking" {
  verified_plan demo; write_report demo FAIL 'filed: []'
  ns; [ "$(printf '%s' "$output" | jq -r .row)" = "1" ]
  printf '%s' "$output" | jq -r .reason | grep -q "nothing fileable"
}

@test "fresh FAIL without a filed key (older check) stays row 3" {
  verified_plan demo; write_report demo FAIL
  ns; [ "$(printf '%s' "$output" | jq -r .row)" = "3" ]
}

@test "FAIL that filed a task goes back to build (row 2)" {
  verified_plan demo
  bash "$TASKS" add demo --id T-002 --title "fix" --origin check --verify-cmd "true" >/dev/null
  write_report demo FAIL 'filed: [T-002]'
  ns; [ "$(printf '%s' "$output" | jq -r .row)" = "2" ]
  [ "$(printf '%s' "$output" | jq -r .next_task.id)" = "T-002" ]
}

@test "check-cycle cap: BLITZ_MAX_CHECK_ROUNDS row-3 ticks without PASS escalate" {
  verified_plan demo
  bash "$TASKS" add demo --id T-002 --title "fix" --origin check --verify-cmd "true" >/dev/null
  for i in 1 2 3; do printf '{"row":3,"plan":"demo","progress":true}\n{"row":2,"plan":"demo","progress":true}\n' >> .cc-sessions/loop-ticks.jsonl; done
  BLITZ_MAX_CHECK_ROUNDS=3 ns
  [ "$(printf '%s' "$output" | jq -r .row)" = "1" ]
  printf '%s' "$output" | jq -r .reason | grep -q "check-cycle cap"
  [ "$(printf '%s' "$output" | jq -r .check_rounds)" = "3" ]
}

@test "check rounds count only since the last reset and only for that plan" {
  verified_plan demo
  printf '{"row":3,"plan":"demo"}\n{"row":3,"plan":"demo"}\n{"reset":true}\n{"row":3,"plan":"other"}\n{"row":3,"plan":"demo"}\n' > .cc-sessions/loop-ticks.jsonl
  BLITZ_MAX_CHECK_ROUNDS=2 ns
  [ "$(printf '%s' "$output" | jq -r .row)" = "3" ]
  [ "$(printf '%s' "$output" | jq -r .check_rounds)" = "1" ]
}

@test "a fresh PASS is not capped" {
  verified_plan demo; write_report demo PASS
  for i in 1 2 3 4 5 6; do echo '{"row":3,"plan":"demo","progress":true}' >> .cc-sessions/loop-ticks.jsonl; done
  ns; [ "$(printf '%s' "$output" | jq -r .row)" = "4" ]
}

# --- goals (docs/plans/goals.jsonl) ---
GOALS() { bash "$HOOKS_DIR/../../scripts/goals.sh" "$@"; }

@test "goal: no goals keeps row 5 LOOP_DONE with goal null" {
  ns; [ "$(printf '%s' "$output" | jq -r .row)" = "5" ]
  [ "$(printf '%s' "$output" | jq -r .goal)" = "null" ]; [ "$(printf '%s' "$output" | jq -r .goal_step)" = "null" ]
}

@test "goal: pending → row 5 research; researched → row 5 plan" {
  GOALS add "Add CSV export" >/dev/null
  ns; [ "$(printf '%s' "$output" | jq -r .row)" = "5" ]; [ "$(printf '%s' "$output" | jq -r .goal_step)" = "research" ]
  [ "$(printf '%s' "$output" | jq -r .goal.id)" = "G-001" ]
  GOALS set G-001 research_doc=docs/research/2026-12-11_csv.md status=researched >/dev/null
  ns; [ "$(printf '%s' "$output" | jq -r .goal_step)" = "plan" ]
}

@test "goal: an active plan's work outranks the goal step" {
  GOALS add "Add CSV export" >/dev/null
  spec demo active
  bash "$TASKS" add demo --id T-001 --title "a" --verify-cmd "true" >/dev/null
  ns; [ "$(printf '%s' "$output" | jq -r .row)" = "2" ]
}

@test "goal: active with its plan paused escalates; archived plan closes the goal" {
  GOALS add "Add CSV export" >/dev/null
  GOALS set G-001 research_doc=docs/research/x.md status=researched slug=csv-export status=active >/dev/null
  spec csv-export paused
  bash "$TASKS" add csv-export --id T-001 --title "a" --verify-cmd "true" >/dev/null
  ns; [ "$(printf '%s' "$output" | jq -r .row)" = "1" ]; printf '%s' "$output" | jq -r .reason | grep -q paused
  rm -rf "$BLITZ_PLANS_DIR/csv-export"
  ns; [ "$(printf '%s' "$output" | jq -r .row)" = "5" ]; [ "$(printf '%s' "$output" | jq -r .goal_step)" = "close" ]
}

@test "goal: spent max_ticks escalates even while its plan has work" {
  GOALS add "Add CSV export" --max-ticks 2 >/dev/null
  GOALS set G-001 research_doc=docs/research/x.md status=researched slug=demo status=active >/dev/null
  spec demo active
  bash "$TASKS" add demo --id T-001 --title "a" --verify-cmd "true" >/dev/null
  GOALS tick G-001 >/dev/null; GOALS tick G-001 >/dev/null
  ns; [ "$(printf '%s' "$output" | jq -r .row)" = "1" ]; printf '%s' "$output" | jq -r .reason | grep -q "goal budget"
}

@test "goal: done and escalated goals are skipped" {
  GOALS add "one" >/dev/null; GOALS add "two" >/dev/null
  GOALS set G-001 status=escalated >/dev/null
  ns; [ "$(printf '%s' "$output" | jq -r .goal.id)" = "G-002" ]
  GOALS set G-002 status=done >/dev/null
  ns; [ "$(printf '%s' "$output" | jq -r .goal_step)" = "null" ]; [ "$(printf '%s' "$output" | jq -r .row)" = "5" ]
}

@test "goal: fast path skips research and plans; a refused fast path names why" {
  git init -q . && git config user.email t@t && git config user.name t
  mkdir -p src; echo x > src/widget.ts
  GOALS add "Round half up in src/widget.ts" --fast --accept "widget rounds 2.5 to 3" >/dev/null
  ns; [ "$(printf '%s' "$output" | jq -r .row)" = "5" ]; [ "$(printf '%s' "$output" | jq -r .goal_step)" = "plan" ]
  [ "$(printf '%s' "$output" | jq -r .goal.fast_path)" = "true" ]
  printf '%s' "$output" | jq -r .reason | grep -q "fast path (1 acceptance, files src/widget.ts, tasks.sh risk fast): skip research"
  rm src/widget.ts
  ns; [ "$(printf '%s' "$output" | jq -r .goal_step)" = "research" ]
  [ "$(printf '%s' "$output" | jq -r .goal.fast_path)" = "false" ]
  printf '%s' "$output" | jq -r .reason | grep -q "fast path refused: src/widget.ts no longer exists"
}

@test "goal: a deep risk never takes the fast path; an unflagged goal researches with no refusal note" {
  git init -q . && git config user.email t@t && git config user.name t
  mkdir -p src; echo x > src/widget.ts
  GOALS add "Round half up in src/widget.ts" --fast --accept "widget rounds" >/dev/null
  jq -c '.risk = "deep"' "$BLITZ_PLANS_DIR/goals.jsonl" > "$BLITZ_PLANS_DIR/g.t" && mv "$BLITZ_PLANS_DIR/g.t" "$BLITZ_PLANS_DIR/goals.jsonl"
  ns; [ "$(printf '%s' "$output" | jq -r .goal_step)" = "research" ]
  printf '%s' "$output" | jq -r .reason | grep -q "fast path refused: intake risk is deep"
  GOALS set G-001 status=done >/dev/null; GOALS add "Plain goal" >/dev/null
  ns; [ "$(printf '%s' "$output" | jq -r .reason)" = "goal G-002 pending: research it" ]
  [ "$(printf '%s' "$output" | jq -r .goal.fast_path)" = "false" ]
}

@test "risk reports the active plan's spec.md risk, null when absent or invalid" {
  spec demo active
  bash "$TASKS" add demo --id T-001 --title "a" --verify-cmd "true" >/dev/null
  ns; [ "$(printf '%s' "$output" | jq -r .risk)" = "null" ]
  sed -i 's/^status: active$/status: active\nrisk: deep/' "$BLITZ_PLANS_DIR/demo/spec.md"
  ns; [ "$(printf '%s' "$output" | jq -r .risk)" = "deep" ]
  sed -i 's/^risk: deep$/risk: extreme/' "$BLITZ_PLANS_DIR/demo/spec.md"
  ns; [ "$(printf '%s' "$output" | jq -r .risk)" = "null" ]
}

# --- stalled plans: only blocked tasks left, or open tasks waiting on them ---
@test "stalled: a non-escalating blocked task with the rest done escalates instead of LOOP_DONE" {
  spec demo active 3
  bash "$TASKS" add demo --id T-001 --title "a" --verify-cmd "true" >/dev/null
  bash "$TASKS" add demo --id T-002 --title "b" --verify-cmd "true" >/dev/null
  bash "$TASKS" verify demo T-001 >/dev/null
  bash "$TASKS" set demo T-002 blocked_reason=circuit-breaker >/dev/null
  ns; [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -r .row)" = "1" ]
  [ "$(printf '%s' "$output" | jq -r .active_plan)" = "demo" ]
  [ "$(printf '%s' "$output" | jq -r .plan_priority)" = "3" ]
  [ "$(printf '%s' "$output" | jq -r .reason)" = "plan demo stalled: only blocked tasks remain (T-002 circuit-breaker)" ]
  [ "$(printf '%s' "$output" | jq -c .escalate)" = "[]" ]
}

@test "stalled: an open task that depends on a blocked one escalates" {
  spec demo active
  bash "$TASKS" add demo --id T-001 --title "a" --verify-cmd "true" >/dev/null
  bash "$TASKS" add demo --id T-002 --title "b" --depends T-001 --verify-cmd "true" >/dev/null
  bash "$TASKS" set demo T-001 blocked_reason=dependency-missing >/dev/null
  ns; [ "$(printf '%s' "$output" | jq -r .row)" = "1" ]
  printf '%s' "$output" | jq -r .reason | grep -qF "plan demo stalled: only blocked tasks remain (T-001 dependency-missing)"
  [ "$(printf '%s' "$output" | jq -r .next_task)" = "null" ]
}

@test "stalled: a blocked task does not stop other ready work or another plan" {
  spec demo active 1; spec other active 2
  bash "$TASKS" add demo --id T-001 --title "a" --verify-cmd "true" >/dev/null
  bash "$TASKS" add demo --id T-002 --title "b" --verify-cmd "true" >/dev/null
  bash "$TASKS" set demo T-001 blocked_reason=scope-expansion-needed >/dev/null
  ns; [ "$(printf '%s' "$output" | jq -r .row)" = "2" ]; [ "$(printf '%s' "$output" | jq -r .next_task.id)" = "T-002" ]
  bash "$TASKS" verify demo T-002 >/dev/null
  bash "$TASKS" add other --id T-001 --title "c" --verify-cmd "true" >/dev/null
  ns; [ "$(printf '%s' "$output" | jq -r .row)" = "2" ]; [ "$(printf '%s' "$output" | jq -r .active_plan)" = "other" ]
}

@test "stalled: a goal plan with only blocked tasks names the stall, not 'no open work'" {
  GOALS add "Add CSV export" >/dev/null
  GOALS set G-001 research_doc=docs/research/x.md status=researched slug=csv-export status=active >/dev/null
  spec csv-export active
  bash "$TASKS" add csv-export --id T-001 --title "a" --verify-cmd "true" >/dev/null
  bash "$TASKS" set csv-export T-001 blocked_reason=ratchet:coverage >/dev/null
  ns; [ "$(printf '%s' "$output" | jq -r .row)" = "1" ]
  [ "$(printf '%s' "$output" | jq -r .active_plan)" = "csv-export" ]
  [ "$(printf '%s' "$output" | jq -r .reason)" = "plan csv-export stalled: only blocked tasks remain (T-001 ratchet:coverage)" ]
}
