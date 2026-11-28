#!/usr/bin/env bash
# _lib/common.sh: shared helper library for blitz hook scripts.
#
# Source this file near the top of each hook script:
#   . "$(dirname "$0")/_lib/common.sh"
#
# Provides: blitz_find_root, blitz_extract, blitz_guard_input, blitz_session_id,
#           blitz_log_event, blitz_live_worktree_paths, blitz_atomic_write,
#           blitz_mktemp_in, blitz_timeout,
#           blitz_session_record_path, blitz_session_record_find,
#           blitz_session_update, blitz_inbox_append,
#           blitz_iso_epoch, blitz_agent_view, blitz_session_stale,
#           blitz_mailbox_send, blitz_mailbox_drain
#
# Designed for set -euo pipefail callers. Every function handles its own
# error paths. Global fallback vars: SESSION_ID, SESSIONS_DIR, INPUT.

# BLITZ_INJECTION_RX: canonical prompt-injection marker pattern (POSIX ERE, for grep -iE).
# Single source of truth for BOTH the live echo path (session-start.sh) and the
# persistent-state classifier (startup-validate.sh) so the two never drift (SEC-R2-03).
# UNION of the historical patterns from both scripts: instruction verbs, role
# directives, tag/role smuggling (HTML-style AND ChatML <|im_start|>/<|im_end|>),
# tool-invocation strings, and secret/exfil markers. Case-insensitivity is the
# caller's responsibility (always pair with grep -i). Keep ERE-safe: `\|` is a
# literal pipe, `\.` a literal dot; both are escaped for grep -E.
# `system:` carries the word-start guard `(^|[^a-z])` so `filesystem:` and
# `ecosystem:` do not match; under -i the bracket excludes A-Z as well. The
# consumers are grep -iE (hooks, scripts) and Python `re` with re.I
# (scripts/sessions-dashboard.sh); both read this ERE subset unchanged.
BLITZ_INJECTION_RX='(ignore (the )?(previous|above)|you are now|disregard (all|previous|the)|new instructions:|(^|[^a-z])system:|</?(system|tool|assistant|im_start|im_end)>|tool_call|<\|.*\|>|exfiltrat|\.aws/credentials|BEGIN (RSA|OPENSSH|PRIVATE))'

# blitz_find_root [start_dir]
# Walk up from start_dir (or pwd) looking for .claude-plugin/.
# Prints absolute project root. Falls back to pwd on miss; returns 1.
blitz_find_root() {
  # Nearest .claude-plugin/ above pwd (the plugin repo itself), else the git
  # toplevel (a consumer project), else pwd. Always returns 0: callers run under
  # `set -e` and a failing command substitution inside an assignment would abort
  # the hook with exit 1, which PreToolUse treats as non-blocking (fail-open).
  local dir start
  start="$(cd "${1:-$(pwd)}" 2>/dev/null && pwd || pwd)"
  dir="$start"
  while [ "$dir" != "/" ]; do
    if [ -d "$dir/.claude-plugin" ]; then
      printf '%s\n' "$dir"
      return 0
    fi
    dir="$(dirname "$dir")"
  done
  dir="$(git -C "$start" rev-parse --show-toplevel 2>/dev/null || true)"
  printf '%s\n' "${dir:-$start}"
  return 0
}

# blitz_extract field [json_string]
# Extract a JSON field from json_string (default: $INPUT).
# Tries top-level first (.field), then nested under tool_input (.tool_input.field).
# Prints empty string on miss. Safe under set -e.
# Field name validated against [a-zA-Z_][a-zA-Z0-9_]* to prevent jq filter injection
# in case a caller passes a non-literal field name.
blitz_extract() {
  local field="$1" input="${2:-${INPUT:-}}"
  case "$field" in
    [a-zA-Z_]*) ;;  # valid identifier prefix
    *) return 0 ;;
  esac
  case "$field" in
    *[!a-zA-Z0-9_]*) return 0 ;;  # contains non-identifier char
  esac
  local val
  val=$(printf '%s' "$input" | jq -r --arg f "$field" '.[$f] // empty' 2>/dev/null) \
    && [ -n "$val" ] && { printf '%s\n' "$val"; return 0; } || true
  val=$(printf '%s' "$input" | jq -r --arg f "$field" '.tool_input[$f] // empty' 2>/dev/null) \
    && { printf '%s\n' "$val"; return 0; } || true
  return 0
}

