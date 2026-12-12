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
#   tasks.sh drop <plan> <id> [--by <new-id>]   remove a task never attempted (same test as reset-verify);
#                                               each depends_on entry naming it becomes <new-id>, or is
#                                               removed without --by; refuses a cycle (plan-review supersession)
#   tasks.sh verify <plan> <id> [--dry]         runs verify[] in order; writes passes + last_verify
#   tasks.sh verify <plan> --changed <paths>    re-verifies only the done tasks whose files[] the
#                                               paths touch (post-merge selective re-verify)
#   tasks.sh holdout <plan> 'cmd[::timeout]' ...  append plan-review's held-out checks to
#                                               docs/plans/<plan>/holdout.json (the only writer; dev and
#                                               test-writer may not read it, tasks-guard.sh)
#   tasks.sh holdout <plan> --lock              record sha256 of the existing test files the plan's
#                                               verify[] and holdout commands name (holdout.json .locks;
#                                               an entry, once written, is never re-hashed)
#   tasks.sh holdout <plan> --run               run them all and re-hash the locks; prints {ok, failed,
#                                               runs[]} JSON (a lock changed or deleted while no task's
#                                               files[] covers it is a `lock <path>` run with exit 1);
#                                               exit 1 when any fails, 0 when none exist
#   tasks.sh fp     <rule> <file> <message>     prints the 12-hex finding fingerprint check passes to
#                                               add --fingerprint: sha1 of rule|file|message, message
#                                               lowercased with digits, quotes and backticks dropped
#                                               and whitespace collapsed (line moves and rewording of
#                                               numbers do not change it)
#   tasks.sh next   <plan>                      prints the first in_progress task, else the first open task
#                                               whose depends_on are all done
#   tasks.sh risk   <plan> | --diff <base> | --paths <path>...
#                                               prints {risk: fast|standard|deep, signals{files, tasks,
#                                               risky[], max_fanin, fanin_file}} from the plan's files[]
#                                               (or the paths changed since <base>, or the repo-relative
#                                               paths given, as goals.sh fastpath does); loop.reference.md §Risk
#                                               signals.history {floor, reasons} raises the risk to the
#                                               floor plan-defaults.sh match gives those paths (escalations
#                                               and promotions recorded there); null on a malformed file
#   tasks.sh fanout <plan> [--parallel]         prints {fanout: waves|sequential, risk, risk_source:
#                                               spec|computed, override, reason}: waves only on a deep
#                                               plan or with --parallel (override true when the flag
#                                               wins over a non-deep plan); risk from spec.md `risk:`,
#                                               else computed as `risk` does (loop.reference.md §Risk);
#                                               BLITZ_FANOUT=off keeps a deep plan sequential (the flag
#                                               still wins)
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

