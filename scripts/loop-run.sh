#!/usr/bin/env bash
# loop-run.sh: unattended driver for `/blitz:next --loop`, one fresh `claude -p`
# process per tick (loop.reference.md §Running the loop, "Shell loop").
#
# Each tick:
#   1. deletes .cc-sessions/hooks-alive;
#   2. runs claude -p "/blitz:next --loop" --permission-mode auto --permission-prompts none
#      --max-turns <turns> --max-budget-usd <budget>, tee'd to the log;
#   3. refuses to continue when the tick did not recreate hooks-alive: session-start.sh
#      writes it, so its absence means plugin hooks did not run (`--bare`, `--safe-mode`,
#      `disableAllHooks`, or blitz not installed) and the Stop gate, the guards and the
#      kill switch were all off;
#   4. stops on the tick's marker, the kill switch, or the tick cap.
#
# Usage: scripts/loop-run.sh [--max-ticks N] [--budget USD] [--max-turns N]
#                            [--defer-wait SECONDS] [--log FILE] [-- <extra claude flags>]
#   --max-ticks   ticks before giving up (default 50)
#   --budget      per-tick --max-budget-usd (default 8)
#   --max-turns   per-tick --max-turns (default 80)
#   --defer-wait  pause after LOOP_DEFER or a failed tick (default 300)
#   --log         append every tick's output here (default .cc-sessions/loop-run.log)
# Extra flags after `--` go to claude; --bare, --safe-mode, --dangerously-skip-permissions
# and --permission-mode are refused (they disable or replace what this driver relies on).
# BLITZ_CLAUDE_BIN overrides the claude binary (tests).
#
# Exit: 0 LOOP_DONE · 3 hooks did not run · 4 kill switch (.cc-sessions/STOP) ·
#       5 tick cap reached · 6 three ticks in a row failed with no marker ·
#       10 LOOP_ESCALATE (a human must rule) · 2 usage error
set -uo pipefail

MAX_TICKS=50; BUDGET=8; MAX_TURNS=80; DEFER_WAIT=300; LOG=""
EXTRA=()
usage() { sed -n '2,28p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }
num() { case "$2" in ''|*[!0-9.]*) echo "loop-run.sh: $1 needs a number, got '$2'" >&2; exit 2;; esac; }
while [ $# -gt 0 ]; do
  case "$1" in
    --max-ticks) num "$1" "${2:-}"; MAX_TICKS="$2"; shift 2;;
    --budget) num "$1" "${2:-}"; BUDGET="$2"; shift 2;;
    --max-turns) num "$1" "${2:-}"; MAX_TURNS="$2"; shift 2;;
    --defer-wait) num "$1" "${2:-}"; DEFER_WAIT="$2"; shift 2;;
    --log) LOG="${2:-}"; [ -n "$LOG" ] || usage; shift 2;;
    --) shift; EXTRA=("$@"); break;;
    -h|--help) usage;;
    *) echo "loop-run.sh: unknown flag $1" >&2; usage;;
  esac
done
for f in "${EXTRA[@]+"${EXTRA[@]}"}"; do
  case "$f" in
    --bare|--safe-mode|--dangerously-skip-permissions|--permission-mode|--permission-mode=*|--permission-prompts|--permission-prompts=*)
      echo "loop-run.sh: refusing extra flag $f: it disables blitz's hooks or replaces the permission setup this driver relies on" >&2; exit 2;;
  esac
done

ROOT=$(git rev-parse --show-toplevel 2>/dev/null || pwd)
cd "$ROOT" || exit 2
CLAUDE_BIN="${BLITZ_CLAUDE_BIN:-claude}"
command -v "$CLAUDE_BIN" >/dev/null 2>&1 || { echo "loop-run.sh: '$CLAUDE_BIN' not found on PATH" >&2; exit 2; }
SESSIONS_DIR="$ROOT/.cc-sessions"
mkdir -p "$SESSIONS_DIR"
SENTINEL="$SESSIONS_DIR/hooks-alive"
[ -n "$LOG" ] || LOG="$SESSIONS_DIR/loop-run.log"
OUT=$(mktemp); trap 'rm -f "$OUT"' EXIT

say() { printf '[loop-run] %s\n' "$*" | tee -a "$LOG" >&2; }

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
    "${EXTRA[@]+"${EXTRA[@]}"}" </dev/null >"$OUT" 2>&1 || rc=$?
  cat "$OUT" >> "$LOG"
  if [ ! -s "$SENTINEL" ]; then
    say "blitz hooks did not run this tick (no $SENTINEL): --bare, --safe-mode, disableAllHooks, or blitz not installed. Stopping: an unhooked loop has no Stop gate, guards or kill switch."
    exit 3
  fi
  marker=$(grep -oE 'LOOP_DONE|LOOP_ESCALATE|LOOP_DEFER' "$OUT" | tail -1 || true)
  case "$marker" in
    LOOP_DONE) say "LOOP_DONE"; exit 0;;
    LOOP_ESCALATE) say "LOOP_ESCALATE: a human must rule (see the tick output in $LOG)"; exit 10;;
    LOOP_DEFER) failed_in_row=0; say "LOOP_DEFER; waiting ${DEFER_WAIT}s"; sleep "$DEFER_WAIT";;
    *)
      if [ "$rc" -ne 0 ]; then
        failed_in_row=$((failed_in_row + 1))
        say "tick exited $rc with no marker ($failed_in_row in a row)"
        if [ "$failed_in_row" -ge 3 ]; then say "three failed ticks in a row; stopping"; exit 6; fi
        sleep "$DEFER_WAIT"
      else
        failed_in_row=0
      fi;;
  esac
done
say "tick cap $MAX_TICKS reached; stopping"
exit 5