# blitz_guard_input guard_name [json_string]
# Fail-closed input check for BLOCKING PreToolUse guards. A guard that cannot read
# its input must not let the call through: exits 2 (block, reason on stderr) when
# jq is missing or the payload is not a JSON object. BLITZ_GUARD_FAIL_OPEN=1 (set in
# the environment Claude Code starts with, not by the model) restores the old
# fail-open behaviour for a host that cannot install jq.
blitz_guard_input() {
  local name="$1" input="${2:-${INPUT:-}}"
  [ "${BLITZ_GUARD_FAIL_OPEN:-0}" = "1" ] && return 0
  if ! command -v jq >/dev/null 2>&1; then
    echo "BLOCKED by blitz ${name}: jq is not installed, so this guard cannot read the tool call. Install jq (or set BLITZ_GUARD_FAIL_OPEN=1 before starting Claude Code to accept unguarded calls)." >&2
    exit 2
  fi
  if ! printf '%s' "$input" | jq -e 'type == "object"' >/dev/null 2>&1; then
    echo "BLOCKED by blitz ${name}: hook input is not a JSON object, so this guard cannot check the call." >&2
    exit 2
  fi
  return 0
}

# blitz_session_id
# Emit a cli-<8hex> session ID derived from timestamp.
# Falls back gracefully when md5sum / sha256sum absent (e.g., minimal containers).
blitz_session_id() {
  local raw ts
  ts=$(date +%Y%m%d%H%M 2>/dev/null || date +%s)
  raw=$(
    printf '%s' "$ts" | md5sum 2>/dev/null | cut -c1-8 ||
    printf '%s' "$ts" | sha256sum 2>/dev/null | cut -c1-8 ||
    printf '%s' "$ts" | cut -c-8 ||
    echo "unknown"
  ) 2>/dev/null
  printf 'cli-%s' "${raw:-unknown}"
}

# blitz_log_event skill event message [detail_json]
# Append one JSON line to the activity feed via jq (guaranteed valid JSON).
# Uses global SESSION_ID if set; derives one via blitz_session_id() otherwise.
# Uses global SESSIONS_DIR if set; derives from blitz_find_root() otherwise.
blitz_log_event() {
  local skill="${1:-hook}" event="${2:-event}" message="${3:-}" detail="${4:-}"
  # NOTE: `${4:-{}}` is NOT safe here: bash closes the expansion at the first `}`,
  # leaving a stray `}` appended to any caller-supplied detail (invalid JSON, event lost).
  [ -n "$detail" ] || detail='{}'
  local ts session_id sessions_dir
  ts=$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date +%Y-%m-%dT%H:%M:%SZ)
  session_id="${SESSION_ID:-$(blitz_session_id)}"
  sessions_dir="${SESSIONS_DIR:-$(blitz_find_root)/.cc-sessions}"
  mkdir -p "$sessions_dir" 2>/dev/null || true
  jq -nc \
    --arg ts "$ts" \
    --arg session "$session_id" \
    --arg sk "$skill" \
    --arg ev "$event" \
    --arg msg "$message" \
    --argjson det "$detail" \
    '{ts:$ts,session:$session,skill:$sk,event:$ev,message:$msg,detail:$det}' \
    >> "${sessions_dir}/activity-feed.jsonl" 2>/dev/null || true
}

# blitz_live_worktree_paths
# Emit absolute worktree paths owned by background sessions tracked by the
# native agent view (`claude agents`, CC >=2.1.141). One path per line.
#
# Best-effort DATA-LOSS GUARD: a background session edits inside its own
# `.claude/worktrees/<id>` worktree, where uncommitted work lives. Native agent
# view auto-isolates background sessions there (see agents.md §6
# §Interop), so the same `.claude/worktrees/` dir now holds BOTH blitz
# `Agent({isolation:"worktree"})` worktrees AND native background-session
# worktrees. Callers (worktree-prune, cleanup) MUST skip any worktree whose
# path appears here, regardless of merge-status / age / --force, since removing it
# would destroy a live session's uncommitted changes.
#
# Prints nothing and returns 0 when the `claude` CLI or `--json` is unavailable
# (older CC, Bedrock/Vertex, or agent view disabled). Never blocks the caller.
#
# E-041 S1 (C2): only rows whose overlay `state` is working|blocked count as
# live; a done/failed/stopped row's worktree is fair game for the pruner.
blitz_live_worktree_paths() {
  blitz_agent_view | jq -r 'select(.state=="working" or .state=="blocked") | .cwd // empty' 2>/dev/null || true
  return 0
}

