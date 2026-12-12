#!/usr/bin/env bash
# tasks-guard.sh: PreToolUse guard for the plan files the main thread owns
# (loop.md §Structural rules; the take-home "Default-FAIL" pattern).
#
#   docs/plans/<slug>/tasks.json   written only by scripts/tasks.sh, from any context
#   docs/plans/<slug>/progress.md  the main thread's ledger: a subagent never writes it
#   docs/sweeps/findings.jsonl     the findings ledger, written only by scripts/findings.sh
#   docs/plans/goals.jsonl         the goal queue, written only by scripts/goals.sh
#   docs/plans/<slug>/holdout.json plan-review's held-out checks, written only by
#                                  scripts/tasks.sh holdout; hidden from dev/test-writer
#   docs/solutions/plan-defaults.json  learn's planning defaults, written only by
#                                  scripts/plan-defaults.sh build
#
# Matchers: Write|Edit|NotebookEdit|Read (file_path) and Bash|PowerShell (command).
# Read is checked only for holdout.json from a dev/test-writer subagent and for a whole-file
# read of check-registry.json; every other Read is allowed.
# Blocks (exit 2) when:
#   - a Write/Edit targets .../docs/plans/<slug>/tasks.json
#   - a shell command redirects into, edits in place, or replaces such a file
#     without going through scripts/tasks.sh
#   - stdin carries a non-empty `agent_type` (subagent context) and the call writes
#     .../docs/plans/<slug>/progress.md by either route; the main conversation
#     (no agent_type on stdin) keeps editing progress.md
#   - a Write/Edit, or a shell redirect/mv/cp/rm/tee/sed -i, targets docs/plans/goals.jsonl,
#     docs/plans/<slug>/holdout.json or docs/solutions/plan-defaults.json (their scripts never
#     need a redirect into the path)
#   - a blitz:dev or blitz:test-writer subagent reads holdout.json by Read or names it in a
#     shell command: the builder must not see the checks that judge it. Best effort only:
#     a recursive grep of docs/plans still reaches it; the write block is the hard guarantee.
#   - a Write/Edit targets docs/sweeps/findings.jsonl, or a shell command writes it by any
#     route, even when the same command also calls scripts/findings.sh (findings.sh writes
#     the file internally, so a redirect paired with it is a bypass)
#   - a Read of skills/_shared/check-registry.json (any copy of that file name) without a
#     `limit`, or with a limit above BLITZ_REGISTRY_READ_LINES (300): the registry is about
#     35K tokens and is queried with jq (quality.reference.md §Selection contract). Ranged
#     reads stay allowed (editing the file needs one); shell reads (`jq`, `cat`) are not policed.
# BLITZ_TASKS_GUARD_OFF=1 disables the guard (migration or repair by the operator).
# Containment: environment-layer guard (TB-2 for tasks.json, TB-3 for progress.md).
# Canonical posture: /_shared/security.md.
set -euo pipefail
. "$(dirname "$0")/_lib/common.sh"

INPUT=$(cat 2>/dev/null || echo "{}")
[ "${BLITZ_TASKS_GUARD_OFF:-0}" = "1" ] && exit 0
blitz_guard_input tasks-guard

TASKS_RX='(^|[/ "=])docs/plans/[^/]+/tasks\.json'
FINDINGS_RX='(^|[/ "=])docs/sweeps/findings\.jsonl'
PROGRESS_RX='(^|[/ "=])docs/plans/[^/]+/progress\.md'
GOALS_RX='(^|[/ "=])docs/plans/goals\.jsonl'
HOLDOUT_RX='(^|[/ "=])docs/plans/[^/]+/holdout\.json'
DEFAULTS_RX='(^|[/ "=])docs/solutions/plan-defaults\.json'
TOOL=$(printf '%s' "$INPUT" | jq -r '.tool_name // empty' 2>/dev/null || true)
FILE_PATH=$(printf '%s' "$INPUT" | jq -r '.tool_input.file_path // .tool_input.notebook_path // empty' 2>/dev/null || true)
COMMAND=$(printf '%s' "$INPUT" | jq -r '.tool_input.command // empty' 2>/dev/null || true)
# agent_type is set by the harness in subagent context; capped because it is echoed.
AGENT_TYPE=$(printf '%s' "$INPUT" | jq -r '.agent_type // empty' 2>/dev/null | cut -c1-80 || true)

