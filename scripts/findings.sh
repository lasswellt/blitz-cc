#!/usr/bin/env bash
# findings.sh: fingerprinted ledger of audit findings (docs/sweeps/findings.jsonl).
#
# Usage:
#   findings.sh add    --source <name> --rows <file.jsonl>   upsert rows {check,path,snippet,category?,line?,region?,severity?}
#   findings.sh status [--by category|check|status|source] [--json]   counts (default --by status)
#   findings.sh rule   --id F-xxxxxxxx --note "<text>"       status=ruled, ruling=note
#   findings.sh merge  <ours> <base> <theirs>                git merge driver: result written to <ours>
#   findings.sh merge  <a> <b>                               union printed to stdout
#
# Contract:
#   - id = F-<8 hex of sha256(check NUL path NUL whitespace-collapsed snippet NUL occurrence)>; never the line number.
#   - Ledger: ${BLITZ_FINDINGS_FILE:-<repo root>/docs/sweeps/findings.jsonl}; one compact JSON object per line,
#     sorted by id, written atomically.
#   - merge = union by id; the row with the later last_seen wins (ties: the later argument).
#   - BLITZ_TODAY overrides the UTC date stamp (tests).
# Exit: 0 ok · 1 check failed · 2 usage/contract error · 3 not found
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../hooks/scripts/_lib/common.sh
. "$SCRIPT_DIR/../hooks/scripts/_lib/common.sh" || { echo "findings.sh: cannot load hooks/scripts/_lib/common.sh" >&2; exit 2; }

LEDGER="${BLITZ_FINDINGS_FILE:-}"
if [ -z "$LEDGER" ]; then
  ROOT=$(git rev-parse --show-toplevel 2>/dev/null || pwd)
  LEDGER="$ROOT/docs/sweeps/findings.jsonl"
fi
TODAY="${BLITZ_TODAY:-$(date -u +%Y-%m-%d)}"

die() { echo "findings.sh: $*" >&2; exit 2; }
usage() { sed -n '2,15p' "$0"; exit "${1:-2}"; }

sha256() {  # sha256 of stdin, hex only
  if command -v sha256sum >/dev/null 2>&1; then sha256sum | cut -d' ' -f1
  else shasum -a 256 | cut -d' ' -f1; fi
}

# write_rows <file>: stdin = JSONL rows; sorts by id, dedups by id (last wins), writes atomically.
write_rows() {
  local f="$1" out
  out=$(jq -cs 'sort_by(.id) | .[]') || die "refusing to write invalid JSON to $f"
  mkdir -p "$(dirname "$f")"
  if [ -n "$out" ]; then blitz_atomic_write "$f" "$out"$'\n'; else blitz_atomic_write "$f" ""; fi
}

# union_files <file>...: later last_seen wins; stable sort so ties go to the later file.
union_files() {
  jq -cs 'group_by(.id) | map(sort_by(.last_seen // "") | last) | sort_by(.id) | .[]' "$@"
}