# blitz_agent_view
# Normalized native agent view (`claude agents --json --all`, CC >=2.1.141).
# Prints ONE compact JSON object per line, keyed by sessionId:
#   {sessionId,state,status,waitingFor,name,pid,kind,cwd}
# `state` (working|blocked|done|failed|stopped) is taken verbatim when the CLI
# emits it; older builds emit only `status` (busy|waiting|idle), which is
# mapped busy→working, waiting→blocked, idle→idle so callers can key on
# `state` alone. Missing fields are null. Prints nothing and returns 0 when
# the `claude` CLI, `--json`, or `--all` is unavailable (older CC,
# Bedrock/Vertex, agent view disabled) or the output is not a JSON array.
# The jq mapping lives here and ONLY here: an upstream schema change is a
# one-line fix (E-041 §Risks).
blitz_agent_view() {
  command -v claude >/dev/null 2>&1 || return 0
  local json="" t=""
  command -v timeout >/dev/null 2>&1 && t="timeout 8"
  json=$($t claude agents --json --all 2>/dev/null) || json=$($t claude agents --json 2>/dev/null) || return 0
  [ -n "$json" ] || return 0
  printf '%s' "$json" | jq -c '
    if type=="array" then
      .[]? | select(type=="object" and ((.sessionId // "") != "")) |
      { sessionId: .sessionId,
        state: (.state // (if .status=="busy" then "working"
                           elif .status=="waiting" then "blocked"
                           elif .status=="idle" then "idle" else null end)),
        status: (.status // null), waitingFor: (.waitingFor // null),
        name: (.name // null), pid: (.pid // null), kind: (.kind // null),
        cwd: (.cwd // null) }
    else empty end' 2>/dev/null || true
  return 0
}

# blitz_iso_epoch iso8601
# Print the epoch seconds for an ISO-8601 UTC timestamp. GNU date first, BSD
# date, then python3. Returns 1 (prints nothing) when nothing can parse it.
blitz_iso_epoch() {
  local iso="${1:-}"
  [ -n "$iso" ] || return 1
  date -d "$iso" +%s 2>/dev/null && return 0
  date -j -f "%Y-%m-%dT%H:%M:%SZ" "$iso" +%s 2>/dev/null && return 0
  command -v python3 >/dev/null 2>&1 || return 1
  python3 - "$iso" <<'PYEOF' 2>/dev/null && return 0
import sys
from datetime import datetime
print(int(datetime.fromisoformat(sys.argv[1].replace('Z', '+00:00')).timestamp()))
PYEOF
  return 1
}

# blitz_session_stale record_path [agent_view_lines]
# Return 0 iff the session record at record_path is stale:
#   - last_activity older than 30 min AND overlay state ∉ {working, blocked}, OR
#   - started older than 4 h AND no overlay row for that sessionId.
# The overlay is the output of blitz_agent_view (pass it as $2 to avoid one CLI
# call per record; omitted → fetched here). When the overlay is empty (no
# `claude` CLI / `--json`), the time rules alone decide. Unparsable timestamps
# never count as stale (returns 1). The sessionId is `.session_id`, else the
# legacy `.claude_session_id`, else the file stem.
blitz_session_stale() {
  local path="${1:-}" view="${2-__fetch__}"
  [ -f "$path" ] || return 1
  local sid last started now last_e start_e row state
  sid=$(jq -r '.session_id // .claude_session_id // empty' "$path" 2>/dev/null) || return 1
  [ -n "$sid" ] || sid=$(basename "$path" .json)
  last=$(jq -r '.last_activity // .started // empty' "$path" 2>/dev/null) || return 1
  started=$(jq -r '.started // empty' "$path" 2>/dev/null) || return 1
  [ "$view" = "__fetch__" ] && view=$(blitz_agent_view)
  now=$(date +%s)
  row=$(printf '%s\n' "$view" | jq -c --arg sid "$sid" 'select(.sessionId==$sid)' 2>/dev/null | head -1 || true)
  state=$(printf '%s' "$row" | jq -r '.state // empty' 2>/dev/null || true)
  # Overlay row present: agent view is authoritative. A listed session is live
  # (working, blocked, or merely idle while its user reads) unless the platform
  # itself says it ended.
  if [ -n "$row" ]; then
    case "$state" in done|failed|stopped) return 0 ;; *) return 1 ;; esac
  fi
  # No row (process gone, or `claude agents --json` unavailable): time rules.
  if [ -n "$last" ] && last_e=$(blitz_iso_epoch "$last"); then
    [ $((now - last_e)) -gt 1800 ] && return 0
  fi
  if [ -n "$started" ] && start_e=$(blitz_iso_epoch "$started"); then
    [ $((now - start_e)) -gt 14400 ] && return 0
  fi
  return 1
}

# blitz_mailbox_send target_sid kind text
# Append one line to .cc-sessions/mailbox/<target_sid>.jsonl (delivered to the
# target by blitz_mailbox_drain on its next /blitz:* command or session start):
#   {ts,from:$SESSION_ID|"unknown",to,kind:note|unblock|halt,text}
# text is capped at 500 chars and injection-scanned (BLITZ_INJECTION_RX); a
# hit stores the quarantine marker instead. Returns 1 on an unsafe target id
# or unknown kind; never throws under set -e.
blitz_mailbox_send() {
  local target="${1:-}" kind="${2:-note}" text="${3:-}"
  _blitz_safe_id "$target" || return 1
  case "$kind" in note|unblock|halt) ;; *) return 1 ;; esac
  local dir ts from
  dir="$(_blitz_sessions_dir)/mailbox"
  mkdir -p "$dir" 2>/dev/null || return 1
  ts=$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date +%Y-%m-%dT%H:%M:%SZ)
  from="${SESSION_ID:-unknown}"
  text=$(printf '%s' "$text" | tr -d '\r' | tr '\n' ' ' | cut -c1-500)
  if printf '%s' "$text" | grep -qiE "$BLITZ_INJECTION_RX"; then
    text='[quarantined: suspicious field; see startup-validate.sh]'
  fi
  jq -nc --arg ts "$ts" --arg from "$from" --arg to "$target" --arg kind "$kind" --arg text "$text" \
    '{ts:$ts,from:$from,to:$to,kind:$kind,text:$text}' >> "$dir/$target.jsonl" 2>/dev/null || return 1
  return 0
}

# blitz_mailbox_drain sid
# Print each pending line of .cc-sessions/mailbox/<sid>.jsonl as one line
#   [blitz] mailbox <kind> from <from8>: <text>
# then consume the file. The mailbox is untrusted data (TB-2): each printed
# line has every ASCII control byte removed (`tr -d '[:cntrl:]'`; space is kept,
# tab is dropped; Unicode control and format characters are NOT removed), is
# capped at 200 chars and scanned with BLITZ_INJECTION_RX; a hit, or a line that
# is not a JSON object, prints the quarantine marker instead (and is still
# consumed). A mailbox path that is a symlink is neither read nor moved.
# The live file is moved aside atomically before reading, so a line appended by
# blitz_mailbox_send mid-drain lands in a fresh file and is delivered next time.
# Leftover move-aside files (.<sid>.drain.*) from a drain that crashed between
# mv and rm are recovered first, oldest first, then the live mailbox; only
# regular files at least a minute old are taken, so a drain still running in
# another hook of the same session is not re-read. Each file is removed after
# its lines are printed. Delivery is therefore at-least-once across a crash: a
# line is never lost, but a hook killed after printing and before the rm prints
# those lines again on a later drain.
# Per-drain cap: at most BLITZ_MAILBOX_MAX_LINES (default 20; a value that is
# not a positive integer falls back to 20) mailbox lines are printed in total
# across all files. Lines beyond the cap are not dropped: the unread remainder
# of the current file plus every untouched later file is concatenated, in order,
# into one .<sid>.rest.* file (written under a temp name, then renamed, and the
# source files removed only after that rename), and a final line
#   [blitz] mailbox: <N> more pending
# is printed (it does not count against the cap). Unlike .drain.* leftovers,
# .<sid>.rest.* files are taken by the next drain without the one-minute age
# wait, so the remainder is delivered promptly and ahead of newer lines; each is
# claimed by an atomic rename to a fresh .drain.* name before reading, so two
# concurrent drains do not both read it and a crash after the claim falls back
# to the age-based recovery. Logs feed event "mailbox" {count} (lines printed,
# excluding the pending notice) when count > 0. Returns 0 when at least one line
# was printed from any source; 1 otherwise (unsafe id, no pending lines). Never
# throws under set -e.
blitz_mailbox_drain() {
  local sid="${1:-}"
  _blitz_safe_id "$sid" || return 1
  local dir mb moved raw line f g count=0 files=() leftovers max capped=0 ok=1 resttmp rest claimed pending rm_after=()
  max="${BLITZ_MAILBOX_MAX_LINES:-20}"
  case "$max" in ''|*[!0-9]*) max=20 ;; esac
  [ "${#max}" -le 9 ] || max=20
  max=$((10#$max))
  [ "$max" -gt 0 ] || max=20
  dir="$(_blitz_sessions_dir)/mailbox"
  mb="$dir/$sid.jsonl"
  # Leftovers first. ls -tr orders the batch oldest first; names are built from
  # a validated sid, a pid and $RANDOM, so word splitting is safe.
  leftovers=$(find "$dir" -maxdepth 1 -type f \( -name ".$sid.rest.*" -o \( -name ".$sid.drain.*" -mmin +1 \) \) -exec ls -1tr {} + 2>/dev/null || true)
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    case "${f##*/}" in
      ".$sid.rest."*)
        claimed="$dir/.$sid.drain.$$.$RANDOM"
        mv "$f" "$claimed" 2>/dev/null && files+=("$claimed")
        ;;
      *) files+=("$f") ;;
    esac
  done <<< "$leftovers"
  if [ ! -L "$mb" ] && [ -s "$mb" ]; then
    moved="$dir/.$sid.drain.$$.$RANDOM"
    if mv "$mb" "$moved" 2>/dev/null; then
      files+=("$moved")
    fi
  fi
  resttmp="$dir/.$sid.resttmp.$$.$RANDOM"
  for f in ${files[@]+"${files[@]}"}; do
    if [ "$capped" = 1 ]; then
      cat "$f" >> "$resttmp" 2>/dev/null || ok=0
      rm_after+=("$f")
      continue
    fi
    while IFS= read -r raw || [ -n "$raw" ]; do
      [ -n "$raw" ] || continue
      if [ "$count" -ge "$max" ]; then
        capped=1
        { printf '%s\n' "$raw"; cat; } >> "$resttmp" 2>/dev/null || ok=0
        break
      fi
      line=$(printf '%s' "$raw" | jq -r 'select(type=="object") | "[blitz] mailbox \(.kind // "note" | tostring) from \((.from // "unknown") | tostring | .[0:8]): \(.text // "" | tostring)"' 2>/dev/null \
        | tr -d '\r' | tr '\n' ' ' | tr -d '[:cntrl:]' | cut -c1-200 || true)
      if [ -z "$line" ] || printf '%s' "$line" | grep -qiE "$BLITZ_INJECTION_RX"; then
        line='[quarantined: suspicious field; see startup-validate.sh]'
      fi
      printf '%s\n' "$line"
      count=$((count + 1))
    done < "$f" 2>/dev/null || true
    if [ "$capped" = 1 ]; then
      rm_after+=("$f")
    else
      rm -f "$f" 2>/dev/null || true
    fi
  done
  if [ "$capped" = 1 ]; then
    if [ "$ok" = 1 ] && [ -s "$resttmp" ]; then
      rest="$dir/.$sid.rest.$$.$RANDOM"
      if mv "$resttmp" "$rest" 2>/dev/null; then
        for g in ${rm_after[@]+"${rm_after[@]}"}; do rm -f "$g" 2>/dev/null || true; done
        pending=$(grep -c . "$rest" 2>/dev/null || true)
        printf '[blitz] mailbox: %s more pending\n' "${pending:-0}"
      else
        rm -f "$resttmp" 2>/dev/null || true
      fi
    else
      # Could not persist the remainder: keep the source files (recovered after a minute).
      rm -f "$resttmp" 2>/dev/null || true
    fi
  fi
  [ "$count" -gt 0 ] || return 1
  blitz_log_event "hook" "mailbox" "Delivered $count mailbox message(s)" "{\"count\":$count}" 2>/dev/null || true
  return 0
}