# shell_writes <command> <path-regex>: the command redirects into, edits in place,
# replaces, tees into, or opens for writing a path matching <path-regex> (full path,
# e.g. 'docs/plans/[^/]+/tasks\.json').
shell_writes() {
  local cmd="$1" f="$2"
  printf '%s' "$cmd" | grep -qE '>[>|]?[[:space:]]*"?[^ "|;&]*'"$f" \
    || printf '%s' "$cmd" | grep -qE 'sed[[:space:]]+(-[a-zA-Z]*i|--in-place)[^|;&]*'"$f" \
    || printf '%s' "$cmd" | grep -qE '\btee\b[^|;&]*'"$f" \
    || printf '%s' "$cmd" | grep -qE '\b(mv|cp|rm|truncate|sponge)\b[^|;&]*'"$f" \
    || printf '%s' "$cmd" | grep -qE 'open\([^)]*'"$f"'[^)]*["'"'"']w'
}

block() {  # block <what>: tasks.json written other than through scripts/tasks.sh
  blitz_log_event "hook" "tasks_guard_block" "$1" "$(jq -nc --arg t "$TOOL" '{tool:$t,file:"tasks.json"}')"
  printf 'BLOCKED: %s\n  tasks.json is written only by scripts/tasks.sh (add | set | verify). Direct edits would let a task be marked done without its verify[] running.\n' "$1" >&2
  exit 2
}

block_progress() {  # block_progress <what>: progress.md written from subagent context
  blitz_log_event "hook" "tasks_guard_block" "$1" "$(jq -nc --arg t "$TOOL" --arg a "$AGENT_TYPE" '{tool:$t,file:"progress.md",agent_type:$a}')"
  printf 'BLOCKED: %s\n  docs/plans/<slug>/progress.md is the main thread'"'"'s ledger (loop.md §Structural rules). A subagent (%s) reports its outcome in its reply; the orchestrator records it at the task boundary.\n' "$1" "$AGENT_TYPE" >&2
  exit 2
}

block_findings() {  # block_findings <what>: findings.jsonl written other than through scripts/findings.sh
  blitz_log_event "hook" "tasks_guard_block" "$1" "$(jq -nc --arg t "$TOOL" '{tool:$t,file:"findings.jsonl"}')"
  printf 'BLOCKED: %s\n  docs/sweeps/findings.jsonl is written only by scripts/findings.sh (add | import | reconcile | rule | merge). Direct writes break its fingerprints and ledger invariants.\n' "$1" >&2
  exit 2
}

# norm_path <path>: collapse //, /./ and resolve .. lexically.
norm_path() {
  local -a parts=() out=()
  local p
  IFS=/ read -ra parts <<<"$1" || true
  for p in ${parts[@]+"${parts[@]}"}; do
    case "$p" in
      ''|.) ;;
      ..) if [ "${#out[@]}" -gt 0 ]; then unset 'out[${#out[@]}-1]'; fi ;;
      *) out+=("$p") ;;
    esac
  done
  local IFS=/
  printf '%s' "${out[*]-}"
}

