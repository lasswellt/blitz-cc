#!/usr/bin/env bash
# goals.sh: the only writer of docs/plans/goals.jsonl, the queue of goals that
# `next --loop` turns into research, a reviewed plan, and then build/check ticks
# (loop.reference.md §Goals). One JSON object per line:
#
#   {id:"G-001", text, status, research_doc, slug, ticks, max_ticks, reason, created, updated,
#    risk?, acceptance?, assumptions?, fast?, fast_paths?}
#   status: pending → researched → active → done, or escalated (a human must rule);
#   a fast-path goal goes pending → active (its plan step runs without a research doc)
#   risk/acceptance/assumptions are the intake record `research` writes with `intake`; a goal
#   without them (queued, or written before they existed) reads as risk null and empty lists.
#   fast/fast_paths: the research fast path (loop.reference.md §Goals), set by --fast.
#
# Usage:
#   goals.sh add "<goal text>" [--max-ticks N] [intake flags]
#                                               queue a goal (status pending, max_ticks 60); prints its id.
#                                               Intake flags as for `intake`, validated before the write.
#   goals.sh list [--status <s>] [--json]       one line per goal (or the raw JSON lines)
#   goals.sh get  <id>                          the goal's JSON
#   goals.sh show <id>                          the goal as readable lines, intake fields included
#   goals.sh next                               the first goal not done/escalated, as JSON; empty if none
#   goals.sh set  <id> key=value ...            keys: status research_doc slug reason
#   goals.sh tick <id>                          ticks += 1 (every next --loop tick spent on the goal:
#                                               research, plan, and its plan's build/check/learn rows)
#   goals.sh intake <id> [--risk fast|standard|deep] [--accept "<criterion>"]... [--assume "<text>"]...
#                   [--fast | --no-fast]        record the intake: a risk hint, observable acceptance
#                                               criteria, assumptions. A field named replaces the stored one.
#   goals.sh fastpath <id>                      prints {id, fast_path: bool, reason}: whether the goal's
#                                               next step may skip research. Read-only.
#
# Contract:
#   - text is one line, 1-500 chars, and refused when it matches BLITZ_INJECTION_RX:
#     a queued goal becomes a research topic and a plan, so it is persistent state (TB-2).
#   - research_doc is a docs/research/*.md path; slug is kebab-case; reason is <=200 chars.
#   - intake: every --accept/--assume item is one line, 1-200 chars, injection-scanned like text;
#     at most 20 of each; risk is a hint: plan writes the higher of it and `tasks.sh risk`.
#     Refused on a done goal. --risk standard or deep clears the fast flag.
#   - --fast records fast_paths (the existing files the goal text names) and is refused, with
#     nothing written, unless the fast path holds: status pending, risk null or fast, at least one
#     acceptance criterion, 1-3 named files that exist, and `tasks.sh risk --paths` on them is fast.
#     fastpath re-checks all of it plus the flag, so a file that grew importers or vanished since
#     intake sends the goal back to research.
#   - status=active needs a slug; status=researched needs a research_doc.
#   - Writes are atomic (tmp + mv). tasks-guard.sh denies every other writer.
# Exit: 0 ok · 2 usage/contract error · 3 not found
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../hooks/scripts/_lib/common.sh
. "$SCRIPT_DIR/../hooks/scripts/_lib/common.sh" || { echo "goals.sh: cannot load hooks/scripts/_lib/common.sh" >&2; exit 2; }

PLANS_DIR="${BLITZ_PLANS_DIR:-}"
if [ -z "$PLANS_DIR" ]; then
  ROOT=$(git rev-parse --show-toplevel 2>/dev/null || pwd)
  PLANS_DIR="$ROOT/docs/plans"
fi
F="$PLANS_DIR/goals.jsonl"
REPO_ROOT=$(git rev-parse --show-toplevel 2>/dev/null || pwd)
ISO() { date -u +%Y-%m-%dT%H:%M:%SZ; }
die() { echo "goals.sh: $*" >&2; exit 2; }
usage() { sed -n '2,/^# Exit:/p' "$0"; exit 2; }