# blitz_atomic_write target content
# Write content to target via a temp file + mv (atomic). The temp file comes
# from blitz_mktemp_in, in the target's directory when it allows one.
# Falls back to a direct write when no temp file can be created.
blitz_atomic_write() {
  local target="$1" content="$2"
  local dir tmp
  dir=$(dirname "$target")
  if tmp=$(blitz_mktemp_in "$dir" .blitz-atomic); then
    printf '%s' "$content" > "$tmp" && mv "$tmp" "$target" || { rm -f "$tmp" 2>/dev/null; return 1; }
  else
    printf '%s' "$content" > "$target"
  fi
}

# blitz_mktemp_in dir [prefix]
# Create a temp file inside dir and print its path, so a following mv onto a
# file in that directory is an atomic rename. Uses a full-path template, which
# GNU and BSD mktemp both accept (`mktemp -p DIR` is GNU-only). Falls back to
# the system temp dir (TMPDIR) when dir refuses the file; returns 1 when
# neither location yields one.
blitz_mktemp_in() {
  local dir="${1:-.}" prefix="${2:-.blitz}"
  mktemp "$dir/$prefix.XXXXXX" 2>/dev/null || mktemp 2>/dev/null
}

# blitz_timeout seconds command [args...]
# Run command under `timeout` when the host has one (GNU coreutils), else under
# a bash watchdog that sends TERM to the command once the deadline passes.
# Either way the exit code is the command's own, or 124 when the deadline was
# reached, so a caller never sees 127 for a missing `timeout` (stock macOS
# ships none). As with GNU timeout, 0 seconds means no deadline; an empty or
# non-numeric value means 120. Watchdog limit: it signals the command's
# process only, so a compound command's grandchildren can outlive the deadline
# where GNU timeout would have signalled the whole process group. Its scratch
# files live in a private mktemp -d directory, never under a predictable name.
blitz_timeout() {
  local secs="${1:-120}"; shift
  case "$secs" in ''|*[!0-9]*) secs=120;; esac
  if command -v timeout >/dev/null 2>&1; then
    timeout "$secs" "$@" || return $?
    return 0
  fi
  local dir=""
  if [ "$secs" -gt 0 ]; then
    dir=$(mktemp -d "${TMPDIR:-/tmp}/.blitz-timeout.XXXXXX" 2>/dev/null) || dir=""
  fi
  if [ -z "$dir" ]; then
    # Deadline 0, or no scratch dir for the watchdog: run unbounded rather than
    # fail every command.
    "$@" || return $?
    return 0
  fi
  local pid wd rc=0 marker="$dir/expired" fifo="$dir/fifo"
  "$@" & pid=$!
  if mkfifo "$fifo" 2>/dev/null; then
    # The timer is `read -t` on a fifo nothing writes to, so the watchdog has no
    # child of its own to orphan when the command finishes first and it is
    # ended early (a backgrounded `sleep` survives its parent's TERM).
    (
      exec 3<>"$fifo"
      if read -r -t "$secs" <&3; then exit 0; fi
      : > "$marker"
      kill -TERM "$pid" 2>/dev/null
    ) >/dev/null 2>&1 </dev/null & wd=$!
  else
    ( sleep "$secs"; : > "$marker"; kill -TERM "$pid" 2>/dev/null ) >/dev/null 2>&1 </dev/null & wd=$!
  fi
  wait "$pid" 2>/dev/null || rc=$?
  kill "$wd" 2>/dev/null || true
  wait "$wd" 2>/dev/null || true
  if [ -e "$marker" ]; then rc=124; fi
  rm -rf "$dir" 2>/dev/null || true
  return "$rc"
}