# findings_cmd_blocked <command>: allow-list over every shell segment that mentions the
# basename findings.jsonl (any path form). Allowed: the canonical writer (no redirect), or
# an allow-listed read command with no redirect / in-place / of= / tee / substitution.
# Also: after a cd into docs/sweeps, any later writing segment is refused.
findings_cmd_blocked() {
  local cmd seg cdsweeps=0 wr rd gt
  local writer_rx='^((bash|sh)[[:space:]]+)?[^[:space:]]*scripts/findings\.sh([[:space:]]|$)'
  local read_rx='^(cat|head|tail|wc|less|grep|rg|jq|ls|test|\[|stat|file|diff|cmp)[[:space:]]'
  # The ledger is named only when findings.jsonl is a whole path component.
  local ledger_rx='(^|[/[:space:]"'"'"'=(])findings\.jsonl'
  local gitdestr_rx='^git([[:space:]]+-[^[:space:]]+)*[[:space:]]+(checkout|restore|stash|reset|clean|rm|mv)([[:space:]]|$)'
  local dirname_rx='docs/sweeps/?([[:space:]]|$)'
  local dirwr_rx='(^|[^[:alnum:]_])tee([^[:alnum:]_]|$)|(^|[[:space:]])(mv|cp|dd|install|rsync|ln)[[:space:]]|(perl|sed)[[:space:]].*(-[a-zA-Z]*i|--in-place)'
  local git_rx='^git([[:space:]]+-[^[:space:]]+)*[[:space:]]+(add|diff|log|show|status|blame|commit|ls-files)([[:space:]]|$)'
  local cd_rx='^(cd|pushd)[[:space:]].*docs/sweeps'
  local wr_rx='>|(^|[^[:alnum:]_])tee([^[:alnum:]_]|$)|(^|[[:space:]])(mv|cp|dd|install|rsync)[[:space:]]|(perl|sed)[[:space:]].*(-[a-zA-Z]*i|--in-place)'
  # Normalized copy: quote characters and backslashes removed (superset match on spellings
  # such as findings.json""l or findings\.jsonl).
  cmd=$(printf '%s' "$1" | tr -d "\"'\\\\" | sed -E 's/[0-9]*>&[0-9-]+//g; s/&>[[:space:]]*\/dev\/null([[:space:]]|$)/ /g; s/[0-9]*>[[:space:]]*\/dev\/null([[:space:]]|$)/ /g' | tr ';&|' '\n\n\n')
  while IFS= read -r seg || [ -n "$seg" ]; do
    seg="${seg#"${seg%%[![:space:]]*}"}"
    [ -z "$seg" ] && continue
    if [[ "$seg" =~ $cd_rx ]]; then cdsweeps=1; continue; fi
    if [ "$cdsweeps" = 1 ] && [[ "$seg" =~ $wr_rx ]]; then return 0; fi
    # Destructive git / rm / mv on the sweeps directory itself or on the ledger. Other files
    # in docs/sweeps (ratchet.json, written by tmp + mv) are not the ledger and stay allowed.
    if [[ "$seg" =~ $gitdestr_rx || "$seg" =~ ^(rm|mv)[[:space:]] ]] && [[ "$seg" =~ $dirname_rx || "$seg" =~ $ledger_rx ]]; then return 0; fi
    if [ "$cdsweeps" = 1 ] && [[ "$seg" =~ $gitdestr_rx ]]; then return 0; fi
    if [[ ! "$seg" =~ $writer_rx ]] && [[ "$seg" =~ $dirname_rx ]] && [[ "$seg" =~ $dirwr_rx ]]; then return 0; fi
    [[ "$seg" =~ $ledger_rx ]] || continue
    gt=0; [[ "$seg" == *'>'* || "$seg" == *'$('* || "$seg" == *'`'* ]] && gt=1
    if [[ "$seg" =~ $writer_rx ]]; then
      [ "$gt" = 0 ] && continue
      return 0
    fi
    if [[ "$seg" =~ $read_rx || "$seg" =~ $git_rx ]]; then
      [ "$gt" = 1 ] && return 0
      [[ "$seg" == *--in-place* || "$seg" == *of=* ]] && return 0
      [[ "$seg" =~ (^|[^[:alnum:]_])tee([^[:alnum:]_]|$) ]] && return 0
      if [[ ! "$seg" =~ ^(grep|rg)[[:space:]] ]] && [[ "$seg" =~ (^|[[:space:]])-i([[:space:]]|$) ]]; then return 0; fi
      continue
    fi
    return 0
  done <<<"$cmd"
  return 1
}

block_file() {  # block_file <file> <writer> <what>
  blitz_log_event "hook" "tasks_guard_block" "$3" "$(jq -nc --arg t "$TOOL" --arg f "$1" '{tool:$t,file:$f}')"
  printf 'BLOCKED: %s\n  %s is written only by %s.\n' "$3" "$1" "$2" >&2
  exit 2
}
BUILDER=0; case "$AGENT_TYPE" in blitz:dev|blitz:test-writer|dev|test-writer) BUILDER=1;; esac

# Read: holdout.json from a builder subagent, and a whole read of the check registry, are
# refused; every other read passes.
if [ "$TOOL" = "Read" ]; then
  case "$FILE_PATH" in
    check-registry.json|*/check-registry.json)
      lim=$(printf '%s' "$INPUT" | jq -r '.tool_input.limit // empty' 2>/dev/null || true)
      max="${BLITZ_REGISTRY_READ_LINES:-300}"
      case "$lim" in ''|*[!0-9]*) lim=0;; esac
      case "$max" in ''|*[!0-9]*) max=300;; esac
      if [ "$lim" -eq 0 ] || [ "$lim" -gt "$max" ]; then
        blitz_log_event "hook" "tasks_guard_block" "whole read of check-registry.json" "$(jq -nc --arg f "$FILE_PATH" '{tool:"Read",file:$f}')"
        printf 'BLOCKED: Read of %s without a limit (or above %s lines).
  The check registry is about 35K tokens of data: query it with jq instead (quality.reference.md §Selection contract), e.g.
  jq -r --arg id det-11 '"'"'.checks[] | select(.id==$id)'"'"' "%s"
  A ranged Read (offset + limit <= %s) is allowed.
' "$FILE_PATH" "$max" "$FILE_PATH" "$max" >&2
        exit 2
      fi;;
  esac
  if [ "$BUILDER" = 1 ] && [ -n "$FILE_PATH" ] && printf '%s' "$FILE_PATH" | grep -qE "$HOLDOUT_RX"; then
    block_file "holdout.json" "scripts/tasks.sh holdout" "$AGENT_TYPE may not read held-out checks ($FILE_PATH): they judge its work"
  fi
  exit 0
fi

# goals.jsonl, holdout.json and plan-defaults.json: no file-tool writes, no shell writes.
if [ -n "$FILE_PATH" ] && printf '%s' "$FILE_PATH" | grep -qE "$GOALS_RX"; then
  block_file "docs/plans/goals.jsonl" "scripts/goals.sh" "direct $TOOL to $FILE_PATH"