all() { [ -f "$F" ] && jq -c . "$F" 2>/dev/null || true; }   # every goal, compact, one per line
write_all() {  # write_all <jsonl>: validate every line, then tmp + mv
  local body="$1" tmp
  if [ -n "$body" ]; then printf '%s\n' "$body" | jq -e -s 'all(.[]; type == "object" and (.id | test("^G-[0-9]{3,}$")))' >/dev/null \
    || die "refusing to write invalid goals to $F"; fi
  mkdir -p "$PLANS_DIR"
  tmp=$(blitz_mktemp_in "$PLANS_DIR" .goals) || die "cannot create a temp file beside $F"
  if [ -n "$body" ]; then printf '%s\n' "$body" > "$tmp"; else : > "$tmp"; fi
  mv "$tmp" "$F"
}
require() {  # require <id>: the goal exists
  echo "$1" | grep -qE '^G-[0-9]{3,}$' || die "id '$1' must look like G-001"
  all | jq -e --arg id "$1" 'select(.id == $id)' >/dev/null 2>&1 || { echo "goals.sh: no goal $1" >&2; exit 3; }
}
untrusted_ok() {  # untrusted_ok <label> <text> <max>
  case "$2" in *$'\n'*|*$'\r'*) die "$1 must be one line";; esac
  [ "${#2}" -le "$3" ] || die "$1 is over $3 chars"
  if printf '%s' "$2" | grep -qiE "$BLITZ_INJECTION_RX"; then die "$1 matches the injection pattern; refusing to queue it"; fi
}

cmd_add() {
  local text="" max=60 intake=()
  while [ $# -gt 0 ]; do
    case "$1" in
      --max-ticks) max="${2:-}"; shift 2;;
      --risk|--accept|--assume) [ $# -ge 2 ] || die "$1 needs a value"; intake+=("$1" "$2"); shift 2;;
      --fast|--no-fast) intake+=("$1"); shift;;
      -*) die "unknown flag $1";;
      *) [ -z "$text" ] || die "add takes one goal text (quote it)"; text="$1"; shift;;
    esac
  done
  [ -n "$text" ] || die "add needs the goal text"
  case "$max" in ''|*[!0-9]*|0) die "--max-ticks must be a positive number";; esac
  untrusted_ok "goal text" "$text" 500
  local n; n=$(all | jq -rs '[.[].id | ltrimstr("G-") | tonumber] | max // 0')
  local id; id=$(printf 'G-%03d' $((n + 1)))
  local line; line=$(jq -nc --arg id "$id" --arg t "$text" --argjson m "$max" --arg now "$(ISO)" \
    '{id:$id, text:$t, status:"pending", research_doc:null, slug:null, ticks:0, max_ticks:$m, reason:null, created:$now, updated:$now}')
  if [ "${#intake[@]}" -gt 0 ]; then line=$(apply_intake "$line" "${intake[@]}") || exit 2; fi
  local body; body=$( { all; printf '%s\n' "$line"; } | sed '/^$/d')
  write_all "$body"
  echo "$id"
}

cmd_list() {
  local st="" json=0
  while [ $# -gt 0 ]; do
    case "$1" in --status) st="${2:-}"; shift 2;; --json) json=1; shift;; *) die "unknown flag $1";; esac
  done
  if [ "$json" -eq 1 ]; then all | jq -c --arg s "$st" 'select($s == "" or .status == $s)'
  else all | jq -r --arg s "$st" 'select($s == "" or .status == $s)
    | "\(.id)  \(.status)  ticks \(.ticks)/\(.max_ticks)  risk \(.risk // "-")  acc \((.acceptance // []) | length)  \(.slug // "-")  \(.text[0:80])"'; fi
}

