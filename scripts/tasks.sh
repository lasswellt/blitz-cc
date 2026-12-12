#!/usr/bin/env bash
# tasks.sh: the only writer of docs/plans/<slug>/tasks.json (blitz-tasks/1.0).
#
# Usage:
#   tasks.sh init   <plan>
#   tasks.sh list   <plan> [--status open|in_progress|done|blocked] [--json]
#   tasks.sh add    <plan> --id T-001 --title "..." [--role backend|frontend|infra|test]
#                   [--files a,b] [--depends T-000,T-002] [--origin plan|audit|check|learn|issue:N]
#                   --verify-cmd "cmd"[::timeout] (repeatable) [--test-only-ok] [--notes "..."]
#                   [--fingerprint <hex>]   check findings: a fingerprint already in the plan exits 4
#                   [--reuse '<json>']      required for origin plan|issue:N when a --files path does not
#                                           exist yet: {decision: reuse|extend|generalize|consolidate|
#                                           compose|create, candidates:[{path,symbol?,verdict}], searched?}
#                                           (create needs candidates or searched; loop.reference.md §Reuse)
#   tasks.sh set    <plan> <id> key=value ...   keys: status blocked_reason notes role title attempts (N or +1)
#                                               depends_on (T-001,T-003; empty clears; unknown id, self, cycle rejected)
#   tasks.sh add-verify <plan> <id> 'cmd[::timeout]' ...   append verify entries; resets passes/last_verify,
#                                               reopens a done task
#   tasks.sh reset-verify <plan> <id> [--test-only-ok] 'cmd[::timeout]' ...   replace verify[]; only for a
#                                               task never attempted (open, attempts 0, passes false):
#                                               plan-review remediation, never a way to soften a built task
#   tasks.sh verify <plan> <id> [--dry]         runs verify[] in order; writes passes + last_verify
#   tasks.sh verify <plan> --changed <paths>    re-verifies only the done tasks whose files[] the
#                                               paths touch (post-merge selective re-verify)
#   tasks.sh holdout <plan> 'cmd[::timeout]' ...  append plan-review's held-out checks to
#                                               docs/plans/<plan>/holdout.json (the only writer; dev and
#                                               test-writer may not read it, tasks-guard.sh)
#   tasks.sh holdout <plan> --run               run them all; prints {ok, failed, runs[]} JSON;
#                                               exit 1 when any fails, 0 when none exist
#   tasks.sh fp     <rule> <file> <message>     prints the 12-hex finding fingerprint check passes to
#                                               add --fingerprint: sha1 of rule|file|message, message
#                                               lowercased with digits, quotes and backticks dropped
#                                               and whitespace collapsed (line moves and rewording of
#                                               numbers do not change it)
#   tasks.sh next   <plan>                      prints the first in_progress task, else the first open task
#                                               whose depends_on are all done
#
# Contract (loop.md §Structural rules):
#   - verify[] is never empty; a task whose checks are all test runners needs --test-only-ok.
#   - `status: done` is written only by `verify` after every check exits 0.
#   - Writes are atomic (tmp + mv) and bump `updated`.
# Exit: 0 ok · 1 verify failed · 2 usage/contract error · 3 not found · 4 recurring fingerprint (add)
set -euo pipefail

# Shared helpers: blitz_mktemp_in (temp file beside the target; `mktemp -p` is
# GNU-only) and blitz_timeout (per-check deadline on hosts without GNU `timeout`).
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../hooks/scripts/_lib/common.sh
. "$SCRIPT_DIR/../hooks/scripts/_lib/common.sh" || { echo "tasks.sh: cannot load hooks/scripts/_lib/common.sh" >&2; exit 2; }

PLANS_DIR="${BLITZ_PLANS_DIR:-}"
if [ -z "$PLANS_DIR" ]; then
  ROOT=$(git rev-parse --show-toplevel 2>/dev/null || pwd)
  PLANS_DIR="$ROOT/docs/plans"
fi
# Commands that only run a test suite. A task whose every check matches needs
# --test-only-ok (tests are never the only evidence, loop.md §Structural rules).
TEST_RUNNER_RX='(vitest|jest|mocha|node --test|npm (run )?test|pnpm test|yarn test|bun test|pytest|go test|cargo test|rspec|dotnet test|mix test|gradlew? test|mvn test|deno test|swift test|phpunit|bats )'
ISO() { date -u +%Y-%m-%dT%H:%M:%SZ; }

