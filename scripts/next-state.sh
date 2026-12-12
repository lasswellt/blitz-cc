#!/usr/bin/env bash
# next-state.sh: deterministic Observe step for /blitz:next (loop.md §next rows).
# Prints one JSON object and exits 0. Never writes anything.
#
#   {
#     "row": 0..5,                 // decision row per loop.md; tie-break 0 > 1 > 2 > 3 > 4 > 5
#     "reason": "<one line>",
#     "active_plan": "<slug>|null", "plan_priority": N|null (rows 2-4; row 0 fills both, and next_task,
#                                   with what rows 2-4 would pick, informational; kill switch keeps null),
#     "next_task": {id,title,role,files,verify,attempts} | null,
#     "in_progress": [id...], "blocked": [{plan,id,reason}], "escalate": [{plan,id,reason}],
#     "paused_plans": [slug...], "done_plans_unarchived": [slug...],
#     "check_stale": bool (report older than last tasks.json change; independent of result), "check_result": "PASS|CONDITIONAL|FAIL|none",
#     "inbox_pending": N, "sessions_waiting": N, "kill_switch": bool,
#     "loop_breaker": {open, reason, no_progress, same_error},
#     "check_rounds": N,           // row-3 ticks for active_plan since the last reset
#     "goal": {id,text,status,slug,research_doc,ticks,max_ticks,fast_path,fast_reason} | null,  // first open goal
#     "goal_step": "research" | "plan" | "close" | null,                    // row 5 only
#     "risk": "fast" | "standard" | "deep" | null   // active_plan's spec.md `risk:` (tasks.sh risk)
#   }
#
# Goals (docs/plans/goals.jsonl, scripts/goals.sh): the first goal whose status is pending,
# researched or active. Row 5 dispatches its next step instead of LOOP_DONE: pending →
# research, researched → plan --autonomous --review, active whose plan is archived or done →
# close. Row 1 when the goal spent max_ticks, or its plan is paused (plan-review REJECT).
# Fast path: a pending goal for which `goals.sh fastpath` holds (flagged --fast, risk null or
# fast, acceptance recorded, 1-3 named files that exist, `tasks.sh risk --paths` fast) gets
# goal_step plan with no research doc; goal.fast_path is true. A deep risk never takes it.
#
# Row 1 also fires for a fresh CONDITIONAL check report with every task done (needs a human ruling),
# for a fresh FAIL whose report filed nothing (`filed: []` in its frontmatter: no task can fix it),
# for a task blocked `check-recurring`, and for a plan that has run BLITZ_MAX_CHECK_ROUNDS (5)
# check ticks without a PASS (build/check convergence cap; build ticks reset the breaker, not this).
# A fresh FAIL report without a `filed:` key (older check) stays row 3 so check --fix retries.
# Row 1 also fires, after rows 2-4 found nothing, for a stalled plan: active, not all done, no task
# in_progress and none ready, because what is left is blocked (any reason) or waits on a blocked task.
#
# Loop circuit breaker (row 1): reads .cc-sessions/loop-ticks.jsonl, one line per
# `next --loop` tick ({row, plan, task, progress, error}), written by next Phase 4.
# Opens after BLITZ_LOOP_NO_PROGRESS_MAX (3) trailing build/check ticks with no
# progress, or BLITZ_LOOP_SAME_ERROR_MAX (5) trailing ticks with the same error.
# A line {"reset": true} (a human ruled) discards every earlier tick.
#
# Usage: next-state.sh [--plans-dir DIR] [--sessions-dir DIR] [--no-agent-view]
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../hooks/scripts/_lib/common.sh
. "$SCRIPT_DIR/../hooks/scripts/_lib/common.sh" 2>/dev/null || true

ROOT=$(git rev-parse --show-toplevel 2>/dev/null || pwd)
PLANS_DIR="${BLITZ_PLANS_DIR:-$ROOT/docs/plans}"
SESSIONS_DIR="${SESSIONS_DIR:-$ROOT/.cc-sessions}"
USE_AGENT_VIEW=1
while [ $# -gt 0 ]; do
  case "$1" in
    --plans-dir) PLANS_DIR="$2"; shift 2;;
    --sessions-dir) SESSIONS_DIR="$2"; shift 2;;
    --no-agent-view) USE_AGENT_VIEW=0; shift;;
    *) echo "next-state.sh: unknown flag $1" >&2; exit 2;;
  esac
done