# --- Session records + inbox (E-040 S2; record writer arrives with E-041 S1) ---

# _blitz_sessions_dir
# Print the .cc-sessions/ directory (SESSIONS_DIR override, else <root>/.cc-sessions).
_blitz_sessions_dir() {
  printf '%s\n' "${SESSIONS_DIR:-$(blitz_find_root)/.cc-sessions}"
}

# _blitz_safe_id id
# Return 0 iff id is a safe path component ([A-Za-z0-9_.-]+, no leading dot).
# Guards every helper that turns a stdin-supplied session_id into a path.
_blitz_safe_id() {
  case "${1:-}" in
    ''|.*|*/*) return 1 ;;
    *[!A-Za-z0-9_.-]*) return 1 ;;
  esac
  return 0
}

# blitz_session_record_path sid
# Print the canonical session record path: .cc-sessions/sessions/<sid>.json.
# Prints nothing (returns 1) when sid is unsafe.
blitz_session_record_path() {
  _blitz_safe_id "${1:-}" || return 1
  printf '%s/sessions/%s.json\n' "$(_blitz_sessions_dir)" "$1"
}

# blitz_session_record_find sid
# Print the path of the record that belongs to sid: the canonical path when it
# exists, else the first legacy record `.cc-sessions/<anything>.json` whose
# `.claude_session_id == sid` (skill-written records, sessions.md §2).
# Prints nothing and returns 1 when no record exists.
blitz_session_record_find() {
  local sid="${1:-}" canonical dir f
  canonical=$(blitz_session_record_path "$sid") || return 1
  if [ -f "$canonical" ]; then printf '%s\n' "$canonical"; return 0; fi
  dir=$(_blitz_sessions_dir)
  for f in "$dir"/*.json; do
    [ -f "$f" ] || continue
    if [ "$(jq -r '.claude_session_id // empty' "$f" 2>/dev/null)" = "$sid" ]; then
      printf '%s\n' "$f"; return 0
    fi
  done
  return 1
}

# blitz_session_update sid jq_filter
# Apply jq_filter to the session record (atomic via blitz_atomic_write).
# No-op (returns 0) when the record is missing or unparsable. The filter runs
# with $now bound to the current ISO-8601 UTC timestamp.
blitz_session_update() {
  local sid="${1:-}" filter="${2:-.}" path now updated
  path=$(blitz_session_record_find "$sid") || return 0
  now=$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date +%Y-%m-%dT%H:%M:%SZ)
  updated=$(jq -c --arg now "$now" "$filter" "$path" 2>/dev/null) || return 0
  [ -n "$updated" ] || return 0
  blitz_atomic_write "$path" "$updated" 2>/dev/null || true
  return 0
}

# _blitz_inbox_locked inbox cmd [args...]
# Run cmd while holding an exclusive lock on "<inbox>.lock", so a rewrite
# (read, jq, mv) never races an append from another session: without it a line
# appended between the read and the mv is silently lost. flock when installed;
# else an atomic mkdir of "<inbox>.lock.d" with a bounded retry. Waits ~2s at
# most (a hook must never stall the tool batch); returns 75 without running cmd
# when the lock is not taken in time, otherwise cmd's status.
_blitz_inbox_locked() {
  local inbox="$1"; shift
  if command -v flock >/dev/null 2>&1; then
    # fd 9 on the sibling lock file; the subshell exit releases it on every path.
    ( flock -w 2 9 || exit 75; "$@" ) 9>>"$inbox.lock"
    return $?
  fi
  local lockd="$inbox.lock.d" i=0 rc
  until mkdir "$lockd" 2>/dev/null; do
    i=$((i + 1))
    [ "$i" -ge 20 ] && return 75
    sleep 0.1
  done
  rc=0; "$@" || rc=$?
  rmdir "$lockd" 2>/dev/null || true
  return "$rc"
}

# _blitz_inbox_rewrite_unlocked inbox filter [jq-args...]
# jq the inbox to a same-dir tmp (so mv is an atomic rename), copy the original
# mode onto the tmp (mktemp creates 0600; the inbox is shared and must keep
# 0644), mv only when the content changed. Any failure leaves the inbox as is.
_blitz_inbox_rewrite_unlocked() {
  local inbox="$1" filter="$2" tmp mode; shift 2
  tmp=$(mktemp "$inbox.XXXXXX" 2>/dev/null) || return 1
  if jq -c "$@" "$filter" "$inbox" > "$tmp" 2>/dev/null && ! cmp -s "$inbox" "$tmp"; then
    if ! chmod --reference="$inbox" "$tmp" 2>/dev/null; then
      # BSD chmod has no --reference: read the mode with GNU or BSD stat.
      mode=$(stat -c %a "$inbox" 2>/dev/null || stat -f %Lp "$inbox" 2>/dev/null) && chmod "$mode" "$tmp" 2>/dev/null
    fi
    mv "$tmp" "$inbox" 2>/dev/null && return 0
  fi
  rm -f "$tmp" 2>/dev/null
  return 1
}

# blitz_inbox_rewrite filter [jq-args...]
# Rewrite .cc-sessions/inbox.jsonl line by line through `jq -c [jq-args] filter`
# under the inbox lock. Skips (returns 0) when there is no inbox, the lock is
# busy past ~2s, or jq fails (e.g. a malformed line): a skipped rewrite is
# retried by the next caller, a lost append is not recoverable.
blitz_inbox_rewrite() {
  local inbox
  inbox="$(_blitz_sessions_dir)/inbox.jsonl"
  [ -f "$inbox" ] || return 0
  _blitz_inbox_locked "$inbox" _blitz_inbox_rewrite_unlocked "$inbox" "$@" || true
  return 0
}

# blitz_inbox_append kind text [session]
# Append one pending item to .cc-sessions/inbox.jsonl:
#   {ts,id:"inb-<8hex>",source:"hook",kind,session,text,status:"pending"}
# text is capped at 200 chars and injection-scanned (BLITZ_INJECTION_RX);
# a hit stores a quarantine marker instead (same discipline as session-start.sh).
blitz_inbox_append() {
  local kind="${1:-notification}" text="${2:-}" session="${3:-${SESSION_ID:-}}"
  local dir ts id
  dir=$(_blitz_sessions_dir)
  mkdir -p "$dir" 2>/dev/null || true
  ts=$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date +%Y-%m-%dT%H:%M:%SZ)
  id=$( (od -An -N4 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n') || true )
  [ -n "$id" ] || id=$(printf '%s%s' "$ts" "$$" | md5sum 2>/dev/null | cut -c1-8) || id="00000000"
  text=$(printf '%s' "$text" | tr -d '\r' | tr '\n' ' ' | cut -c1-200)
  if printf '%s' "$text" | grep -qiE "$BLITZ_INJECTION_RX"; then
    text='[quarantined: suspicious field; see startup-validate.sh]'
  fi
  local line
  line=$(jq -nc --arg ts "$ts" --arg id "inb-$id" --arg kind "$kind" \
    --arg session "$session" --arg text "$text" \
    '{ts:$ts,id:$id,source:"hook",kind:$kind,session:$session,text:$text,status:"pending"}' 2>/dev/null) || return 0
  # Lock so the line cannot land inside a concurrent rewrite's read→mv window.
  # Lock busy past ~2s: append anyway; an O_APPEND write of one short line is
  # atomic on its own, and dropping an escalation is worse than the race.
  _blitz_inbox_locked "$dir/inbox.jsonl" _blitz_inbox_append_line "$dir/inbox.jsonl" "$line" \
    || _blitz_inbox_append_line "$dir/inbox.jsonl" "$line" || true
}

# _blitz_inbox_append_line inbox line: one >> append (the locked unit above).
_blitz_inbox_append_line() {
  printf '%s\n' "$2" >> "$1" 2>/dev/null
}

# fail rel message
# Emit a "✗ rel: message" line to stderr and set RC=1 in the caller's scope.
# Used by the frontmatter validators (which initialize RC=0 before validating).
fail() {
  printf '  ✗ %s: %s\n' "$1" "$2" >&2
  RC=1
}