# Epoch milliseconds. GNU date does %3N; BSD/macOS does not, so fall back to
# second resolution rather than emitting the literal "3N".
NOW_MS() {
  local ms
  ms=$(date +%s%3N 2>/dev/null || true)
  case "$ms" in ''|*[!0-9]*) ms=$(( $(date +%s) * 1000 ));; esac
  printf '%s' "$ms"
}
die() { echo "tasks.sh: $*" >&2; exit 2; }
usage() { sed -n '2,/^# Contract/p' "$0"; exit 2; }

plan_file() {
  local plan="$1"
  case "$plan" in ''|*/*|.*) die "bad plan slug '$plan'";; esac
  printf '%s/%s/tasks.json\n' "$PLANS_DIR" "$plan"
}
require_file() { [ -f "$1" ] || { echo "tasks.sh: no tasks.json for plan (expected $1)" >&2; exit 3; }; }
atomic_write() {  # atomic_write <file> <json>
  local f="$1" json="$2" tmp
  printf '%s' "$json" | jq -e . >/dev/null || die "refusing to write invalid JSON to $f"
  tmp=$(blitz_mktemp_in "$(dirname "$f")" .tasks) || die "cannot create a temp file beside $f"
  printf '%s\n' "$json" > "$tmp" && mv "$tmp" "$f"
}
bump() { jq --arg now "$(ISO)" '.updated = $now'; }

cmd_init() {
  local plan="$1" f
  f=$(plan_file "$plan")
  if [ -f "$f" ]; then echo "$f"; return 0; fi
  mkdir -p "$(dirname "$f")"
  atomic_write "$f" "$(jq -nc --arg p "$plan" --arg now "$(ISO)" '{"$schema":"blitz-tasks/1.0",plan:$p,updated:$now,tasks:[]}')"
  echo "$f"
}

cmd_list() {
  local plan="$1"; shift
  local status="" json=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --status) [ $# -ge 2 ] || die "--status needs a value: open|in_progress|done|blocked"; status="$2"; shift 2;;
      --json) json=1; shift;;
      *) die "unknown flag $1";;
    esac
  done
  # The enum is the tasks.json contract (loop.md §Structural rules); anything else is a typo, not a filter.
  case "$status" in ''|open|in_progress|done|blocked) ;; *) die "status '$status' must be open|in_progress|done|blocked";; esac
  local f; f=$(plan_file "$plan"); require_file "$f"
  local filter='[.tasks[] | select($s == "" or .status == $s)]'
  if [ "$json" -eq 1 ]; then jq -c --arg s "$status" "$filter" "$f"; return 0; fi
  jq -r --arg s "$status" "$filter | .[] | \"\(.id)\t\(.status)\t\(if .passes then \"pass\" else \"fail\" end)\t\(.attempts // 0)\t\(.title)\"" "$f" | column -t -s $'\t' 2>/dev/null || jq -r --arg s "$status" "$filter | .[] | \"\(.id) \(.status) \(.title)\"" "$f"
}

# verify_entries_json 'cmd[::timeout]'... -> JSON array of {cmd,timeout}. Shared by add and
# add-verify so both parse and validate identically (missing/non-numeric timeout -> 120).
verify_entries_json() {
  local vjson='[]' v cmd tmo
  for v in "$@"; do
    cmd="${v%%::*}"; tmo=120
    [ "$v" != "$cmd" ] && tmo="${v##*::}"
    case "$tmo" in *[!0-9]*|"") tmo=120;; esac
    [ -n "$cmd" ] || die "verify entry '$v' has an empty command"
    vjson=$(printf '%s' "$vjson" | jq -c --arg c "$cmd" --argjson t "$tmo" '. + [{cmd:$c,timeout:$t}]')
  done
  printf '%s' "$vjson"
}

# Reuse-first gate (research 2026-12-12 §4): a planned task that creates a path must
# record what existing code it evaluated. Fix tasks (check, audit, learn) are exempt;
# they repair what exists. The critic's plan-review pr-07/pr-08 judge the content.
check_reuse() {
  local origin="$1" files="$2" reuse="$3" root p missing=""
  if [ -n "$reuse" ]; then
    printf '%s' "$reuse" | jq -e 'type == "object"' >/dev/null 2>&1 || die "--reuse must be a JSON object"
    local err; err=$(printf '%s' "$reuse" | jq -r '
      if (.decision | IN("reuse","extend","generalize","consolidate","compose","create") | not)
        then "decision must be reuse|extend|generalize|consolidate|compose|create"
      elif (.candidates // [] | type) != "array" then "candidates must be an array"
      elif any(.candidates[]?; (type != "object") or ((.path // "") == "") or ((.verdict // "") == "") or ((.verdict | tostring | length) > 200))
        then "every candidate needs path and verdict (<=200 chars)"
      elif .decision == "create" and ((.candidates // []) | length) == 0 and ((.searched // "") | tostring | length) == 0
        then "decision create needs candidates[] or searched: name what was evaluated"
      elif .decision != "create" and ((.candidates // []) | length) == 0
        then "decision \(.decision) needs the candidate it reuses in candidates[]"
      else empty end')
    [ -z "$err" ] || die "--reuse: $err"
    return 0
  fi
  case "$origin" in plan|issue:*) ;; *) return 0;; esac
  [ -n "$files" ] || return 0
  root=$(git rev-parse --show-toplevel 2>/dev/null || pwd)
  local IFS=,
  for p in $files; do
    [ -n "$p" ] || continue
    [ -e "$root/$p" ] || missing="$missing $p"
  done
  [ -z "$missing" ] || die "add creates$missing: pass --reuse '{\"decision\":…,\"candidates\":[…]}' naming the existing code evaluated (reuse-first gate)"
}

# Tests are never the only evidence (loop.md §Structural rules): a verify list made only
# of test runners needs --test-only-ok.
require_non_test() {
  local ok="$1"; shift
  [ "$ok" -eq 0 ] || return 0
  local non_test=0 v
  for v in "$@"; do printf '%s' "${v%%::*}" | grep -qEi "$TEST_RUNNER_RX" || non_test=1; done
  [ "$non_test" -eq 1 ] || die "all verify commands are test runners; add a non-test check (grep/shell/e2e) or pass --test-only-ok (tests alone get gamed; see quality.md)"
}

cmd_add() {
  local plan="$1"; shift
  local id="" title="" role="backend" files="" depends="" origin="plan" notes="" test_only_ok=0 fp="" reuse=""
  local -a verify=()
  while [ $# -gt 0 ]; do
    case "$1" in
      --id) id="$2"; shift 2;; --title) title="$2"; shift 2;; --role) role="$2"; shift 2;;
      --files) files="$2"; shift 2;; --depends) depends="$2"; shift 2;; --origin) origin="$2"; shift 2;;
      --notes) notes="$2"; shift 2;; --verify-cmd) verify+=("$2"); shift 2;; --test-only-ok) test_only_ok=1; shift;;
      --fingerprint) fp="$2"; shift 2;; --reuse) reuse="$2"; shift 2;;
      *) die "unknown flag $1";;
    esac
  done
  [ -n "$id" ] && [ -n "$title" ] || die "add needs --id and --title"
  echo "$id" | grep -qE '^T-[0-9]{3,}$' || die "id '$id' must look like T-001"
  case "$role" in backend|frontend|infra|test) ;; *) die "role '$role' must be backend|frontend|infra|test";; esac
  echo "$origin" | grep -qE '^(plan|audit|check|learn|issue:[0-9]+)$' || die "origin '$origin' must be plan|audit|check|learn|issue:<n>"
  [ "${#verify[@]}" -gt 0 ] || die "add refuses a task with no --verify-cmd: every task carries an executable check"
  require_non_test "$test_only_ok" "${verify[@]}"
  check_reuse "$origin" "$files" "$reuse"
  local f; f=$(cmd_init "$plan")
  if jq -e --arg id "$id" '.tasks[] | select(.id == $id)' "$f" >/dev/null; then die "task $id already exists in $plan"; fi
  # check files its advisories as tasks; building them triggers a re-check, and the
  # loop breaker resets on every build tick, so the check->build->check bound lives here:
  # an exact-title dedupe (case-insensitive, whitespace-collapsed) and a per-plan cap.
  [ -z "$fp" ] || echo "$fp" | grep -qE '^[0-9a-f]{8,40}$' || die "fingerprint '$fp' must be 8-40 lowercase hex chars"
  # A finding check already filed once came back after its task was built: filing it again
  # would cycle build/check forever. Exit 4 names the earlier task; check marks it
  # blocked_reason=check-recurring, which next row 1 escalates to a human.
  if [ -n "$fp" ]; then
    local prior; prior=$(jq -r --arg fp "$fp" '[.tasks[] | select(.fingerprint == $fp) | .id][0] // empty' "$f")
    if [ -n "$prior" ]; then echo "tasks.sh: recurring finding $fp: already filed as $prior in $plan" >&2; echo "$prior"; exit 4; fi
  fi
  if [ "$origin" = "check" ]; then
    local cap="${BLITZ_CHECK_TASK_CAP:-8}"
    case "$cap" in *[!0-9]*|"") die "BLITZ_CHECK_TASK_CAP '$cap' must be a number";; esac
    if jq -e --arg t "$title" '
        def norm: ascii_downcase | gsub("\\s+"; " ") | gsub("^ | $"; "");
        ($t | norm) as $n | any(.tasks[]; (.title // "" | norm) == $n)' "$f" >/dev/null; then
      die "origin check: plan $plan already has a task titled '$title'; list it under '## Advisory (not filed)'"
    fi
    local n_check; n_check=$(jq '[.tasks[] | select(.origin == "check")] | length' "$f")
    [ "$n_check" -lt "$cap" ] || die "origin check: plan $plan already holds $n_check check-filed task(s) (cap BLITZ_CHECK_TASK_CAP=$cap); list it under '## Advisory (not filed)'"
  fi
  local vjson; vjson=$(verify_entries_json "${verify[@]}")
  local task
  task=$(jq -nc --arg id "$id" --arg title "$title" --arg role "$role" --arg files "$files" --arg dep "$depends" \
    --arg origin "$origin" --arg notes "$notes" --arg fp "$fp" --argjson verify "$vjson" \
    --argjson reuse "${reuse:-null}" '
    {id:$id, title:$title, role:$role,
     files: (if $files == "" then [] else ($files | split(",") | map(select(length>0))) end),
     depends_on: (if $dep == "" then [] else ($dep | split(",") | map(select(length>0))) end),
     verify:$verify, passes:false, status:"open", blocked_reason:null, attempts:0,
     last_verify:null, origin:$origin, notes:$notes}
    + (if $fp == "" then {} else {fingerprint:$fp} end)
    + (if $reuse == null then {} else {reuse:$reuse} end)')
  atomic_write "$f" "$(jq --argjson t "$task" '.tasks += [$t]' "$f" | bump)"
  echo "added $id to $plan"
}

cmd_set() {
  local plan="$1" id="$2"; shift 2
  local f; f=$(plan_file "$plan"); require_file "$f"
  jq -e --arg id "$id" '.tasks[] | select(.id == $id)' "$f" >/dev/null || { echo "tasks.sh: no task $id in $plan" >&2; exit 3; }
  local kv key val json explicit=0; json=$(cat "$f")
  for kv in "$@"; do
    key="${kv%%=*}"; val="${kv#*=}"
    case "$key" in
      status|blocked_reason) explicit=1;;
    esac
    case "$key" in
      status)
        case "$val" in open|in_progress|blocked) ;;
          done) [ "$(printf '%s' "$json" | jq -r --arg id "$id" '.tasks[] | select(.id==$id) | .passes')" = "true" ] || die "status=done is written only by 'tasks.sh verify' after every check passes";;
          *) die "status '$val' must be open|in_progress|done|blocked";; esac
        json=$(printf '%s' "$json" | jq --arg id "$id" --arg v "$val" '(.tasks[] | select(.id==$id) | .status) = $v | (.tasks[] | select(.id==$id) | .blocked_reason) |= (if $v == "blocked" then . else null end)');;
      blocked_reason)
        case "$val" in hard_spec|oracle-underivable|test-assertion-suspect|check-recurring|scope-expansion-needed|circuit-breaker|dependency-missing|ratchet:*|null|"") ;; *) die "unknown blocked_reason '$val'";; esac
        json=$(printf '%s' "$json" | jq --arg id "$id" --arg v "$val" '(.tasks[] | select(.id==$id) | .blocked_reason) = (if ($v == "" or $v == "null") then null else $v end) | (.tasks[] | select(.id==$id) | .status) |= (if ($v == "" or $v == "null") then . else "blocked" end)');;
      attempts)
        if [ "$val" = "+1" ]; then json=$(printf '%s' "$json" | jq --arg id "$id" '(.tasks[] | select(.id==$id) | .attempts) |= ((. // 0) + 1)')
        else case "$val" in *[!0-9]*|"") die "attempts must be a number or +1";; esac
          json=$(printf '%s' "$json" | jq --arg id "$id" --argjson v "$val" '(.tasks[] | select(.id==$id) | .attempts) = $v'); fi;;
      notes|title) json=$(printf '%s' "$json" | jq --arg id "$id" --arg k "$key" --arg v "$val" '(.tasks[] | select(.id==$id) | .[$k]) = $v');;
      role) case "$val" in backend|frontend|infra|test) ;; *) die "bad role";; esac
        json=$(printf '%s' "$json" | jq --arg id "$id" --arg v "$val" '(.tasks[] | select(.id==$id) | .role) = $v');;
      depends_on)
        local dep_json
        dep_json=$(jq -nc --arg v "$val" '$v | split(",") | map(gsub("^\\s+|\\s+$";"") | select(length>0))')
        local d
        for d in $(printf '%s' "$dep_json" | jq -r '.[]'); do
          [ "$d" != "$id" ] || die "depends_on: $id cannot depend on itself"
          printf '%s' "$json" | jq -e --arg d "$d" '.tasks[] | select(.id == $d)' >/dev/null || die "depends_on: unknown task '$d' in $plan"
        done
        json=$(printf '%s' "$json" | jq --arg id "$id" --argjson d "$dep_json" '(.tasks[] | select(.id==$id) | .depends_on) = $d')
        # Walk the graph from the new deps; reaching $id again means a cycle.
        if printf '%s' "$json" | jq -e --arg id "$id" '
            ([.tasks[] | {(.id): (.depends_on // [])}] | add) as $g
            | {seen: [], q: $g[$id]}
            | until(.q | length == 0;
                .q[0] as $n | .q = .q[1:]
                | if (.seen | index($n)) then . else .seen += [$n] | .q += ($g[$n] // []) end)
            | .seen | index($id) != null' >/dev/null; then
          die "depends_on would create a cycle: $id -> $val ... -> $id"
        fi;;
      passes|last_verify) die "'$key' is written only by 'tasks.sh verify'";;
      *) die "unknown key '$key'";;
    esac
  done
  # circuit breaker: 3 failed attempts without a pass -> blocked. Skipped when this call set
  # status or blocked_reason explicitly (the operator's unblock recipe: status=open attempts=0).
  [ "$explicit" -eq 1 ] || json=$(printf '%s' "$json" | jq --arg id "$id" '(.tasks[] | select(.id==$id)) |= (if ((.attempts // 0) >= 3 and .passes == false and .status != "blocked" and .status != "done") then .status = "blocked" | .blocked_reason = (.blocked_reason // "circuit-breaker") else . end)')
  atomic_write "$f" "$(printf '%s' "$json" | bump)"
  jq -r --arg id "$id" '.tasks[] | select(.id==$id) | "\(.id) status=\(.status) attempts=\(.attempts) blocked_reason=\(.blocked_reason // "-")"' "$f"
}

cmd_add_verify() {
  local plan="$1" id="$2"; shift 2
  local f; f=$(plan_file "$plan"); require_file "$f"
  jq -e --arg id "$id" '.tasks[] | select(.id == $id)' "$f" >/dev/null || { echo "tasks.sh: no task $id in $plan" >&2; exit 3; }
  [ "$#" -gt 0 ] || die "add-verify needs at least one 'cmd[::timeout]'"
  local vjson; vjson=$(verify_entries_json "$@")
  local was; was=$(jq -r --arg id "$id" '.tasks[] | select(.id == $id) | .status' "$f")
  # A new check invalidates any earlier pass, so the task must be re-verified.
  atomic_write "$f" "$(jq --arg id "$id" --argjson v "$vjson" '
    (.tasks[] | select(.id == $id)) |= (.verify += $v | .passes = false | .last_verify = null | .status = (if .status == "done" then "open" else .status end))' "$f" | bump)"
  echo "added $(printf '%s' "$vjson" | jq 'length') verify check(s) to $id; passes reset"
  if [ "$was" = "done" ]; then echo "$id was done; reopened (status=open)"; fi
}

cmd_reset_verify() {
  local plan="$1" id="$2"; shift 2
  local test_only_ok=0
  if [ "${1:-}" = "--test-only-ok" ]; then test_only_ok=1; shift; fi
  local f; f=$(plan_file "$plan"); require_file "$f"
  jq -e --arg id "$id" '.tasks[] | select(.id == $id)' "$f" >/dev/null || { echo "tasks.sh: no task $id in $plan" >&2; exit 3; }
  [ "$#" -gt 0 ] || die "reset-verify needs at least one 'cmd[::timeout]'"
  # Replacing checks is plan repair. Once a builder has tried the task, its checks may only
  # grow (add-verify): swapping them then is how an agent softens the test it failed.
  jq -e --arg id "$id" '.tasks[] | select(.id == $id) | .status == "open" and (.attempts // 0) == 0 and .passes == false and .last_verify == null' "$f" >/dev/null \
    || die "reset-verify refuses $id: only a task never attempted (open, attempts 0, never verified) may have its checks replaced; use add-verify"
  require_non_test "$test_only_ok" "$@"
  local vjson; vjson=$(verify_entries_json "$@")
  atomic_write "$f" "$(jq --arg id "$id" --argjson v "$vjson" '(.tasks[] | select(.id == $id)) |= (.verify = $v)' "$f" | bump)"
  echo "replaced verify[] of $id with $(printf '%s' "$vjson" | jq 'length') check(s)"
}

cmd_verify() {
  local plan="$1" id="$2"; shift 2
  local dry=0; [ "${1:-}" = "--dry" ] && dry=1
  local f; f=$(plan_file "$plan"); require_file "$f"
  local task; task=$(jq -c --arg id "$id" '.tasks[] | select(.id == $id)' "$f")
  [ -n "$task" ] || { echo "tasks.sh: no task $id in $plan" >&2; exit 3; }
  local n i cmd tmo out rc=0 failed="" tail=""
  n=$(printf '%s' "$task" | jq '.verify | length')
  [ "$n" -gt 0 ] || die "task $id has no verify[] entries"
  local root; root=$(git rev-parse --show-toplevel 2>/dev/null || pwd)
  # Per-command evidence. Without it a reviewer has to re-run the suite to see
  # what a verdict rested on, and "cannot_verify" is not a defensible answer.
  local runs="[]" t0 t1 dur tail_out
  i=0
  while [ "$i" -lt "$n" ]; do
    cmd=$(printf '%s' "$task" | jq -r ".verify[$i].cmd")
    tmo=$(printf '%s' "$task" | jq -r ".verify[$i].timeout // 120")
    case "$tmo" in *[!0-9]*|"") tmo=120;; esac
    i=$((i + 1))
    if [ "$dry" -eq 1 ]; then echo "[dry] $cmd (timeout ${tmo}s)"; continue; fi
    out=$(mktemp)
    rc=0
    t0=$(NOW_MS)
    ( cd "$root" && blitz_timeout "$tmo" bash -c "$cmd" ) >"$out" 2>&1 || rc=$?
    t1=$(NOW_MS); dur=$((t1 - t0)); [ "$dur" -lt 0 ] && dur=0
    # 2 KB is the difference between "the critic reads the tail" and "the
    # critic re-runs the suite"; more than that is a log, not evidence.
    tail_out=$(tail -c "${BLITZ_VERIFY_EVIDENCE_CAP:-2000}" "$out" 2>/dev/null || true)
    runs=$(printf '%s' "$runs" | jq -c --arg cmd "$cmd" --argjson exit "$rc" \
      --argjson ms "$dur" --arg tail "$tail_out" --arg ts "$(ISO)" \
      '. + [{cmd:$cmd, exit:$exit, duration_ms:$ms, tail:$tail, recorded_at:$ts}]')
    if [ "$rc" -ne 0 ]; then
      failed="$cmd"; tail=$(tail -c 200 "$out" | tr '\n' ' ')
      rm -f "$out"; break
    fi
    rm -f "$out"
  done
  [ "$dry" -eq 1 ] && return 0
  local ok=true; [ "$rc" -eq 0 ] || ok=false
  local lv
  lv=$(jq -nc --arg ts "$(ISO)" --argjson ok "$ok" --arg failed "$failed" --arg tail "$tail" \
       --argjson runs "$runs" '{ts:$ts,ok:$ok,failed:$failed,tail:$tail,runs:$runs}')
  local json
  json=$(jq --arg id "$id" --argjson lv "$lv" --argjson ok "$ok" '
    (.tasks[] | select(.id==$id)) |= (.last_verify = $lv | .passes = $ok | .status = (if $ok then "done" else (if .status == "done" then "in_progress" else .status end) end) | .blocked_reason = (if $ok then null else .blocked_reason end))' "$f")
  atomic_write "$f" "$(printf '%s' "$json" | bump)"
  if [ "$ok" = true ]; then echo "PASS $plan/$id ($n checks)"; return 0; fi
  echo "FAIL $plan/$id: $failed (rc=$rc) :: $tail" >&2
  return 1
}

# cmd_verify_changed PLAN PATH...
#
# After merging a parallel wave, a clean textual merge is not a semantic one:
# two tasks can each pass alone and break each other once combined. Re-running
# every task's verify[] is the safe answer and the slow one. This re-verifies
# exactly the tasks whose files[] intersect the merged paths, which is the set
# a merge can have broken.
#
# Paths come from `git diff --name-only <base>..HEAD` and are matched against
# each task's files[] by exact path or by directory prefix.
cmd_verify_changed() {
  local plan="$1"; shift
  local f; f=$(plan_file "$plan"); require_file "$f"
  [ "$#" -gt 0 ] || die "verify --changed needs at least one path"

  local paths_json; paths_json=$(printf '%s\n' "$@" | jq -R . | jq -sc .)
  local ids
  ids=$(jq -r --argjson paths "$paths_json" '
    .tasks[]
    | . as $t
    | select($t.status == "done")
    | select(($t.files // []) | any(. as $tf
        | $paths | any(. as $p
            | $p == $tf
            or ($tf | endswith("/")) and ($p | startswith($tf))
            or ($p | startswith($tf + "/"))
            or ($tf | startswith($p + "/")))))
    | $t.id' "$f")

  if [ -z "$ids" ]; then
    echo "verify --changed $plan: no done task owns any of the $# changed path(s); nothing to re-verify"
    return 0
  fi

  local id rc=0 n=0 failed=""
  while IFS= read -r id; do
    [ -z "$id" ] && continue
    n=$((n + 1))
    if cmd_verify "$plan" "$id"; then :; else rc=1; failed="$failed $id"; fi
  done <<< "$ids"

  if [ "$rc" -eq 0 ]; then
    echo "verify --changed $plan: $n task(s) re-verified, all pass"
  else
    echo "verify --changed $plan: $n task(s) re-verified, FAILED:$failed" >&2
  fi
  return "$rc"
}

cmd_holdout() {
  local plan="$1"; shift
  local tf; tf=$(plan_file "$plan")
  local hf; hf="$(dirname "$tf")/holdout.json"
  if [ "${1:-}" = "--run" ]; then
    [ -f "$hf" ] || { jq -nc '{ok:true, failed:null, runs:[]}'; return 0; }
    local root; root=$(git rev-parse --show-toplevel 2>/dev/null || pwd)
    local n i cmd tmo out rc runs="[]" ok=true failed="" tail_out
    n=$(jq '.checks | length' "$hf")
    i=0
    while [ "$i" -lt "$n" ]; do
      cmd=$(jq -r ".checks[$i].cmd" "$hf"); tmo=$(jq -r ".checks[$i].timeout // 120" "$hf")
      case "$tmo" in *[!0-9]*|"") tmo=120;; esac
      i=$((i + 1))
      out=$(mktemp); rc=0
      ( cd "$root" && blitz_timeout "$tmo" bash -c "$cmd" ) >"$out" 2>&1 || rc=$?
      tail_out=$(tail -c "${BLITZ_VERIFY_EVIDENCE_CAP:-2000}" "$out" 2>/dev/null || true); rm -f "$out"
      runs=$(printf '%s' "$runs" | jq -c --arg cmd "$cmd" --argjson exit "$rc" --arg tail "$tail_out" --arg ts "$(ISO)" \
        '. + [{cmd:$cmd, exit:$exit, tail:$tail, recorded_at:$ts}]')
      # Run every check (no early stop): check files each failure as its own finding.
      if [ "$rc" -ne 0 ]; then ok=false; [ -n "$failed" ] || failed="$cmd"; fi
    done
    jq -nc --argjson ok "$ok" --arg failed "$failed" --argjson runs "$runs" \
      '{ok:$ok, failed:(if $failed == "" then null else $failed end), runs:$runs}'
    [ "$ok" = true ]
    return
  fi
  [ "$#" -gt 0 ] || die "holdout needs 'cmd[::timeout]' entries or --run"
  [ -d "$(dirname "$tf")" ] || { echo "tasks.sh: no plan directory for $plan" >&2; exit 3; }
  local vjson; vjson=$(verify_entries_json "$@")
  local cur='{"$schema":"blitz-holdout/1.0","checks":[]}'
  [ -f "$hf" ] && cur=$(cat "$hf")
  local json; json=$(printf '%s' "$cur" | jq --arg p "$plan" --arg ts "$(ISO)" --argjson v "$vjson" \
    '.plan = $p | .updated = $ts | .checks = (reduce ((.checks // []) + $v)[] as $c ([]; if any(.[]; .cmd == $c.cmd) then . else . + [$c] end))')
  printf '%s' "$json" | jq -e . >/dev/null || die "refusing to write invalid JSON to $hf"
  local tmp; tmp=$(blitz_mktemp_in "$(dirname "$hf")" .holdout) || die "cannot create a temp file beside $hf"
  printf '%s\n' "$json" > "$tmp" && mv "$tmp" "$hf"
  echo "holdout: $(printf '%s' "$json" | jq '.checks | length') check(s) for $plan"
}

cmd_fp() {
  [ $# -eq 3 ] || die "fp needs <rule> <file> <message>"
  local msg; msg=$(printf '%s' "$3" | tr '[:upper:]' '[:lower:]' | tr -d '0-9"`'"'"'' | tr -s '[:space:]' ' ' | sed 's/^ //; s/ $//')
  local h
  if command -v sha1sum >/dev/null 2>&1; then h=$(printf '%s|%s|%s' "$1" "$2" "$msg" | sha1sum)
  else h=$(printf '%s|%s|%s' "$1" "$2" "$msg" | shasum -a 1); fi
  printf '%s\n' "${h:0:12}"
}

cmd_next() {
  local plan="$1" f; f=$(plan_file "$plan"); require_file "$f"
  jq -c '
    (.tasks | map(select(.status=="done") | .id)) as $done
    | [.tasks[] | select(.status=="in_progress")] as $wip
    | if ($wip | length) > 0 then $wip[0]
      else ([.tasks[] | select(.status=="open") | select(all(.depends_on[]; . as $d | $done | index($d) != null))] | .[0] // empty) end' "$f"
}

[ $# -ge 1 ] || usage
cmd="$1"; shift
case "$cmd" in
  init)   [ $# -ge 1 ] || usage; cmd_init "$@";;
  list)   [ $# -ge 1 ] || usage; cmd_list "$@";;
  add)    [ $# -ge 1 ] || usage; cmd_add "$@";;
  set)    [ $# -ge 3 ] || usage; cmd_set "$@";;
  add-verify) [ $# -ge 3 ] || usage; cmd_add_verify "$@";;
  reset-verify) [ $# -ge 3 ] || usage; cmd_reset_verify "$@";;
  verify)
    [ $# -ge 2 ] || usage
    if [ "${2:-}" = "--changed" ]; then
      plan="$1"; shift 2; cmd_verify_changed "$plan" "$@"
    else
      cmd_verify "$@"
    fi
    ;;
  next)   [ $# -ge 1 ] || usage; cmd_next "$@";;
  fp)     cmd_fp "$@";;
  holdout) [ $# -ge 2 ] || usage; cmd_holdout "$@";;
  -h|--help|help) sed -n '2,/^# Contract/p' "$0"; exit 0;;
  *) die "unknown command '$cmd'";;
esac
