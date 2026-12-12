#!/usr/bin/env bash
# loop-run.sh: unattended driver for `/blitz:next --loop`, one fresh `claude -p`
# process per tick (loop.reference.md §Running the loop, "Shell loop").
#
# Each tick:
#   1. deletes .cc-sessions/hooks-alive;
#   2. runs claude -p "/blitz:next --loop" --permission-mode auto --permission-prompts none
#      --max-turns <turns> --max-budget-usd <budget> --output-format json --json-schema <tick>,
#      stdout and stderr appended to the log;
#   3. refuses to continue when the tick did not recreate hooks-alive: session-start.sh
#      writes it, so its absence means plugin hooks did not run (`--bare`, `--safe-mode`,
#      `disableAllHooks`, or blitz not installed) and the Stop gate, the guards and the
#      kill switch were all off;
#   4. reads the marker from the result's structured_output {marker, row, summary}
#      (marker: LOOP_DONE | LOOP_ESCALATE | LOOP_DEFER | TICK); when structured_output is
#      absent, from the final .result text only, never from tool output or stderr;
#   5. adds the result's total_cost_usd to the run total;
#   6. stops on the marker, the kill switch, the tick cap, or the total budget.
# A tick that exits non-zero (143 = the child was SIGTERMed and its turn lost) or whose
# result says is_error counts toward the three-in-a-row stop; the next tick re-derives
# state from next-state.sh, so a lost turn is never replayed. SIGINT/SIGTERM to this
# driver stops the running tick first.
#
# Usage: scripts/loop-run.sh [--max-ticks N] [--budget USD] [--max-turns N]
#                            [--defer-wait SECONDS] [--total-budget USD] [--log FILE]
#                            [-- <extra claude flags>]
#   --max-ticks   ticks before giving up (default 50)
#   --budget      per-tick --max-budget-usd (default 8)
#   --max-turns   per-tick --max-turns (default 80)
#   --defer-wait  pause after LOOP_DEFER or a failed tick (default 300)
#   --total-budget stop once the ticks' summed total_cost_usd reaches USD (default: none)
#   --log         append every tick's output here (default .cc-sessions/loop-run.log)
# Extra flags after `--` go to claude; --bare, --safe-mode, --dangerously-skip-permissions,
# --permission-mode, --permission-prompts, --output-format, --json-schema and -p/--print
# are refused (they disable or replace what this driver relies on).
# BLITZ_CLAUDE_BIN overrides the claude binary (tests).
#
# Exit: 0 LOOP_DONE · 3 hooks did not run · 4 kill switch (.cc-sessions/STOP) ·
#       5 tick cap reached · 6 three ticks in a row failed with no marker ·
#       7 total budget reached · 10 LOOP_ESCALATE (a human must rule) · 2 usage error ·
#       130/143 this driver was interrupted
set -uo pipefail

MAX_TICKS=50; BUDGET=8; MAX_TURNS=80; DEFER_WAIT=300; LOG=""; TOTAL_BUDGET=""
TICK_SCHEMA='{"type":"object","properties":{"marker":{"type":"string","enum":["LOOP_DONE","LOOP_ESCALATE","LOOP_DEFER","TICK"]},"row":{"type":"integer","minimum":0,"maximum":5},"summary":{"type":"string","maxLength":200}},"required":["marker"],"additionalProperties":false}'
EXTRA=()
usage() { sed -n '2,/^set -uo/p' "$0" | sed '$d; s/^# \{0,1\}//' >&2; exit 2; }
num() { case "$2" in ''|*[!0-9.]*) echo "loop-run.sh: $1 needs a number, got '$2'" >&2; exit 2;; esac; }
while [ $# -gt 0 ]; do
  case "$1" in
    --max-ticks) num "$1" "${2:-}"; MAX_TICKS="$2"; shift 2;;
    --budget) num "$1" "${2:-}"; BUDGET="$2"; shift 2;;
    --max-turns) num "$1" "${2:-}"; MAX_TURNS="$2"; shift 2;;
    --defer-wait) num "$1" "${2:-}"; DEFER_WAIT="$2"; shift 2;;
    --total-budget) num "$1" "${2:-}"; TOTAL_BUDGET="$2"; shift 2;;
    --log) LOG="${2:-}"; [ -n "$LOG" ] || usage; shift 2;;
    --) shift; EXTRA=("$@"); break;;
    -h|--help) usage;;
    *) echo "loop-run.sh: unknown flag $1" >&2; usage;;
  esac
done
for f in "${EXTRA[@]+"${EXTRA[@]}"}"; do
  case "$f" in
    --bare|--safe-mode|--dangerously-skip-permissions|--permission-mode|--permission-mode=*|--permission-prompts|--permission-prompts=*|\
    --output-format|--output-format=*|--json-schema|--json-schema=*|-p|--print)
      echo "loop-run.sh: refusing extra flag $f: it disables blitz's hooks or replaces the permission or output setup this driver relies on" >&2; exit 2;;
  esac