cmd_show() {
  require "$1"
  all | jq -r --arg id "$1" 'select(.id == $id)
    | def items(f): if (f // []) | length == 0 then "  (none)" else (f | map("  - " + .) | join("\n")) end;
      "\(.id)  \(.status)  ticks \(.ticks)/\(.max_ticks)",
      "text: \(.text)",
      "slug: \(.slug // "-")  research_doc: \(.research_doc // "-")",
      "risk: \(.risk // "-")  fast: \(if .fast == true then (.fast_paths // [] | join(", ")) else "-" end)",
      "acceptance:", items(.acceptance),
      "assumptions:", items(.assumptions),
      "reason: \(.reason // "-")"'
}

named_paths() {  # named_paths <text>: existing repo files the goal text names, one per line, unique
  local tok
  for tok in $(printf '%s' "$1" | tr -c 'A-Za-z0-9._/-' ' '); do
    tok="${tok%.}"
    printf '%s' "$tok" | grep -Eq '^[A-Za-z0-9_][A-Za-z0-9._/-]*$' || continue
    case "$tok" in */*|*.*) ;; *) continue;; esac
    case "/$tok/" in */../*) continue;; esac
    [ -f "$REPO_ROOT/$tok" ] && printf '%s\n' "$tok"
  done | sort -u
}

fast_verdict() {  # fast_verdict <goal-json>: prints {ok, reason}; ignores the fast flag itself
  local g="$1" why p paths=() risk
  why=$(jq -r 'if .status != "pending" then "status is \(.status), not pending"
    elif (.risk // "fast") != "fast" then "intake risk is \(.risk)"
    elif ((.acceptance // []) | length) == 0 then "no acceptance criterion recorded"
    elif ((.fast_paths // []) | length) == 0 then "the goal text names no existing file"
    elif (.fast_paths | length) > 3 then "the goal text names \(.fast_paths | length) files (fast allows 3)"
    else "" end' <<<"$g")
  if [ -z "$why" ]; then
    while IFS= read -r p; do
      [ -n "$p" ] || continue
      printf '%s' "$p" | grep -Eq '^[A-Za-z0-9_][A-Za-z0-9._/-]*$' || { why="fast_paths holds an unsafe path"; break; }
      case "/$p/" in */../*) why="fast_paths holds an unsafe path"; break;; esac
      [ -f "$REPO_ROOT/$p" ] || { why="$p no longer exists"; break; }
      paths+=("$p")
    done < <(jq -r '.fast_paths[]' <<<"$g")
  fi
  if [ -z "$why" ]; then
    risk=$(cd "$REPO_ROOT" && bash "$SCRIPT_DIR/tasks.sh" risk --paths "${paths[@]}" 2>/dev/null | jq -r '.risk // empty' 2>/dev/null) || risk=""
    [ "$risk" = "fast" ] || why="tasks.sh risk on the named files is ${risk:-unknown}"
  fi
  if [ -n "$why" ]; then jq -nc --arg r "$why" '{ok:false, reason:$r}'
  else jq -nc --argjson g "$g" '{ok:true, reason:"\($g.acceptance | length) acceptance, files \($g.fast_paths | join(", ")), tasks.sh risk fast"}'; fi
}

apply_intake() {  # apply_intake <goal-json> <intake flags...>: prints the updated record, or dies
  local g="$1"; shift
  [ $# -gt 0 ] || die "intake needs --risk, --accept, --assume, --fast or --no-fast"
  local risk="" acc='[]' asm='[]' set_acc=0 set_asm=0 fast="" item
  while [ $# -gt 0 ]; do
    case "$1" in
      --risk) [ $# -ge 2 ] || die "--risk needs a value"; risk="$2"; shift 2
        case "$risk" in fast|standard|deep) ;; *) die "risk '$risk' must be fast|standard|deep";; esac;;
      --accept|--assume)
        [ $# -ge 2 ] || die "$1 needs a value"; item="$2"
        [ -n "$item" ] || die "$1 item is empty"
        if [ "$1" = "--accept" ]; then
          untrusted_ok "acceptance item" "$item" 200
          acc=$(jq -c --arg x "$item" '. + [$x]' <<<"$acc"); set_acc=1
        else
          untrusted_ok "assumption" "$item" 200
          asm=$(jq -c --arg x "$item" '. + [$x]' <<<"$asm"); set_asm=1
        fi
        shift 2;;
      --fast) fast=1; shift;;
      --no-fast) fast=0; shift;;
      *) die "unknown intake flag $1 (--risk --accept --assume --fast --no-fast)";;
    esac
  done
  [ "$(jq length <<<"$acc")" -le 20 ] || die "at most 20 acceptance items"
  [ "$(jq length <<<"$asm")" -le 20 ] || die "at most 20 assumptions"
  local paths='[]'
  if [ "$fast" = 1 ]; then paths=$(named_paths "$(jq -r .text <<<"$g")" | jq -Rsc 'split("\n") | map(select(length > 0))'); fi
  g=$(jq -c --arg risk "$risk" --argjson acc "$acc" --argjson asm "$asm" --argjson sa "$set_acc" --argjson ss "$set_asm" \
      --arg fast "$fast" --argjson paths "$paths" --arg now "$(ISO)" '
      (if $risk != "" then .risk = $risk else . end)
      | (if $sa == 1 then .acceptance = $acc else . end)
      | (if $ss == 1 then .assumptions = $asm else . end)
      | (if $fast == "1" then .fast = true | .fast_paths = $paths
         elif $fast == "0" or ($risk | IN("standard","deep")) then (if has("fast") then .fast = false else . end)
         else . end)
      | .updated = $now' <<<"$g")
  if [ "$fast" = 1 ]; then
    local v; v=$(fast_verdict "$g")
    jq -e .ok <<<"$v" >/dev/null || die "--fast refused: $(jq -r .reason <<<"$v")"
  fi
  printf '%s\n' "$g"
}

cmd_intake() {
  local id="$1"; shift; require "$id"
  local g; g=$(all | jq -c --arg id "$id" 'select(.id == $id)')
  jq -e '.status != "done"' <<<"$g" >/dev/null || die "$id is done; its intake is closed"
  g=$(apply_intake "$g" "$@") || exit 2
  local body; body=$(all | jq -c --arg id "$id" --argjson g "$g" 'if .id == $id then $g else . end')
  write_all "$body"
  all | jq -r --arg id "$id" 'select(.id == $id) | "\(.id) intake: risk \(.risk // "-"), \((.acceptance // []) | length) acceptance, \((.assumptions // []) | length) assumptions\(if .fast == true then ", fast path" else "" end)"'
}

cmd_fastpath() {
  require "$1"
  local g v; g=$(all | jq -c --arg id "$1" 'select(.id == $id)')
  if jq -e '.fast == true' <<<"$g" >/dev/null; then v=$(fast_verdict "$g")
  else v='{"ok":false,"reason":"not flagged --fast"}'; fi
  jq -c --arg id "$1" '{id:$id, fast_path:.ok, reason:.reason}' <<<"$v"
}

cmd_get() { require "$1"; all | jq -c --arg id "$1" 'select(.id == $id)'; }

cmd_next() { all | jq -c 'select(.status | IN("pending","researched","active"))' | head -1; }

update() {  # update <id> <jq filter using $v>, <value>
  local id="$1" filter="$2" v="$3"
  local body; body=$(all | jq -c --arg id "$id" --arg v "$v" --arg now "$(ISO)" "if .id == \$id then ($filter) | .updated = \$now else . end")
  write_all "$body"
}

cmd_set() {
  local id="$1"; shift; require "$id"
  [ $# -gt 0 ] || die "set needs key=value"
  local kv key val
  for kv in "$@"; do
    key="${kv%%=*}"; val="${kv#*=}"
    [ "$key" != "$kv" ] || die "'$kv' is not key=value"
    case "$key" in
      status)
        case "$val" in pending|researched|active|done|escalated) ;; *) die "status '$val' must be pending|researched|active|done|escalated";; esac
        if [ "$val" = "researched" ]; then
          all | jq -e --arg id "$id" 'select(.id == $id) | .research_doc != null' >/dev/null || die "status=researched needs research_doc set first"
        fi
        if [ "$val" = "active" ]; then
          all | jq -e --arg id "$id" 'select(.id == $id) | .slug != null' >/dev/null || die "status=active needs slug set first"
        fi
        update "$id" '.status = $v' "$val";;
      research_doc)
        echo "$val" | grep -qE '^docs/research/[A-Za-z0-9._-]+\.md$' || die "research_doc must be docs/research/<name>.md"
        update "$id" '.research_doc = $v' "$val";;
      slug)
        echo "$val" | grep -qE '^[a-z0-9]+(-[a-z0-9]+)*$' || die "slug '$val' must be kebab-case"
        update "$id" '.slug = $v' "$val";;
      reason)
        untrusted_ok "reason" "$val" 200
        update "$id" '.reason = (if $v == "" then null else $v end)' "$val";;
      *) die "unknown key '$key' (status research_doc slug reason)";;
    esac
  done
  echo "updated $id"
}

cmd_tick() {
  require "$1"
  update "$1" '.ticks += 1' ""
  all | jq -r --arg id "$1" 'select(.id == $id) | "\(.id) ticks \(.ticks)/\(.max_ticks)"'
}

[ $# -ge 1 ] || usage
sub="$1"; shift
case "$sub" in
  add)  cmd_add "$@";;
  list) cmd_list "$@";;
  get)  [ $# -eq 1 ] || usage; cmd_get "$1";;
  show) [ $# -eq 1 ] || usage; cmd_show "$1";;
  intake) [ $# -ge 1 ] || usage; cmd_intake "$@";;
  fastpath) [ $# -eq 1 ] || usage; cmd_fastpath "$1";;
  next) cmd_next;;
  set)  [ $# -ge 2 ] || usage; cmd_set "$@";;
  tick) [ $# -eq 1 ] || usage; cmd_tick "$1";;
  -h|--help) usage;;
  *) usage;;
esac
