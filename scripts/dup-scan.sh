#!/usr/bin/env bash
# dup-scan.sh: duplication a change introduces, for registry row det-21.
#
# Runs jscpd (MIT, token-based, any language it tokenizes; from PATH or the project's
# node_modules/.bin, never downloaded) over the repository and
# counts the clone pairs where at least one side overlaps a line added since <base>.
# Existing duplication in untouched code is debt and is not counted, so the check
# blocks net-new copies without widening a change's scope (research 2026-12-12 §4).
#
# Usage: dup-scan.sh [--base <ref>] [--json] [--min-tokens N]
#   --base        diff base (default $BLITZ_BASE, else origin/main); the work tree and
#                 untracked files count as added
#   --json        print {count, base, clones:[{a, a_lines, b, b_lines, tokens}]} (≤20 clones)
#   --min-tokens  jscpd threshold (default $BLITZ_DUP_MIN_TOKENS, else 50)
# A clone whose added side carries `blitz:dup-allowed: <reason>` within its lines, or on
# one of the two lines above them, is not counted.
#
# stdout: the count (the verdict, compared against the ratchet), or the JSON.
# Exit: 0 scanned · 2 usage, git or jscpd error · 3 jscpd unavailable (skipped, never a pass)
set -euo pipefail

base="${BLITZ_BASE:-origin/main}"; json=0; min_tokens="${BLITZ_DUP_MIN_TOKENS:-50}"
while [ $# -gt 0 ]; do
  case "$1" in
    --base) base="${2:?--base needs a ref}"; shift 2;;
    --json) json=1; shift;;
    --min-tokens) min_tokens="${2:?--min-tokens needs a number}"; shift 2;;
    *) echo "dup-scan: unknown argument $1" >&2; exit 2;;
  esac
done
case "$min_tokens" in ''|*[!0-9]*) echo "dup-scan: --min-tokens must be a number" >&2; exit 2;; esac
command -v jq >/dev/null 2>&1 || { echo "dup-scan: jq unavailable" >&2; exit 3; }

root=$(git rev-parse --show-toplevel 2>/dev/null) || { echo "dup-scan: not a git repository" >&2; exit 2; }
cd "$root"
git rev-parse --verify -q "${base}^{commit}" >/dev/null || { echo "dup-scan: base '$base' not found" >&2; exit 2; }

emit() { # count clones_json
  if [ "$json" -eq 1 ]; then
    jq -nc --argjson n "$1" --arg b "$base" --argjson c "$2" '{count:$n, base:$b, clones:($c[:20])}'
  else
    printf '%s\n' "$1"
  fi
}

tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT

# Added line ranges: one "path<TAB>start<TAB>end" per hunk, plus whole untracked files.
{
  git diff -U0 --no-color --no-ext-diff "$base" -- . | awk '
    /^\+\+\+ /   { f = substr($0, 5); sub(/^b\//, "", f); if (f == "/dev/null") f = ""; next }
    /^@@ /       { if (f == "") next
                   split($3, p, ","); s = substr(p[1], 2) + 0; n = (p[2] == "" ? 1 : p[2] + 0)
                   if (n > 0) printf "%s\t%d\t%d\n", f, s, s + n - 1 }'
  git ls-files --others --exclude-standard | awk '{ printf "%s\t1\t2147483647\n", $0 }'
} > "$tmp/ranges.tsv"

# Nothing added: no new duplication is possible, so skip the scan.
if [ ! -s "$tmp/ranges.tsv" ]; then emit 0 '[]'; exit 0; fi

if command -v jscpd >/dev/null 2>&1; then
  JSCPD=(jscpd)
elif [ -x node_modules/.bin/jscpd ]; then
  JSCPD=(node_modules/.bin/jscpd)
else
  echo "dup-scan: jscpd unavailable (install: npm i -g jscpd); det-21 skipped, not passed" >&2
  exit 3
fi

ignore='**/node_modules/**,**/dist/**,**/build/**,**/vendor/**,**/docs/plans/**,**/.cc-sessions/**,**/fixtures/**,**/__fixtures__/**,**/*.min.*,**/*.lock,**/package-lock.json'
if ! "${JSCPD[@]}" --reporters json --output "$tmp/out" --silent --min-tokens "$min_tokens" --ignore "$ignore" . >"$tmp/log" 2>&1 \
   && [ ! -f "$tmp/out/jscpd-report.json" ]; then
  echo "dup-scan: jscpd failed: $(tail -c 300 "$tmp/log")" >&2
  exit 2
fi
[ -f "$tmp/out/jscpd-report.json" ] || { emit 0 '[]'; exit 0; }

ranges=$(jq -R -s -c 'split("\n") | map(select(length > 0) | split("\t") | {f: .[0], s: (.[1] | tonumber), e: (.[2] | tonumber)})' "$tmp/ranges.tsv")

# Clone pairs with a side overlapping an added range; `added` names that side.
jq -c --argjson r "$ranges" '
  def hits($side): any($r[]; .f == $side.name and .s <= $side.end and .e >= $side.start);
  .duplicates[]?
  | (if hits(.firstFile) then .firstFile elif hits(.secondFile) then .secondFile else null end) as $added
  | select($added != null)
  | {a: .firstFile.name, a_lines: "\(.firstFile.start)-\(.firstFile.end)",
     b: .secondFile.name, b_lines: "\(.secondFile.start)-\(.secondFile.end)",
     tokens: .tokens, added: $added.name, added_start: $added.start, added_end: $added.end}' \
  "$tmp/out/jscpd-report.json" > "$tmp/hits.jsonl"

: > "$tmp/kept.jsonl"
while IFS= read -r c; do
  [ -n "$c" ] || continue
  f=$(printf '%s' "$c" | jq -r .added); s=$(printf '%s' "$c" | jq -r .added_start); e=$(printf '%s' "$c" | jq -r .added_end)
  s=$(( s > 2 ? s - 2 : 1 ))
  if [ -f "$f" ] && sed -n "${s},${e}p" "$f" | grep -q 'blitz:dup-allowed'; then continue; fi
  printf '%s\n' "$c" | jq -c 'del(.added, .added_start, .added_end)' >> "$tmp/kept.jsonl"
done < "$tmp/hits.jsonl"

clones=$(jq -s -c '.' "$tmp/kept.jsonl")
emit "$(printf '%s' "$clones" | jq 'length')" "$clones"
