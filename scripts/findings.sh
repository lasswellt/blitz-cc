#!/usr/bin/env bash
# findings.sh: fingerprinted ledger of audit findings (docs/sweeps/findings.jsonl).
#
# Usage:
#   findings.sh add    --source <name> --rows <file.jsonl>   upsert rows {check,path,snippet,category?,line?,region?,severity?}
#   findings.sh status [--by category|check|status|source] [--json]   counts (default --by status)
#   findings.sh rule   --id F-xxxxxxxx --note "<text>"       status=ruled, ruling=note
#   findings.sh reconcile --source <S> --seen <hits.jsonl>   open+absent->fixed, fixed+present->regression, unseen->new, open+present->recurring; ruled never flips
#   findings.sh import --format generic|drift-inventory|audit-findings [--source <S>] <file>   convert then upsert like add (drift-inventory/audit-findings skip sanctioned/duplicate rows)
#   findings.sh merge  <ours> <base> <theirs>                git merge driver: result written to <ours>
#   findings.sh merge  <a> <b>                               union printed to stdout
#
# Contract:
#   - id = F-<8 hex of sha256(check NUL path NUL whitespace-collapsed snippet NUL occurrence)>; never the line number.
#   - Ledger: ${BLITZ_FINDINGS_FILE:-<repo root>/docs/sweeps/findings.jsonl}; one compact JSON object per line,
#     sorted by id, written atomically.
#   - merge = union by id; a ruled row wins over non-ruled (ruling kept), else the later last_seen wins (ties: the later
#     argument); first_seen = min, last_seen = max of both sides.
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
usage() { sed -n '2,17p' "$0"; exit "${1:-2}"; }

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