fm_field() {  # fm_field <file> <key>: YAML frontmatter scalar, unquoted
  [ -f "$1" ] || return 0
  awk -v k="$2" 'NR==1 && $0 != "---" {exit} NR>1 && $0=="---" {exit} NR>1 && index($0, k":")==1 {sub("^" k ":[ ]*",""); gsub(/^"|"$/,""); print; exit}' "$1"
}
report_result() {  # report_result <plan-dir>
  local r; r=$(fm_field "$1/check-report.md" result)
  if [ -z "$r" ] && [ -f "$1/check-report.md" ]; then r=$(grep -m1 -oE '\b(PASS|CONDITIONAL|FAIL)\b' "$1/check-report.md" || true); fi
  printf '%s' "${r:-none}"
}

kill_switch=false; [ -f "$SESSIONS_DIR/STOP" ] && kill_switch=true
inbox_pending=0
if [ -f "$SESSIONS_DIR/inbox.jsonl" ]; then
  inbox_pending=$(jq -sc '[.[] | select(.status == "pending")] | length' "$SESSIONS_DIR/inbox.jsonl" 2>/dev/null || echo 0)
fi
sessions_waiting=0
if [ "$USE_AGENT_VIEW" -eq 1 ] && command -v claude >/dev/null 2>&1 && declare -F blitz_agent_view >/dev/null; then
  sessions_waiting=$(blitz_agent_view 2>/dev/null | jq -sc '[.[] | select((.waitingFor // null) != null)] | length' 2>/dev/null || echo 0)
fi
case "$inbox_pending$sessions_waiting" in *[!0-9]*) inbox_pending=0; sessions_waiting=0;; esac