done

ROOT=$(git rev-parse --show-toplevel 2>/dev/null || pwd)
cd "$ROOT" || exit 2
CLAUDE_BIN="${BLITZ_CLAUDE_BIN:-claude}"
command -v "$CLAUDE_BIN" >/dev/null 2>&1 || { echo "loop-run.sh: '$CLAUDE_BIN' not found on PATH" >&2; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "loop-run.sh: jq is required to read the tick result" >&2; exit 2; }
SESSIONS_DIR="$ROOT/.cc-sessions"
mkdir -p "$SESSIONS_DIR"
SENTINEL="$SESSIONS_DIR/hooks-alive"
[ -n "$LOG" ] || LOG="$SESSIONS_DIR/loop-run.log"
OUT=$(mktemp); ERR=$(mktemp); CHILD=""
trap 'rm -f "$OUT" "$ERR"' EXIT

say() { printf '[loop-run] %s\n' "$*" | tee -a "$LOG" >&2; }
stop_on_signal() {  # stop_on_signal <exit code> <name>
  [ -n "$CHILD" ] && kill -TERM "$CHILD" 2>/dev/null && wait "$CHILD" 2>/dev/null
  say "interrupted by $2; tick $tick stopped"
  exit "$1"
}
trap 'stop_on_signal 130 SIGINT' INT
trap 'stop_on_signal 143 SIGTERM' TERM
spent=0

failed_in_row=0
tick=0
while [ "$tick" -lt "$MAX_TICKS" ]; do
  if [ -e "$SESSIONS_DIR/STOP" ]; then say "kill switch $SESSIONS_DIR/STOP present; stopping"; exit 4; fi
  tick=$((tick + 1))
  say "tick $tick/$MAX_TICKS ($(date -u +%FT%TZ))"
  rm -f "$SENTINEL"
  rc=0
  "$CLAUDE_BIN" -p "/blitz:next --loop" \
    --permission-mode auto --permission-prompts none \
    --max-turns "$MAX_TURNS" --max-budget-usd "$BUDGET" \
    --output-format json --json-schema "$TICK_SCHEMA" \
    "${EXTRA[@]+"${EXTRA[@]}"}" </dev/null >"$OUT" 2>"$ERR" &
  CHILD=$!
  wait "$CHILD" || rc=$?
  CHILD=""
  cat "$OUT" "$ERR" >> "$LOG"
  if [ ! -s "$SENTINEL" ]; then
    say "blitz hooks did not run this tick (no $SENTINEL): --bare, --safe-mode, disableAllHooks, or blitz not installed. Stopping: an unhooked loop has no Stop gate, guards or kill switch."
    exit 3
  fi
  marker=""; cost=0; is_error=false
  if jq -e 'type == "object"' "$OUT" >/dev/null 2>&1; then
    marker=$(jq -r '(.structured_output.marker? // empty), ((.result // "") | tostring | [scan("LOOP_DONE|LOOP_ESCALATE|LOOP_DEFER")] | last // empty)' "$OUT" | head -1)
    cost=$(jq -r '.total_cost_usd // 0 | tonumber? // 0' "$OUT")
    is_error=$(jq -r '.is_error == true' "$OUT")
  fi
  spent=$(awk -v a="$spent" -v b="$cost" 'BEGIN{printf "%.4f", a + b}')
  say "tick $tick marker=${marker:-none} cost=\$$cost total=\$$spent"
  case "$marker" in
    LOOP_DONE) say "LOOP_DONE"; exit 0;;
    LOOP_ESCALATE) say "LOOP_ESCALATE: a human must rule (see the tick output in $LOG)"; exit 10;;
  esac
  if [ -n "$TOTAL_BUDGET" ] && awk -v a="$spent" -v b="$TOTAL_BUDGET" 'BEGIN{exit !(a >= b)}'; then
    say "total budget \$$TOTAL_BUDGET reached (\$$spent over $tick ticks); stopping"
    exit 7
  fi
  case "$marker" in
    LOOP_DEFER) failed_in_row=0; say "LOOP_DEFER; waiting ${DEFER_WAIT}s"; sleep "$DEFER_WAIT";;
    TICK) failed_in_row=0;;
    *)
      if [ "$rc" -ne 0 ] || [ "$is_error" = true ]; then
        failed_in_row=$((failed_in_row + 1))
        if [ "$rc" -eq 143 ]; then say "tick was terminated (exit 143) and its turn lost ($failed_in_row in a row)"
        else say "tick exited $rc (is_error=$is_error) with no marker ($failed_in_row in a row)"; fi
        if [ "$failed_in_row" -ge 3 ]; then say "three failed ticks in a row; stopping"; exit 6; fi
        sleep "$DEFER_WAIT"
      else
        failed_in_row=0
      fi;;
  esac
done
say "tick cap $MAX_TICKS reached; stopping"
exit 5
