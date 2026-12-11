#!/usr/bin/env bash
# goals.sh: the only writer of docs/plans/goals.jsonl, the queue of goals that
# `next --loop` turns into research, a reviewed plan, and then build/check ticks
# (loop.reference.md §Goals). One JSON object per line:
#
#   {id:"G-001", text, status, research_doc, slug, ticks, max_ticks, reason, created, updated}
#   status: pending → researched → active → done, or escalated (a human must rule)
#
# Usage:
#   goals.sh add "<goal text>" [--max-ticks N]   queue a goal (status pending, max_ticks 60); prints its id
#   goals.sh list [--status <s>] [--json]       one line per goal (or the raw JSON lines)
#   goals.sh get  <id>                          the goal's JSON
#   goals.sh next                               the first goal not done/escalated, as JSON; empty if none
#   goals.sh set  <id> key=value ...            keys: status research_doc slug reason
#   goals.sh tick <id>                          ticks += 1 (every next --loop tick spent on the goal:
#                                               research, plan, and its plan's build/check/learn rows)
#
# Contract:
#   - text is one line, 1-500 chars, and refused when it matches BLITZ_INJECTION_RX:
#     a queued goal becomes a research topic and a plan, so it is persistent state (TB-2).
#   - research_doc is a docs/research/*.md path; slug is kebab-case; reason is <=200 chars.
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
ISO() { date -u +%Y-%m-%dT%H:%M:%SZ; }
die() { echo "goals.sh: $*" >&2; exit 2; }
usage() { sed -n '2,24p' "$0"; exit 2; }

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
  local text="" max=60
  while [ $# -gt 0 ]; do
    case "$1" in
      --max-ticks) max="${2:-}"; shift 2;;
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
  else all | jq -r --arg s "$st" 'select($s == "" or .status == $s) | "\(.id)  \(.status)  ticks \(.ticks)/\(.max_ticks)  \(.slug // "-")  \(.text[0:80])"'; fi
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
  next) cmd_next;;
  set)  [ $# -ge 2 ] || usage; cmd_set "$@";;
  tick) [ $# -eq 1 ] || usage; cmd_tick "$1";;
  -h|--help) usage;;
  *) usage;;
esac