NP_MAX="${BLITZ_LOOP_NO_PROGRESS_MAX:-3}"; SE_MAX="${BLITZ_LOOP_SAME_ERROR_MAX:-5}"
CR_MAX="${BLITZ_MAX_CHECK_ROUNDS:-5}"; case "$CR_MAX" in ''|*[!0-9]*) CR_MAX=5;; esac
case "$NP_MAX$SE_MAX" in *[!0-9]*) NP_MAX=3; SE_MAX=5;; esac
loop_breaker='{"open":false,"reason":null,"no_progress":0,"same_error":0}'
if [ -f "$SESSIONS_DIR/loop-ticks.jsonl" ]; then
  loop_breaker=$(jq -Rsc --argjson np "$NP_MAX" --argjson se "$SE_MAX" '
    [split("\n")[] | select(length > 0) | (try fromjson catch null) | select(type == "object")] as $all
    | ($all | map(.reset == true) | rindex(true)) as $r
    | (if $r == null then $all else $all[($r + 1):] end) as $ticks
    | [$ticks[] | select(.row == 2 or .row == 3)] as $work
    | ($work | reverse) as $rev
    | (($rev | map(.progress == true) | index(true)) // ($rev | length)) as $no_progress
    | ($rev[0].error // null) as $last_err
    | (if $last_err == null or $last_err == "" then 0
       else (($rev | map(.error == $last_err) | index(false)) // ($rev | length)) end) as $same_error
    | {no_progress: $no_progress, same_error: $same_error,
       open: ($no_progress >= $np or $same_error >= $se),
       reason: (def safe: tostring | gsub("[^A-Za-z0-9_.:/ -]"; "") | .[0:120];   # ledger is repo state (TB-1)
                if $no_progress >= $np then "\($no_progress) build/check ticks in a row made no progress (last: \($rev[0].plan // "?" | safe)/\($rev[0].task // "plan" | safe))"
                elif $same_error >= $se then "same error \($same_error) ticks in a row: \($last_err | safe)"
                else null end)}' "$SESSIONS_DIR/loop-ticks.jsonl" 2>/dev/null) \
    || loop_breaker='{"open":false,"reason":null,"no_progress":0,"same_error":0}'
fi

# Check rounds per plan: row-3 ticks since the last {"reset":true}, keyed by plan slug.
check_rounds='{}'
if [ -f "$SESSIONS_DIR/loop-ticks.jsonl" ]; then
  check_rounds=$(jq -Rsc '
    [split("\n")[] | select(length > 0) | (try fromjson catch null) | select(type == "object")] as $all
    | ($all | map(.reset == true) | rindex(true)) as $r
    | (if $r == null then $all else $all[($r + 1):] end)
    | [.[] | select(.row == 3 and ((.plan // "") | type == "string") and (.plan // "") != "")]
    | group_by(.plan) | map({key: .[0].plan, value: length}) | from_entries' "$SESSIONS_DIR/loop-ticks.jsonl" 2>/dev/null) \
    || check_rounds='{}'
fi

# Goal queue.
goal='null'; goal_plan=none
if [ -f "$PLANS_DIR/goals.jsonl" ]; then
  goal=$(jq -c 'select(type == "object" and (.status | IN("pending","researched","active")))
                | {id, text: ((.text // "") | .[0:500]), status, slug, research_doc, ticks: (.ticks // 0), max_ticks: (.max_ticks // 60)}' \
         "$PLANS_DIR/goals.jsonl" 2>/dev/null | head -1)
  [ -n "$goal" ] || goal='null'
  fast='{"fast_path":false,"reason":null}'
  gid=$(printf '%s' "$goal" | jq -r 'select(.status == "pending") | .id // empty' 2>/dev/null || true)
  if [ -n "$gid" ]; then
    # goals.sh fastpath is read-only: the one definition of the fast path (loop.reference.md §Goals).
    # Its reason quotes repo state (TB-1), so it is reduced to a safe charset.
    fast=$(BLITZ_PLANS_DIR="$PLANS_DIR" bash "$SCRIPT_DIR/goals.sh" fastpath "$gid" 2>/dev/null \
           | jq -c 'select(type == "object") | {fast_path: (.fast_path == true), reason: ((.reason // "") | tostring | gsub("[^A-Za-z0-9_.,:/ -]"; "") | .[0:200])}' 2>/dev/null) \
      || fast=''
    [ -n "$fast" ] || fast='{"fast_path":false,"reason":"goals.sh fastpath failed"}'
  fi
  goal=$(printf '%s' "$goal" | jq -c --argjson f "$fast" 'if . == null then null else . + {fast_path: $f.fast_path, fast_reason: $f.reason} end')
  gslug=$(printf '%s' "$goal" | jq -r '.slug // empty' 2>/dev/null || true)
  case "$gslug" in */*|.*) gslug="";; esac
  if [ -n "$gslug" ]; then
    if [ -f "$PLANS_DIR/$gslug/spec.md" ]; then
      gst=$(fm_field "$PLANS_DIR/$gslug/spec.md" status); goal_plan="${gst:-active}"
    else
      goal_plan=gone
    fi
  fi
fi

# Scan plans. Rows travel over stdin, never argv: one plan's tasks.json can exceed
# the 128 KiB per-argument limit (MAX_ARG_STRLEN) and jq then fails with E2BIG.
plans_rows=''
if [ -d "$PLANS_DIR" ]; then
  for d in "$PLANS_DIR"/*/; do
    [ -d "$d" ] || continue
    slug=$(basename "$d")
    [ "$slug" = "archive" ] && continue
    [ -f "$d/tasks.json" ] || continue
    status=$(fm_field "$d/spec.md" status); [ -n "$status" ] || status="active"
    prio=$(fm_field "$d/spec.md" priority)
    case "$prio" in P0|p0) prio=0;; P1|p1) prio=1;; P2|p2) prio=2;; ''|*[!0-9]*) prio=100;; esac
    created=$(fm_field "$d/spec.md" created); [ -n "$created" ] || created="9999-12-31"
    risk=$(fm_field "$d/spec.md" risk); case "$risk" in fast|standard|deep) ;; *) risk="";; esac
    result=$(report_result "$d")
    updated=$(jq -r '.updated // ""' "$d/tasks.json" 2>/dev/null)
    rts=$(fm_field "$d/check-report.md" ts)
    filed=$(fm_field "$d/check-report.md" filed)
    filed_none=false; case "$filed" in '[]'|'[ ]') filed_none=true;; esac
    stale=true
    # stale = freshness only (report older than the last tasks.json change, or no ts);
    # the result (PASS|CONDITIONAL|FAIL) is judged separately in the decision block.
    if [ -n "$rts" ] && [ ! "$rts" \< "$updated" ]; then stale=false; fi
    row=$(jq -c --arg slug "$slug" --arg status "$status" --argjson prio "$prio" --arg created "$created" --arg result "$result" --argjson stale "$stale" --argjson filed_none "$filed_none" --arg risk "$risk" '
      {slug:$slug, status:$status, risk:(if $risk == "" then null else $risk end), priority:$prio, created:$created, check_result:$result, check_stale:$stale, filed_none:$filed_none,
       tasks:.tasks,
       done:(.tasks | map(select(.status=="done") | .id)),
       in_progress:[.tasks[] | select(.status=="in_progress") | .id],
       blocked:[.tasks[] | select(.status=="blocked") | {id, reason:(.blocked_reason // "unknown")}],
       open_ready:([.tasks[] | select(.status=="open")] as $open | (.tasks | map(select(.status=="done") | .id)) as $done
                   | [$open[] | select(all(.depends_on[]?; . as $x | $done | index($x) != null))] | map({id,title,role,files,verify,attempts})),
       open_waiting:[.tasks[] | select(.status=="open") | .id],
       all_done:((.tasks | length) > 0 and all(.tasks[]; .status=="done"))}' "$d/tasks.json" 2>/dev/null) || continue
    plans_rows+="$row"$'\n'
  done
fi

printf '%s' "$plans_rows" | jq -sc --argjson inbox "$inbox_pending" --argjson waiting "$sessions_waiting" --argjson kill "$kill_switch" --argjson breaker "$loop_breaker" \
  --argjson rounds "$check_rounds" --argjson crmax "$CR_MAX" --argjson goal "$goal" --arg gplan "$goal_plan" '
  . as $plans
  | ($plans | map(select(.status=="active")) | sort_by(.priority, .created, .slug)
     | map(. + {check_rounds: ($rounds[.slug] // 0)})) as $active
  | ([$active[] | .blocked[] as $b | {plan:.slug, id:$b.id, reason:$b.reason}]) as $blocked
  | ([$blocked[] | select(.reason | IN("hard_spec","oracle-underivable","test-assertion-suspect","check-recurring"))]) as $escalate
  | ([$active[] | select((.in_progress | length) > 0 or (.open_ready | length) > 0)] | .[0]) as $work
  | ([$active[] | select(.all_done and (.check_stale | not) and .check_result == "CONDITIONAL")] | .[0]) as $ruling
  | ([$active[] | select(.all_done and (.check_stale | not) and .check_result == "FAIL" and .filed_none)] | .[0]) as $unfileable
  | ([$active[] | select(.check_rounds >= $crmax and ((.all_done and (.check_stale | not) and .check_result == "PASS") | not))] | .[0]) as $capped
  | ([$active[] | select(.all_done and (.check_stale or (.check_result | IN("PASS","CONDITIONAL") | not)))] | .[0]) as $needs_check
  | ([$active[] | select(.all_done and (.check_stale | not) and .check_result == "PASS")] | .[0]) as $verified
  | ([$active[] | select((.tasks | length) > 0 and (.all_done | not) and (.in_progress | length) == 0 and (.open_ready | length) == 0
                         and ((.blocked | length) > 0 or (.open_waiting | length) > 0))] | .[0]) as $stalled
  | ($work // $needs_check // $verified // $ruling) as $pick
  | (if $work == null then null
     elif ($work.in_progress | length) > 0 then ($work.tasks[] | select(.id == $work.in_progress[0]) | {id,title,role,files,verify,attempts})
     else $work.open_ready[0] end) as $work_task
  | {
      kill_switch: $kill, inbox_pending: $inbox, sessions_waiting: $waiting,
      paused_plans: [$plans[] | select(.status=="paused") | .slug],
      done_plans_unarchived: [$plans[] | select(.status=="done") | .slug],
      blocked: $blocked, escalate: $escalate, loop_breaker: $breaker
    }
  | . + {check_rounds: ($pick.check_rounds // 0), goal: $goal, goal_step: null}
  | if $kill then . + {plan_priority:null, row:0, reason:"kill switch .cc-sessions/STOP present", active_plan:null, next_task:null, in_progress:[], check_stale:false, check_result:"none"}
    elif ($inbox > 0 or $waiting > 0) then . + {plan_priority:null, row:0, reason:"inbox pending or a session is waiting for input",
          active_plan:($pick.slug // null), plan_priority:($pick.priority // null), next_task:$work_task, in_progress:[], check_stale:false, check_result:"none"}
    elif ($escalate | length) > 0 then . + {plan_priority:null, row:1, reason:"blocked task needs a human: \($escalate[0].plan)/\($escalate[0].id) (\($escalate[0].reason))", active_plan:$escalate[0].plan, next_task:null, in_progress:[], check_stale:false, check_result:"none"}
    elif $breaker.open then . + {plan_priority:null, row:1, reason:"loop circuit breaker: \($breaker.reason)", active_plan:null, next_task:null, in_progress:[], check_stale:false, check_result:"none"}
    elif $goal != null and $goal.ticks >= $goal.max_ticks then . + {plan_priority:null, row:1, reason:"goal budget: \($goal.id) spent \($goal.ticks)/\($goal.max_ticks) ticks", active_plan:($goal.slug // null), next_task:null, in_progress:[], check_stale:false, check_result:"none"}
    elif $goal != null and $goal.status == "active" and $gplan == "paused" then . + {plan_priority:null, row:1, reason:"goal \($goal.id) plan \($goal.slug) is paused (plan-review REJECT or parked)", active_plan:$goal.slug, next_task:null, in_progress:[], check_stale:false, check_result:"none"}
    elif $capped != null then . + {plan_priority:$capped.priority, row:1, reason:"check-cycle cap: \($capped.slug) ran \($capped.check_rounds) check rounds without PASS (BLITZ_MAX_CHECK_ROUNDS=\($crmax))", active_plan:$capped.slug, next_task:null, in_progress:[], check_stale:false, check_result:$capped.check_result, check_rounds:$capped.check_rounds}
    elif $unfileable != null then . + {plan_priority:$unfileable.priority, row:1, reason:"check FAIL with nothing fileable as a task: \($unfileable.slug)", active_plan:$unfileable.slug, next_task:null, in_progress:[], check_stale:false, check_result:"FAIL"}
    elif $ruling != null then . + {plan_priority:$ruling.priority, row:1, reason:"check CONDITIONAL needs a ruling: \($ruling.slug)", active_plan:$ruling.slug, next_task:null, in_progress:[], check_stale:false, check_result:"CONDITIONAL"}
    elif $work != null then . + {row:2, reason:"open work in \($work.slug)", active_plan:$work.slug, plan_priority:$work.priority,
          next_task:$work_task,
          in_progress:$work.in_progress, check_stale:$work.check_stale, check_result:$work.check_result}
    elif $needs_check != null then . + {row:3, reason:"all tasks done in \($needs_check.slug); check report missing, stale, or not PASS", active_plan:$needs_check.slug, plan_priority:$needs_check.priority, next_task:null, in_progress:[], check_stale:true, check_result:$needs_check.check_result}
    elif $verified != null then . + {row:4, reason:"\($verified.slug) verified PASS; mark done, learn, archive; ship is slash-only", active_plan:$verified.slug, plan_priority:$verified.priority, next_task:null, in_progress:[], check_stale:false, check_result:"PASS"}
    elif $stalled != null then . + {plan_priority:$stalled.priority, row:1, active_plan:$stalled.slug, next_task:null, in_progress:[], check_stale:false, check_result:"none",
          reason:(def safe: tostring | gsub("[^A-Za-z0-9_.:/ -]"; "") | .[0:80];
                  if ($stalled.blocked | length) > 0
                  then "plan \($stalled.slug) stalled: only blocked tasks remain (\($stalled.blocked[0].id | safe) \($stalled.blocked[0].reason | safe))"
                  else "plan \($stalled.slug) stalled: no task is ready (\($stalled.open_waiting[0] | safe) waits on a task that is not done)" end)}
    elif $goal != null and $goal.status == "pending" and $goal.fast_path then . + {plan_priority:null, row:5, reason:"goal \($goal.id) pending, fast path (\($goal.fast_reason)): skip research, plan it with --review", active_plan:null, next_task:null, in_progress:[], check_stale:false, check_result:"none", goal_step:"plan"}
    elif $goal != null and $goal.status == "pending" then . + {plan_priority:null, row:5, reason:"goal \($goal.id) pending: research it\(if ($goal.fast_reason // "not flagged --fast") == "not flagged --fast" then "" else " (fast path refused: \($goal.fast_reason))" end)", active_plan:null, next_task:null, in_progress:[], check_stale:false, check_result:"none", goal_step:"research"}
    elif $goal != null and $goal.status == "researched" then . + {plan_priority:null, row:5, reason:"goal \($goal.id) researched: plan it with --review", active_plan:null, next_task:null, in_progress:[], check_stale:false, check_result:"none", goal_step:"plan"}
    elif $goal != null and $goal.status == "active" and ($gplan | IN("gone","done")) then . + {plan_priority:null, row:5, reason:"goal \($goal.id) plan \($goal.slug) finished: close the goal", active_plan:null, next_task:null, in_progress:[], check_stale:false, check_result:"none", goal_step:"close"}
    elif $goal != null and $goal.status == "active" then . + {plan_priority:null, row:1, reason:"goal \($goal.id) plan \($goal.slug) is active with no open work and no check to run", active_plan:$goal.slug, next_task:null, in_progress:[], check_stale:false, check_result:"none"}
    else . + {plan_priority:null, row:5, reason:"no active plan with open work", active_plan:null, next_task:null, in_progress:[], check_stale:false, check_result:"none"} end
  | . as $o | . + {risk: ([$plans[] | select(.slug == $o.active_plan) | .risk] | .[0] // null)}'