# union_files <file>...: a ruled row beats an open one (ruling kept); else later last_seen wins (ties: later file).
# first_seen = min, last_seen = max across sides.
union_files() {
  jq -cs 'group_by(.id)
    | map(sort_by(.last_seen // "") as $s
        | ($s | last) as $w
        | ([$s[] | select(.status == "ruled")] | last) as $r
        | ($r // $w)
          + (([$s[].first_seen // empty] | min) as $f | if $f != null then {first_seen: $f} else {} end)
          + (([$s[].last_seen // empty] | max) as $l | if $l != null then {last_seen: $l} else {} end))
    | sort_by(.id) | .[]' "$@"
}

# New-row constructor shared by add and reconcile (jq source). origin_* are kept when an importer sets them.
JQ_NEWROW='def newrow($x; $id; $src; $today):
  {id: $id, check: $x.check, category: ($x.category // null), path: $x.path,
   line: ($x.line // null), region: ($x.region // null), snippet: $x.snippet,
   severity: ($x.severity // null), source: $src, status: "open", reconcile: "new",
   first_seen: $today, last_seen: $today, ruling: null}
  + (if $x.origin_id then {origin_id: $x.origin_id, origin_status: ($x.origin_status // null)} else {} end)
  # An imported finding its source already recorded as fixed starts fixed, not open.
  + (if ($x.origin_status // "") == "Fixed" then {status: "fixed", reconcile: "fixed"} else {} end);'

# compute_ids <rows.jsonl> <prep.jsonl> <ids.jsonl> <errfile>: validates rows, numbers duplicates per
# (check,path,normalized snippet) in input order, writes one id per prep row.
compute_ids() {
  local rows="$1" prep="$2" ids="$3" err="$4"
  jq -c 'select(type=="object")
         | if ((.check|type)=="string" and (.path|type)=="string" and (.snippet|type)=="string") then . else error("row needs string check, path, snippet") end
         | . + {norm: (.snippet | gsub("\\s+"; " ") | sub("^ "; "") | sub(" $"; ""))}' "$rows" \
    | jq -cs 'reduce .[] as $r ({c:{},o:[]};
                ($r.check + "\u0001" + $r.path + "\u0001" + $r.norm) as $k
                | (.c[$k] // 0) as $n
                | .c[$k] = $n + 1
                | .o += [$r + {occ: $n}]) | .o[]' > "$prep" 2>"$err" \
    || die "bad input rows ($(head -n1 "$err"))"
  if [ -z "${BLITZ_FINDINGS_NO_PERL:-}" ] && command -v perl >/dev/null 2>&1 && perl -MDigest::SHA=sha256_hex -e1 2>/dev/null; then
    # one jq + one perl process; hash input stays check NUL path NUL norm NUL occ
    jq -j '[.check,.path,.norm,(.occ|tostring)] | map(. + "\u0000") | join("")' "$prep" \
      | perl -MDigest::SHA=sha256_hex -e '
          $/ = "\0";
          while (defined(my $c = <STDIN>)) {
            my @f = ($c); for (1..3) { my $x = <STDIN>; $x = "" unless defined $x; push @f, $x }
            chomp @f;
            print "\"F-", substr(sha256_hex(join("\0", @f)), 0, 8), "\"\n";
          }' > "$ids"
  else
    # fallback: one jq per row emits the raw bytes (no TSV escaping), same bytes as the perl path
    local hex line
    : > "$ids"
    while IFS= read -r line; do
      hex=$(printf '%s' "$line" | jq -j '.check, "\u0000", .path, "\u0000", .norm, "\u0000", (.occ|tostring)' | sha256 | cut -c1-8)
      printf '"F-%s"\n' "$hex" >> "$ids"
    done < <(jq -c '.' "$prep")
  fi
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
  trap 'rm -rf "${tmp:-}" "${cvt:-}"' EXIT
  prep="$tmp/prep.jsonl"; ids="$tmp/ids.jsonl"
  compute_ids "$rows" "$prep" "$ids" "$tmp/err"
  local old="$tmp/old.jsonl"
  if [ -f "$LEDGER" ]; then cp "$LEDGER" "$old"; else : > "$old"; fi
  jq -cn --slurpfile r "$prep" --slurpfile i "$ids" --slurpfile o "$old" \
         --arg src "$source" --arg today "$TODAY" "$JQ_NEWROW"'
    ($o | map({(.id): .}) | add // {}) as $m
    | reduce range(0; $r|length) as $n ($m;
        ($r[$n]) as $x | ($i[$n]) as $id
        | if has($id) then
            .[$id] |= (.last_seen = $today | .line = ($x.line // .line))
          else
            .[$id] = newrow($x; $id; $src; $today)
          end)
    | .[]' | write_rows "$LEDGER"
}

# reconcile: compare a fresh scan (--seen) with the ledger rows of one source.
cmd_reconcile() {
  local source="" seen=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --source) source="${2:-}"; shift 2;;
      --seen) seen="${2:-}"; shift 2;;
      -h|--help) usage 0;;
      *) die "reconcile: unknown arg '$1'";;
    esac
  done
  [ -n "$source" ] || die "reconcile: --source required"
  [ -f "$seen" ] || { echo "findings.sh: seen file not found: $seen" >&2; exit 3; }
  tmp=$(mktemp -d)
  trap 'rm -rf "${tmp:-}" "${cvt:-}"' EXIT
  compute_ids "$seen" "$tmp/prep.jsonl" "$tmp/ids.jsonl" "$tmp/err"
  local old="$tmp/old.jsonl"
  if [ -f "$LEDGER" ]; then cp "$LEDGER" "$old"; else : > "$old"; fi
  jq -cn --slurpfile r "$tmp/prep.jsonl" --slurpfile i "$tmp/ids.jsonl" --slurpfile o "$old" \
         --arg src "$source" --arg today "$TODAY" "$JQ_NEWROW"'
    ($o | map({(.id): .}) | add // {}) as $m
    | ([range(0; $r|length)] | map({key: $i[.], value: $r[.]}) | from_entries) as $h
    | reduce ($m | keys[]) as $id ({rows: $m, c: {new: 0, recurring: 0, regression: 0, fixed: 0}};
        $m[$id] as $row
        | if $row.source != $src then .
          elif ($h | has($id)) then
            if $row.status == "open" then
              .rows[$id] |= (.reconcile = "recurring" | .last_seen = $today | .line = ($h[$id].line // .line)) | .c.recurring += 1
            elif $row.status == "fixed" then
              .rows[$id] |= (.status = "open" | .reconcile = "regression" | .last_seen = $today | .line = ($h[$id].line // .line)) | .c.regression += 1
            else
              .rows[$id] |= (.last_seen = $today | .line = ($h[$id].line // .line))
            end
          elif $row.status == "open" then
            .rows[$id] |= (.status = "fixed" | .reconcile = "fixed") | .c.fixed += 1
          else . end)
    | reduce ($h | keys[]) as $id (.;
        if ($m | has($id)) then . else .rows[$id] = newrow($h[$id]; $id; $src; $today) | .c.new += 1 end)
    | {rows: [.rows[]], c: .c}' > "$tmp/out.json"
  jq -c '.rows[]' "$tmp/out.json" | write_rows "$LEDGER"
  jq -r --arg s "$source" '"reconcile \($s): new=\(.c.new) recurring=\(.c.recurring) regression=\(.c.regression) fixed=\(.c.fixed)"' "$tmp/out.json"
}

# import: convert a foreign format to generic rows, then upsert like `add`.
cmd_import() {
  local format="" source="" file=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --format) format="${2:-}"; shift 2;;
      --source) source="${2:-}"; shift 2;;
      -h|--help) usage 0;;
      -*) die "import: unknown arg '$1'";;
      *) file="$1"; shift;;
    esac
  done
  local filter
  case "$format" in
    generic) filter='.'; : "${source:=import}";;
    drift-inventory)
      : "${source:=drift-inventory}"
      filter='.[] | select((.category | test("-sanctioned$|-fine$")
                 or . == "hex-email-inline" or . == "hex-brand-asset" or . == "hex-data-uri"
                 or . == "hex-not-colour" or . == "terminology-other-sense") | not)
              | {check: ("drift:" + .category), category, path: .file, line, snippet, severity: "low", region: null}';;
    audit-findings)
      : "${source:=audit}"
      filter='select((.status // "") != "Duplicate" and (.status // "") != "Refuted")
              | {check: ("audit:" + .category), category: .pillar, path: .file,
                 line: (try (.lines | tostring | capture("^(?<n>[0-9]+)").n | tonumber) catch null),
                 snippet: .title, severity: ((.severity // "") | ascii_downcase),
                 origin_id: .id, origin_status: (.status // null)}';;
    *) die "import: --format must be generic|drift-inventory|audit-findings";;
  esac
  [ -n "$file" ] || die "import: input file required"
  [ -f "$file" ] || { echo "findings.sh: input file not found: $file" >&2; exit 3; }
  cvt=$(mktemp -d)
  trap 'rm -rf "${tmp:-}" "${cvt:-}"' EXIT
  jq -c "$filter" "$file" > "$cvt/rows.jsonl" || die "import: cannot parse $file as $format"
  cmd_add --source "$source" --rows "$cvt/rows.jsonl"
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

[ $# -ge 1 ] || usage 2
sub="$1"; shift
case "$sub" in
  add) cmd_add "$@";;
  status) cmd_status "$@";;
  reconcile) cmd_reconcile "$@";;
  import) cmd_import "$@";;
  rule) cmd_rule "$@";;
  merge) cmd_merge "$@";;
  -h|--help|help) usage 0;;
  *) usage 2;;
esac