cmd_add() {
  local source="" rows="" prep ids
  while [ $# -gt 0 ]; do
    case "$1" in
      --source) source="${2:-}"; shift 2;;
      --rows) rows="${2:-}"; shift 2;;
      -h|--help) usage 0;;
      *) die "add: unknown arg '$1'";;
    esac
  done
  [ -n "$source" ] || die "add: --source required"
  [ -f "$rows" ] || { echo "findings.sh: rows file not found: $rows" >&2; exit 3; }
  tmp=$(mktemp -d)
  trap 'rm -rf "${tmp:-}"' EXIT
  prep="$tmp/prep.jsonl"; ids="$tmp/ids.jsonl"
  # Normalize snippet and number duplicates per (check,path,normalized snippet) in input order.
  jq -c 'select(type=="object")
         | if ((.check|type)=="string" and (.path|type)=="string" and (.snippet|type)=="string") then . else error("row needs string check, path, snippet") end
         | . + {norm: (.snippet | gsub("\\s+"; " ") | sub("^ "; "") | sub(" $"; ""))}' "$rows" \
    | jq -cs 'reduce .[] as $r ({c:{},o:[]};
                ($r.check + "\u0001" + $r.path + "\u0001" + $r.norm) as $k
                | (.c[$k] // 0) as $n
                | .c[$k] = $n + 1
                | .o += [$r + {occ: $n}]) | .o[]' > "$prep" 2>"$tmp/err" \
    || die "add: bad input rows ($(head -n1 "$tmp/err"))"
  : > "$ids"
  local check path norm occ hex
  while IFS=$'\t' read -r check path norm occ; do
    hex=$(printf '%s\0%s\0%s\0%s' "$check" "$path" "$norm" "$occ" | sha256 | cut -c1-8)
    jq -n --arg id "F-$hex" '$id' >> "$ids"
  done < <(jq -r '[.check,.path,.norm,.occ] | @tsv' "$prep")
  local old="$tmp/old.jsonl"
  if [ -f "$LEDGER" ]; then cp "$LEDGER" "$old"; else : > "$old"; fi
  jq -cn --slurpfile r "$prep" --slurpfile i "$ids" --slurpfile o "$old" \
         --arg src "$source" --arg today "$TODAY" '
    ($o | map({(.id): .}) | add // {}) as $m
    | reduce range(0; $r|length) as $n ($m;
        ($r[$n]) as $x | ($i[$n]) as $id
        | if has($id) then
            .[$id] |= (.last_seen = $today | .line = ($x.line // .line))
          else
            .[$id] = {id: $id, check: $x.check, category: ($x.category // null), path: $x.path,
                      line: ($x.line // null), region: ($x.region // null), snippet: $x.snippet,
                      severity: ($x.severity // null), source: $src, status: "open", reconcile: "new",
                      first_seen: $today, last_seen: $today, ruling: null}
          end)
    | .[]' | write_rows "$LEDGER"
}

cmd_status() {
  local by="status" json=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --by) by="${2:-}"; shift 2;;
      --json) json=1; shift;;
      -h|--help) usage 0;;
      *) die "status: unknown arg '$1'";;
    esac
  done
  case "$by" in category|check|status|source) ;; *) die "status: --by must be category|check|status|source";; esac
  local src=/dev/null
  [ -f "$LEDGER" ] && src="$LEDGER"
  if [ "$json" -eq 1 ]; then
    jq -cs --arg by "$by" 'group_by(.[$by] // "none") | map({key: (.[0][$by] // "none"), value: length}) | from_entries' "$src"
  else
    jq -rs --arg by "$by" 'group_by(.[$by] // "none") | .[] | "\(.[0][$by] // "none")\t\(length)"' "$src"
  fi
}

cmd_rule() {
  local id="" note="" have_note=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --id) id="${2:-}"; shift 2;;
      --note) note="${2:-}"; have_note=1; shift 2;;
      -h|--help) usage 0;;
      *) die "rule: unknown arg '$1'";;
    esac
  done
  [ -n "$id" ] && [ "$have_note" -eq 1 ] || die "rule: --id and --note required"
  [ -f "$LEDGER" ] && jq -e --arg id "$id" 'select(.id==$id)' "$LEDGER" >/dev/null 2>&1 \
    || { echo "findings.sh: no finding $id" >&2; exit 3; }
  jq -c --arg id "$id" --arg note "$note" 'if .id==$id then .status="ruled" | .ruling=$note else . end' "$LEDGER" | write_rows "$LEDGER"
}

cmd_merge() {
  case $# in
    3) [ -f "$1" ] && [ -f "$3" ] || { echo "findings.sh: merge input not found" >&2; exit 3; }
       local out
       out=$(union_files "$1" "$3")
       if [ -n "$out" ]; then blitz_atomic_write "$1" "$out"$'\n'; else blitz_atomic_write "$1" ""; fi;;
    2) [ -f "$1" ] && [ -f "$2" ] || { echo "findings.sh: merge input not found" >&2; exit 3; }
       union_files "$1" "$2";;
    *) usage 2;;
  esac
}

# Extension points: add `reconcile` and `import` cases below.
[ $# -ge 1 ] || usage 2
sub="$1"; shift
case "$sub" in
  add) cmd_add "$@";;
  status) cmd_status "$@";;
  rule) cmd_rule "$@";;
  merge) cmd_merge "$@";;
  -h|--help|help) usage 0;;
  *) usage 2;;
esac