cmd_drop() {
  local plan="$1" id="$2"; shift 2
  local by=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --by) [ $# -ge 2 ] || die "--by needs a task id"; by="$2"; shift 2;;
      *) die "unknown flag $1";;
    esac
  done
  local f; f=$(plan_file "$plan"); require_file "$f"
  jq -e --arg id "$id" '.tasks[] | select(.id == $id)' "$f" >/dev/null || { echo "tasks.sh: no task $id in $plan" >&2; exit 3; }
  # Dropping is plan repair, like reset-verify: a task a builder has tried keeps its record.
  jq -e --arg id "$id" '.tasks[] | select(.id == $id) | .status == "open" and (.attempts // 0) == 0 and .passes == false and .last_verify == null' "$f" >/dev/null \
    || die "drop refuses $id: only a task never attempted (open, attempts 0, never verified) may be dropped"
  if [ -n "$by" ]; then
    [ "$by" != "$id" ] || die "drop: $id cannot be superseded by itself"
    jq -e --arg b "$by" '.tasks[] | select(.id == $b)' "$f" >/dev/null || die "drop: unknown task '$by' in $plan"
  fi
  local json
  json=$(jq --arg id "$id" --arg by "$by" '
    .tasks |= (map(select(.id != $id))
      | map(.id as $self
            | .depends_on = ([(.depends_on // [])[] | if . == $id then (if $by == "" then empty else $by end) else . end
                              | select(. != $self)]
                             | reduce .[] as $d ([]; if index([$d]) then . else . + [$d] end))))' "$f")
  # The replacement inherits the dropped task's dependents; one it already waits on would be a cycle.
  if printf '%s' "$json" | jq -e '
      ([.tasks[] | {(.id): (.depends_on // [])}] | add // {}) as $g
      | any(.tasks[].id as $s
            | {seen: [], q: ($g[$s] // [])}
            | until(.q | length == 0;
                .q[0] as $n | .q = .q[1:]
                | if (.seen | index([$n])) then . else .seen += [$n] | .q += ($g[$n] // []) end)
            | .seen | index([$s]) != null; .)' >/dev/null; then
    die "drop: superseding $id by $by would create a dependency cycle"
  fi
  local deps; deps=$(jq -r --arg id "$id" '[.tasks[] | select((.depends_on // []) | index([$id])) | .id] | join(",")' "$f")
  atomic_write "$f" "$(printf '%s' "$json" | bump)"
  echo "dropped $id from $plan${by:+ (superseded by $by)}${deps:+; depends_on rewritten in $deps}"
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
# A task owns a path when one of its files[] is that path, or a directory holding it
# (`dir/` or `dir`), or a path inside it. Shared by verify --changed and holdout locks.
JQ_OWNS='def owns($p): (.files // []) | any(. as $tf
  | $p == $tf
  or ($tf | endswith("/")) and ($p | startswith($tf))
  or ($p | startswith($tf + "/"))
  or ($tf | startswith($p + "/")));'

cmd_verify_changed() {
  local plan="$1"; shift
  local f; f=$(plan_file "$plan"); require_file "$f"
  [ "$#" -gt 0 ] || die "verify --changed needs at least one path"

  local paths_json; paths_json=$(printf '%s\n' "$@" | jq -R . | jq -sc .)
  local ids
  ids=$(jq -r --argjson paths "$paths_json" "$JQ_OWNS"'
    .tasks[]
    | . as $t
    | select($t.status == "done")
    | select(any($paths[]; . as $p | $t | owns($p)))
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

# Test-path shape for the lock: a tests/__tests__/spec directory, a *.test.* / *.spec.* /
# *_test.* file, a bats suite, a Go _test file, or a pytest test_*.py.
TEST_PATH_RX='(^|/)(tests?|__tests__|specs?)/|[._-](test|spec)\.[A-Za-z0-9]+$|\.bats$|_test\.go$|(^|/)test_[^/]*\.py$'

sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1
  else shasum -a 256 "$1" | cut -d' ' -f1; fi
}

# Evaluator locking (research 2026-12-12 §5): the existing test files a plan's checks run
# are hashed before any build, so a builder that edits the test it is judged by is caught
# even when the edited test passes.
holdout_lock() {
  local plan="$1" tf="$2" hf="$3" root tok p q n=0
  root=$(git rev-parse --show-toplevel 2>/dev/null || pwd)
  local cmds; cmds=$( { jq -r '.tasks[].verify[]?.cmd' "$tf" 2>/dev/null; [ -f "$hf" ] && jq -r '.checks[]?.cmd' "$hf"; } || true)
  local list; list=$(mktemp)
  printf '%s\n' "$cmds" | tr -s " \t\"'();|&<>=,:" '\n' | sed 's|^\./||' | awk 'NF && !seen[$0]++' | while IFS= read -r tok; do
    case "$tok" in /*|*..*|-*|*'$'*|*'*'*) continue;; esac
    if [ -f "$root/$tok" ]; then
      if printf '%s\n' "$tok" | grep -qE "$TEST_PATH_RX"; then printf '%s\n' "$tok"; fi
    elif [ -d "$root/$tok" ]; then
      ( cd "$root" && find "${tok%/}" -type f ! -path '*/node_modules/*' ! -path '*/.git/*' 2>/dev/null | LC_ALL=C sort | head -200 ) \
        | grep -E "$TEST_PATH_RX" || true
    fi
  done | awk '!seen[$0]++' > "$list"
  local locks="{}"
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    q=$(sha256_of "$root/$p"); n=$((n + 1))
    locks=$(printf '%s' "$locks" | jq -c --arg p "$p" --arg h "$q" '. + {($p): $h}')
  done < "$list"
  rm -f "$list"
  local cur='{"$schema":"blitz-holdout/1.0","checks":[]}'
  [ -f "$hf" ] && cur=$(cat "$hf")
  # Existing entries win: re-locking after a tamper must not launder the new hash.
  local json; json=$(printf '%s' "$cur" | jq --arg p "$plan" --arg ts "$(ISO)" --argjson l "$locks" \
    '.plan = $p | .updated = $ts | .locks = ($l + (.locks // {}))')
  printf '%s' "$json" | jq -e . >/dev/null || die "refusing to write invalid JSON to $hf"
  local tmp; tmp=$(blitz_mktemp_in "$(dirname "$hf")" .holdout) || die "cannot create a temp file beside $hf"
  printf '%s\n' "$json" > "$tmp" && mv "$tmp" "$hf"
  echo "holdout --lock: $(printf '%s' "$json" | jq '.locks | length') locked test file(s) for $plan ($n seen this run)"
}

cmd_holdout() {
  local plan="$1"; shift
  local tf; tf=$(plan_file "$plan")
  local hf; hf="$(dirname "$tf")/holdout.json"
  if [ "${1:-}" = "--lock" ]; then
    require_file "$tf"
    holdout_lock "$plan" "$tf" "$hf"
    return 0
  fi
  if [ "${1:-}" = "--run" ]; then
    [ -f "$hf" ] || { jq -nc '{ok:true, failed:null, runs:[]}'; return 0; }
    local root; root=$(git rev-parse --show-toplevel 2>/dev/null || pwd)
    local n i cmd tmo out rc runs="[]" ok=true failed="" tail_out
    local lp lh now owned
    while IFS=$'\t' read -r lp lh; do
      [ -n "$lp" ] || continue
      if [ -f "$root/$lp" ]; then now=$(sha256_of "$root/$lp"); else now="missing"; fi
      [ "$now" = "$lh" ] && continue
      owned=false
      [ -f "$tf" ] && owned=$(jq -r --arg p "$lp" "$JQ_OWNS"' any(.tasks[]; owns($p))' "$tf")
      [ "$owned" = true ] && continue
      runs=$(printf '%s' "$runs" | jq -c --arg cmd "lock $lp" --arg now "$now" --arg ts "$(ISO)" \
        '. + [{cmd:$cmd, exit:1, tail:("test file changed outside its owning task (sha256 now " + $now + ")"), recorded_at:$ts}]')
      ok=false; [ -n "$failed" ] || failed="lock $lp"
    done < <(jq -r '(.locks // {}) | to_entries[] | "\(.key)\t\(.value)"' "$hf")
    n=$(jq '(.checks // []) | length' "$hf")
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

# Paths whose change makes a plan `deep` (loop.reference.md §Risk paths). One
# definition: check's critic-effort rule calls `risk --diff` instead of its own grep.
RISK_PATH_RX='auth|session|payment|billing|migrat|secret|crypto|permission|tasks\.sh|tasks-guard|stop-gate|\.github/workflows|Dockerfile|\.tf$|\.rules$|schema'
# Stems too generic to count importers by.
RISK_STEM_STOP=' index main mod lib app init __init__ utils util types config test tests spec '

cmd_risk() {
  local files tasks root
  root=$(git rev-parse --show-toplevel 2>/dev/null || pwd)
  if [ "${1:-}" = "--diff" ]; then
    [ -n "${2:-}" ] || die "risk --diff needs <base>"
    files=$( { git -C "$root" diff --name-only "$2"...HEAD 2>/dev/null || git -C "$root" diff --name-only "$2" 2>/dev/null || true
               git -C "$root" diff --name-only 2>/dev/null || true; } | sort -u | sed '/^$/d')
    tasks=0
  elif [ "${1:-}" = "--paths" ]; then
    shift; [ $# -gt 0 ] || die "risk --paths needs at least one path"
    local q
    for q in "$@"; do
      printf '%s' "$q" | grep -Eq '^[A-Za-z0-9_][A-Za-z0-9._/-]*$' || die "risk --paths: '$q' is not a repo-relative path"
      case "/$q/" in */../*) die "risk --paths: '$q' leaves the repo";; esac
    done
    files=$(printf '%s\n' "$@" | sort -u)
    tasks=0
  else
    local f; f=$(plan_file "$1"); require_file "$f"
    files=$(jq -r '[.tasks[].files[]?] | unique[]' "$f")
    tasks=$(jq '.tasks | length' "$f")
  fi
  local nfiles=0 max=0 maxf="" risky="" p stem n
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    nfiles=$((nfiles + 1))
    if printf '%s' "$p" | grep -Eiq "$RISK_PATH_RX"; then risky="$risky$p"$'\n'; fi
    [ -f "$root/$p" ] || continue
    stem=$(basename "$p"); stem="${stem%%.*}"
    [ "${#stem}" -ge 4 ] || continue
    case "$RISK_STEM_STOP" in *" $stem "*) continue;; esac
    n=$( { git -C "$root" grep -l --untracked -F -e "$stem" -- . ":!$p" ":!docs/plans" ":!.cc-sessions" 2>/dev/null || true; } | wc -l | tr -d ' ')
    if [ "$n" -gt "$max" ]; then max=$n; maxf=$p; fi
  done <<< "$files"
  # History floor: escalations and risk promotions recorded on these paths in
  # docs/solutions/plan-defaults.json (plan-defaults.sh; loop.reference.md §Plan defaults).
  # A missing file is no floor; a malformed one is reported as history null.
  local hist='{"floor":"fast","reasons":[]}' hp=()
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    printf '%s' "$p" | grep -Eq '^[A-Za-z0-9_.@+-][A-Za-z0-9._/@+-]*$' || continue
    case "/$p/" in */../*) continue;; esac
    hp+=("$p")
  done <<< "$files"
  if [ "${#hp[@]}" -gt 0 ]; then
    hist=$( (cd "$root" && bash "$SCRIPT_DIR/plan-defaults.sh" match "${hp[@]}") 2>/dev/null \
            | jq -c '{floor: .risk_floor, reasons}' 2>/dev/null) || hist=null
    [ -n "$hist" ] || hist=null
  fi
  local deep_fanin="${BLITZ_RISK_FANIN_DEEP:-10}" deep_files="${BLITZ_RISK_FILES_DEEP:-15}" deep_tasks="${BLITZ_RISK_TASKS_DEEP:-8}"
  jq -nc --argjson files "$nfiles" --argjson tasks "$tasks" --argjson max "$max" --arg maxf "$maxf" \
    --arg risky "$risky" --argjson df "$deep_fanin" --argjson dfl "$deep_files" --argjson dt "$deep_tasks" \
    --argjson hist "$hist" '
    def rank: {"fast": 0, "standard": 1, "deep": 2}[.] // 0;
    ($risky | split("\n") | map(select(length > 0))) as $r
    | (if ($r | length) > 0 or $max >= $df or $files > $dfl or $tasks > $dt then "deep"
       elif $tasks <= 2 and $files <= 3 and $max < 3 then "fast"
       else "standard" end) as $base
    | (($hist // {}).floor // "fast") as $floor
    | {risk: (if ($floor | rank) > ($base | rank) then $floor else $base end),
       signals: {files: $files, tasks: $tasks, risky: $r, max_fanin: $max, fanin_file: (if $maxf == "" then null else $maxf end),
                 history: $hist}}'
}

# Multi-agent fan-out is a deep-path tool (loop.reference.md §Risk paths): build
# runs waves on a deep plan, or when the user passed --parallel. The flag is a
# human decision and wins; `override` tells build to log a Ruling line for it.
cmd_fanout() {
  local plan="$1" flag=false spec risk src
  shift
  while [ $# -gt 0 ]; do
    case "$1" in
      --parallel) flag=true;;
      *) die "fanout: unknown option '$1'";;
    esac
    shift
  done
  require_file "$(plan_file "$plan")"
  spec="$PLANS_DIR/$plan/spec.md"
  risk=""
  if [ -f "$spec" ]; then
    risk=$(awk 'NR==1 && $0 != "---" {exit} NR>1 && $0=="---" {exit} NR>1 && index($0, "risk:")==1 {sub("^risk:[ ]*",""); gsub(/^"|"$/,""); print; exit}' "$spec")
  fi
  case "$risk" in
    fast|standard|deep) src=spec;;
    *) risk=$(cmd_risk "$plan" | jq -r .risk); src=computed;;
  esac
  local off=false
  [ "${BLITZ_FANOUT:-}" = off ] && off=true
  jq -nc --arg risk "$risk" --arg src "$src" --argjson flag "$flag" --argjson off "$off" '
    if $risk == "deep" and $flag then
      {fanout: "waves", override: false, reason: "--parallel on a deep plan"}
    elif $risk == "deep" and $off then
      {fanout: "sequential", override: false, reason: "risk: deep, but BLITZ_FANOUT=off"}
    elif $risk == "deep" then
      {fanout: "waves", override: false, reason: "risk: deep"}
    elif $flag then
      {fanout: "waves", override: true, reason: ("--parallel overrides risk: " + $risk)}
    else
      {fanout: "sequential", override: false, reason: ("risk: " + $risk + "; fan-out runs only on the deep path")}
    end
    | {fanout, risk: $risk, risk_source: $src, override, reason}'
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
  drop)   [ $# -ge 2 ] || usage; cmd_drop "$@";;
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
  risk)   [ $# -ge 1 ] || usage; cmd_risk "$@";;
  fanout) [ $# -ge 1 ] || usage; cmd_fanout "$@";;
  -h|--help|help) sed -n '2,/^# Contract/p' "$0"; exit 0;;
  *) die "unknown command '$cmd'";;
esac