fi
if [ -n "$FILE_PATH" ] && printf '%s' "$FILE_PATH" | grep -qE "$HOLDOUT_RX"; then
  block_file "holdout.json" "scripts/tasks.sh holdout" "direct $TOOL to $FILE_PATH"
fi
if [ -n "$FILE_PATH" ] && printf '%s' "$FILE_PATH" | grep -qE "$DEFAULTS_RX"; then
  block_file "docs/solutions/plan-defaults.json" "scripts/plan-defaults.sh build" "direct $TOOL to $FILE_PATH"
fi
if [ -n "$COMMAND" ]; then
  if printf '%s' "$COMMAND" | grep -qE "$DEFAULTS_RX" && shell_writes "$COMMAND" 'docs/solutions/plan-defaults\.json'; then
    block_file "docs/solutions/plan-defaults.json" "scripts/plan-defaults.sh build" "shell write to plan-defaults.json: $(printf '%s' "$COMMAND" | cut -c1-120)"
  fi
  if printf '%s' "$COMMAND" | grep -qE "$GOALS_RX" && shell_writes "$COMMAND" 'docs/plans/goals\.jsonl'; then
    block_file "docs/plans/goals.jsonl" "scripts/goals.sh" "shell write to goals.jsonl: $(printf '%s' "$COMMAND" | cut -c1-120)"
  fi
  if [ "$BUILDER" = 1 ] && printf '%s' "$COMMAND" | grep -qE 'tasks\.sh[^|;&]*[[:space:]]holdout([[:space:]]|$)'; then
    block_file "holdout.json" "scripts/tasks.sh holdout" "$AGENT_TYPE may not run or list held-out checks: $(printf '%s' "$COMMAND" | cut -c1-120)"
  fi
  if printf '%s' "$COMMAND" | grep -qE "$HOLDOUT_RX"; then
    if [ "$BUILDER" = 1 ]; then
      block_file "holdout.json" "scripts/tasks.sh holdout" "$AGENT_TYPE may not read held-out checks: $(printf '%s' "$COMMAND" | cut -c1-120)"
    fi
    if shell_writes "$COMMAND" 'docs/plans/[^/]+/holdout\.json'; then
      block_file "holdout.json" "scripts/tasks.sh holdout" "shell write to holdout.json: $(printf '%s' "$COMMAND" | cut -c1-120)"
    fi
  fi
fi

# findings.jsonl: checked before the tasks.sh allow below, and a findings.sh call in the
# same command does not excuse a write (the writer never needs a redirect into the path).
if [ -n "$FILE_PATH" ]; then
  NORM_FP=$(norm_path "$FILE_PATH")
  if printf '%s' "$FILE_PATH" | grep -qE "$FINDINGS_RX" \
    || { [ "${NORM_FP##*/}" = "findings.jsonl" ] && [[ "$NORM_FP" == *sweeps/* ]]; }; then
    block_findings "direct $TOOL to $FILE_PATH"
  fi
fi
if [ -n "$COMMAND" ] && findings_cmd_blocked "$COMMAND"; then
  block_findings "shell write to findings.jsonl: $(printf '%s' "$COMMAND" | cut -c1-120)"
fi

# progress.md, subagent context only. Checked first so a command that pairs a
# legitimate scripts/tasks.sh call with a ledger write is still refused.
if [ -n "$AGENT_TYPE" ]; then
  if [ -n "$FILE_PATH" ] && printf '%s' "$FILE_PATH" | grep -qE "$PROGRESS_RX"; then
    block_progress "subagent $TOOL to $FILE_PATH"
  fi
  if [ -n "$COMMAND" ] && printf '%s' "$COMMAND" | grep -qE "$PROGRESS_RX" && shell_writes "$COMMAND" 'docs/plans/[^/]+/progress\.md'; then
    block_progress "subagent shell write to progress.md: $(printf '%s' "$COMMAND" | cut -c1-120)"
  fi
fi

if [ -n "$FILE_PATH" ] && printf '%s' "$FILE_PATH" | grep -qE "$TASKS_RX"; then
  block "direct $TOOL to $FILE_PATH"
fi

if [ -n "$COMMAND" ] && printf '%s' "$COMMAND" | grep -qE "$TASKS_RX"; then
  # Allowed: reads and the canonical writer.
  if printf '%s' "$COMMAND" | grep -qE 'scripts/tasks\.sh'; then exit 0; fi
  if shell_writes "$COMMAND" 'docs/plans/[^/]+/tasks\.json'; then
    block "shell write to tasks.json: $(printf '%s' "$COMMAND" | cut -c1-120)"
  fi
fi
exit 0
