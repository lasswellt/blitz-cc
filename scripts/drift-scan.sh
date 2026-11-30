#!/usr/bin/env bash
# drift-scan.sh: region-aware drift scan; emits generic hits + per-file counts.
#
# Usage:
#   drift-scan.sh [--config <file>] [--hits <out.jsonl>] [--counts <out.json>] [--category <c>]... [--] [paths...]
#
# Contract:
#   - Targets come from `git ls-files` only (never a filesystem walk: worktree copies would multiply counts).
#     Repo root: BLITZ_DRIFT_ROOT, else `git rev-parse --show-toplevel`. Paths are relative to the root and
#     intersect with the tracked set; none given = all tracked files.
#   - Config (data only, read with jq, never evaluated): --config, else <root>/.blitz-drift.json,
#     else <plugin>/templates/drift.default.json.
#   - Patterns come only from skills/_shared/check-registry.json rows that carry drift_category. They are
#     extracted from detection.command as text and never executed; an unparsable row exits 2.
#   - Hits (--hits): jsonl {check,category,path,line,region,snippet,severity} (findings.sh import --format generic).
#     Counts (--counts, default stdout): {"$schema":"blitz-drift-counts/1.0","root","categories":{<c>:{"total","by_file"}}}.
#   - Counting is not judging: a successful scan exits 0 whatever the totals; modes are gated elsewhere.
#   - BLITZ_TODAY overrides the UTC date used for expired TODOs (tests).
# Exit: 0 ok · 2 usage/config/registry error
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PLUGIN_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
REGISTRY="$PLUGIN_ROOT/skills/_shared/check-registry.json"

die() { echo "drift-scan.sh: $*" >&2; exit 2; }
usage() { sed -n '2,19p' "$0"; exit "${1:-2}"; }

CONFIG="" HITS_OUT="" COUNTS_OUT="" CATS=() PATHS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --config)   [ $# -ge 2 ] || die "--config needs a value"; CONFIG="$2"; shift 2;;
    --hits)     [ $# -ge 2 ] || die "--hits needs a value"; HITS_OUT="$2"; shift 2;;
    --counts)   [ $# -ge 2 ] || die "--counts needs a value"; COUNTS_OUT="$2"; shift 2;;
    --category) [ $# -ge 2 ] || die "--category needs a value"; CATS+=("$2"); shift 2;;
    -h|--help)  usage 0;;
    --)         shift; PATHS+=("$@"); break;;
    -*)         die "unknown option: $1";;
    *)          PATHS+=("$1"); shift;;
  esac
done

command -v jq >/dev/null || die "jq is required"
[ -f "$REGISTRY" ] || die "registry not found: $REGISTRY"

ROOT="${BLITZ_DRIFT_ROOT:-$(git rev-parse --show-toplevel 2>/dev/null)}" || true
[ -n "$ROOT" ] && [ -d "$ROOT" ] || die "not inside a git repo (set BLITZ_DRIFT_ROOT)"
cd "$ROOT"

if [ -z "$CONFIG" ]; then
  if [ -f "$ROOT/.blitz-drift.json" ]; then CONFIG="$ROOT/.blitz-drift.json"
  else CONFIG="$PLUGIN_ROOT/templates/drift.default.json"; fi
fi
[ -f "$CONFIG" ] || die "config not found: $CONFIG"
jq -e 'type == "object"' "$CONFIG" >/dev/null 2>&1 || die "config is not a valid JSON object: $CONFIG"
CFG=$(jq -c . "$CONFIG")

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
US=$'\037'

# glob -> anchored regex (jq/Oniguruma); shared by file-level and allow-path matching.
G2R='def g2r:
  [match("\\*\\*/|/\\*\\*|\\*\\*|\\*|\\?|\\{|\\}|,|[\\s\\S]";"g").string]
  | reduce .[] as $t ({o:"",d:0};
      if   $t == "**/" then .o += "(?:.*/)?"
      elif $t == "/**" then .o += "(?:/.*)?"
      elif $t == "**"  then .o += ".*"
      elif $t == "*"   then .o += "[^/]*"
      elif $t == "?"   then .o += "[^/]"
      elif $t == "{"   then (.o += "(?:" | .d += 1)
      elif $t == "}"   then (.o += ")" | .d -= 1)
      elif $t == "," and .d > 0 then .o += "|"
      else .o += ($t | gsub("(?<c>[.+()\\[\\]^$|\\\\])"; "\\\(.c)")) end)
  | "^" + .o + "$";'

# filter_globs <globs-json-array>: stdin paths -> stdout paths not matching any glob.
filter_globs() {
  local re
  re=$(jq -rn "$G2R"' ($g | map(g2r) | join("|"))' --argjson g "$1")
  if [ -z "$re" ]; then cat; else jq -Rr --arg re "^(?:$re)\$" 'select(test($re) | not)' ; fi
}

# ---- candidate files (git ls-files only)
# Internal lists are newline-delimited; a newline inside a path is carried as \036 (decoded at output).
enc() { tr '\n\0' '\036\n'; }
git ls-files -z | enc > "$TMP/all" || die "git ls-files failed"
if [ ${#PATHS[@]} -gt 0 ]; then
  : > "$TMP/sel"
  for p in "${PATHS[@]}"; do git ls-files -z -- "$p" 2>/dev/null | enc >> "$TMP/sel" || true; done
  sort -u "$TMP/sel" > "$TMP/all"
fi
jq -r '(.exclude_paths // []) | map(select(type == "string"))' <<<"$CFG" > "$TMP/cfg_excl.json"
filter_globs "$(cat "$TMP/cfg_excl.json")" < "$TMP/all" > "$TMP/base"

# ---- registry rows
jq -e '[.checks[] | select(.drift_category)] | length > 0' "$REGISTRY" >/dev/null || die "registry has no drift_category rows"
jq -r '.checks[] | select(.drift_category) | [.id, .drift_category, (.detection.exclude // ""), (.detection.command // "")] | join("\u001f")' "$REGISTRY" > "$TMP/rows"
ALLCATS=$(jq -r '[.checks[] | select(.drift_category) | .drift_category] | unique | .[]' "$REGISTRY")
for c in ${CATS[@]+"${CATS[@]}"}; do
  grep -qxF -- "$c" <<<"$ALLCATS" || die "unknown category: $c"
done
want_cat() {
  [ ${#CATS[@]} -eq 0 ] && return 0
  local c; for c in "${CATS[@]}"; do [ "$c" = "$1" ] && return 0; done
  return 1
}

# ---- registry exclusion set (design.exclude), resolved once
EXC_REF=""; EXC="" ; DESIGN="$TMP/design"
prepare_design() {  # $1 = exclude ref; builds $DESIGN from $TMP/base
  local ref="$1"
  if [ -n "$EXC_REF" ]; then [ "$EXC_REF" = "$ref" ] || die "unsupported: rows use more than one exclude set ($ref)"; return 0; fi
  EXC_REF="$ref"
  EXC=$(jq -c --arg p "$ref" 'getpath($p | split(".")) | select(type == "object")' "$REGISTRY") || true
  [ -n "$EXC" ] || die "registry exclude set not found: $ref"
  filter_globs "$(jq -c '.files // []' <<<"$EXC")" < "$TMP/base" > "$TMP/d1"
  local guards=()
  while IFS= read -r g; do guards+=(-e "$g"); done < <(jq -r '.contentGuards // [] | .[]' <<<"$EXC")
  if [ ${#guards[@]} -gt 0 ] && [ -s "$TMP/d1" ]; then
    tr '\n\036' '\0\n' < "$TMP/d1" | xargs -0 grep -lIFZ "${guards[@]}" -- 2>/dev/null | enc > "$TMP/guarded" || true
    grep -vxFf "$TMP/guarded" "$TMP/d1" > "$DESIGN" || true
  else
    cp "$TMP/d1" "$DESIGN"
  fi
}

# ---- design-system package dir (excluded for the primitive-markup categories)
DS_DIR=""
DS_PKG=$(jq -r '.ds_package // empty' <<<"$CFG")
if [ -n "$DS_PKG" ]; then
  while IFS= read -r pj; do
    [ -f "$pj" ] || continue
    nm=$(jq -r '.name? // empty' "$pj" 2>/dev/null) || continue
    if [ "$nm" = "$DS_PKG" ]; then d=$(dirname "$pj"); [ "$d" != "." ] && DS_DIR="$d"; break; fi
  done < <(grep -E '(^|/)package\.json$' "$TMP/base" || true)
fi

# ---- token files (globs over tracked paths): definitions, excluded from hex; source of defined tokens
jq -c '[(.token_files // [])[] | select(type == "string")]' <<<"$CFG" > "$TMP/tokglobs.json"
jq -rn "$G2R"' ($g | map(g2r) | join("|"))' --argjson g "$(cat "$TMP/tokglobs.json")" > "$TMP/tokre"
: > "$TMP/tokfiles"
if [ -s "$TMP/tokre" ]; then jq -Rr --arg re "^(?:$(cat "$TMP/tokre"))\$" 'select(test($re))' "$TMP/all" > "$TMP/tokfiles"; fi
NTOK=$(wc -l < "$TMP/tokfiles" | tr -d ' ')
TOKENS_JSON="[]"
if [ "$NTOK" -gt 0 ]; then
  : > "$TMP/tok"
  while IFS= read -r tf; do
    [ -f "$tf" ] && grep -ohE -- '--color-[a-z0-9-]+[[:space:]]*:' "$tf" >> "$TMP/tok" || true
  done < "$TMP/tokfiles"
  TOKENS_JSON=$(sed 's/[[:space:]]*:$//' "$TMP/tok" | sort -u | jq -R . | jq -sc .)
fi

# ---- collect raw hits: one grep per row over all of its files
: > "$TMP/norm"
: > "$TMP/cats"
: > "$TMP/pats"
while IFS="$US" read -r id cat exref cmd; do
  want_cat "$cat" || continue
  echo "$cat" >> "$TMP/cats"
  re_inc="grep -rnE '([^']*)'"
  [[ $cmd =~ $re_inc ]] || die "cannot parse detection.command of row $id"
  pat="${BASH_REMATCH[1]}"
  printf '%s\037%s\n' "$id" "$pat" >> "$TMP/pats"
  [ -n "$pat" ] || die "empty pattern in row $id"
  rc=0; printf '' | grep -E -e "$pat" >/dev/null 2>&1 || rc=$?
  [ "$rc" -le 1 ] || die "invalid pattern in row $id"
  # include globs -> extension alternation
  rest="$cmd"; exts=""; re_ext='--include=\*\.([A-Za-z0-9]+)'
  while [[ $rest =~ $re_ext ]]; do
    exts="${exts:+$exts|}${BASH_REMATCH[1]}"
    rest="${rest#*"${BASH_REMATCH[0]}"}"
  done
  if [ -n "$exref" ]; then prepare_design "$exref"; src="$DESIGN"; else src="$TMP/base"; fi
  if [ -n "$exts" ]; then grep -E "\\.($exts)\$" "$src" > "$TMP/rowfiles" || true; else cp "$src" "$TMP/rowfiles"; fi
  case "$cat" in
    hex)
      if [ -s "$TMP/tokfiles" ]; then grep -vxFf "$TMP/tokfiles" "$TMP/rowfiles" > "$TMP/rowfiles2" || true; mv "$TMP/rowfiles2" "$TMP/rowfiles"; fi;;
    raw-control|hand-rolled-card|hand-rolled-modal|inline-svg-icon)
      if [ -n "$DS_DIR" ]; then awk -v d="$DS_DIR/" 'index($0, d) != 1' "$TMP/rowfiles" > "$TMP/rowfiles2"; mv "$TMP/rowfiles2" "$TMP/rowfiles"; fi;;
  esac
  [ -s "$TMP/rowfiles" ] || continue
  tr '\n\036' '\0\n' < "$TMP/rowfiles" | xargs -0 grep -InHEZ -e "$pat" -- 2>/dev/null | tr '\0' '\002' \
    | awk -v id="$id" -v cat="$cat" 'BEGIN { OFS = "\037" }
        { if (match($0, /\002[0-9]+:/)) {
            p = substr($0, 1, RSTART - 1); if (hp) { p = pend "\036" p; hp = 0 }
            print id, cat, p, substr($0, RSTART + 1, RLENGTH - 2), substr($0, RSTART + RLENGTH)
          } else { pend = hp ? pend "\036" $0 : $0; hp = 1 } }' >> "$TMP/norm" || true
done < "$TMP/rows"

# ---- regions: one awk pass over every .vue/.html file that has hits
awk -F "$US" 'BEGIN { OFS = FS }
  { if ($3 ~ /\.(vue|html?)$/) { want[$3, $4] = 1; files[$3] = 1 } }
  END {
    for (f in files) {
      vue = (f ~ /\.vue$/); n = 0; reg = ""; cmt = 0
      fn = f; gsub(/\036/, "\n", fn)
      while ((getline ln < fn) > 0) {
        n++
        opened = ""
        if (vue && reg == "" && ln ~ /^<(template|script|style)([ \t>\/]|$)/) {
          tag = ln; sub(/^</, "", tag); sub(/[ \t>\/].*$/, "", tag); reg = tag; opened = tag
        }
        r = (vue && reg != "") ? reg : "file"
        s = ln; touched = cmt
        if (cmt) { if ((i = index(s, "-->")) > 0) { s = substr(s, i + 3); cmt = 0 } else s = "" }
        while ((i = index(s, "<!--")) > 0) {
          touched = 1; rest = substr(s, i + 4)
          if ((j = index(rest, "-->")) > 0) s = substr(s, 1, i - 1) " " substr(rest, j + 3)
          else { s = substr(s, 1, i - 1); cmt = 1; break }
        }
        if (touched && s ~ /^[ \t\r]*$/) r = "comment"
        if (((f SUBSEP n) in want)) print f, n, r, s
        if (reg != "") {
          if (opened != "" && index(ln, "</" opened ">") > 0) reg = ""
          else if (opened == "" && index(ln, "</" reg ">") == 1) reg = ""
        }
      }
      close(fn)
    }
  }' "$TMP/norm" > "$TMP/regions"

TODAY="${BLITZ_TODAY:-$(date -u +%Y-%m-%d)}"
HEXPAT=$(jq -r '.checks[] | select(.drift_category == "hex") | .detection.command' "$REGISTRY" | sed -n "s/^grep -rnE '\([^']*\)'.*/\1/p" | head -n1)
[ -n "$HEXPAT" ] || HEXPAT='#[0-9a-fA-F]{3,8}'
LG='[]'; [ -z "$EXC" ] || LG=$(jq -c '.lineGuards // []' <<<"$EXC")

# ---- filter + classify hits
jq -n -R "$G2R"'
  def esc: gsub("(?<c>[\\[\\]\\\\.^$*+?(){}|/-])"; "\\\(.c)");
  def trim: sub("^\\s+"; "") | sub("\\s+$"; "");
  ($regtxt | split("\n") | map(select(length > 0) | split("\u001f"))
    | map({key: (.[0] + "\u001f" + .[1]), value: .[2]}) | from_entries) as $reg
  | ($regtxt | split("\n") | map(select(length > 0) | split("\u001f"))
    | map({key: (.[0] + "\u001f" + .[1]), value: (.[3] // "")}) | from_entries) as $strip
  | ($pats | split("\n") | map(select(length > 0) | split("\u001f")) | map({key: .[0], value: .[1]}) | from_entries) as $pat
  | ($cfg.allow // [] | map(select(type == "object" and (.path != null or .pattern != null)))) as $allow
  | ($tokens | map({key: ., value: true}) | from_entries) as $defined
  | ($cfg.terminology // {} | keys) as $terms
  | [ "raw-control","hand-rolled-card","hand-rolled-modal","inline-svg-icon","terminology" ] as $tplcats
  | [ inputs | split("\u001f") | {check: .[0], category: .[1], path: .[2], line: (.[3] | tonumber), text: .[4]} ]
  | map(. + {region: ($reg[.path + "\u001f" + (.line | tostring)] // "file"), stripped: $strip[.path + "\u001f" + (.line | tostring)]} | .path |= gsub("\u001e"; "\n"))
  | map(select(.stripped == null or .category == "todo" or (.check as $c | .stripped | test($pat[$c]))))
  | map(select(.category == "todo" or (
        .region != "comment"
        and ((((.line | tostring) + ":" + .text) as $l
              | (if .category == "inline-svg-icon" then ($lg | map(select(contains("(fill|stroke)") | not))) else $lg end)
              | any(.[]; . as $g | $l | test($g))) | not)
        and ((.path | endswith(".vue") | not) or (.category as $c | $tplcats | any(.[]; . == $c) | not) or .region == "template")
      )))
  | map(select(
      . as $h
      | (if $h.category == "hex" then ($h.text | gsub("var\\(--[A-Za-z0-9_-]+,\\s*" + $hexpat; "")) else $h.text end) as $t
      | (if $h.category == "hex" then ($t | test($hexpat)) else true end)
        and ($allow | any(.[]; . as $a
              | ($a.category == null or $a.category == $h.category)
              and ($a.path == null or ($h.path | test($a.path | g2r)))
              and ($a.pattern == null or ($t | test($a.pattern)))) | not)))
  | map(select(.category != "undefined-token" or ($tokcount > 0 and
        ([.text | match("var\\(--color-[a-z0-9-]+"; "g").string | ltrimstr("var(")] | any(.[]; $defined[.] | not)))))
  | map(select(.check != "todo-untracked" or (.text | test($todoex) | not)))
  | map(select(.check != "todo-expired" or
        ([.text | match("\\b(TODO|FIXME)\\(([0-9]{4}-[0-9]{2}-[0-9]{2})\\)"; "g").captures[1].string] | any(.[]; . < $today))))
  | (($cfg.components // {}) | if type == "object" then . else {} end) as $comp
  | ($comp | map_values(select(type == "string" and length > 0))) as $set
  | map(select((.category != "hand-rolled-card" or ($set.card != null)) and (.category != "hand-rolled-modal" or ($set.dialog != null))))
  | map(if .category == "raw-control" then
        . as $h | [($h.stripped // $h.text) | match("<(button|input|select|textarea|table)\\b"; "g").captures[0].string]
        | map(select($set[.] != null)) | .[] | $h
      else . end)
  | map(if .category == "terminology" then
        . as $h | $terms[] | select(. as $k | $h.text | test("(?<![A-Za-z0-9_])" + ($k | esc) + "(?![A-Za-z0-9_])")) | $h
      else . end)
  | map({check, category, path, line, region, snippet: (.text | trim | .[0:200]), severity: "low"})
  | sort_by(.path, .line, .check)
' --rawfile regtxt "$TMP/regions" --rawfile pats "$TMP/pats" --argjson cfg "$CFG" --argjson lg "$LG" \
  --argjson tokens "$TOKENS_JSON" --argjson tokcount "$NTOK" --arg hexpat "$HEXPAT" --arg today "$TODAY" \
  --arg todoex "$(jq -r '.checks[] | select(.id == "todo-untracked") | .detection.command' "$REGISTRY" | sed -n "s/.*grep -vE '\([^']*\)'.*/\1/p")" \
  "$TMP/norm" > "$TMP/hits.json" || die "filtering failed (check allow patterns in $CONFIG)"

# todo-untracked must carry its exclude stage; fail closed if it did not parse
if grep -qxF todo "$TMP/cats" && jq -e '.checks[] | select(.id == "todo-untracked")' "$REGISTRY" >/dev/null; then
  jq -r '.checks[] | select(.id == "todo-untracked") | .detection.command' "$REGISTRY" | grep -q "grep -vE '[^']*'" \
    || die "cannot parse detection.command of row todo-untracked"
fi

# ---- outputs
write_out() {  # <target> ; content on stdin; atomic
  local t="$1" tmp
  tmp=$(mktemp "$t.XXXXXX") || die "cannot write $t"
  cat > "$tmp" && mv "$tmp" "$t"
}
if [ -n "$HITS_OUT" ]; then jq -S -c '.[]' "$TMP/hits.json" | write_out "$HITS_OUT"; fi

jq -S -n --slurpfile h "$TMP/hits.json" --argjson cfg "$CFG" --arg root "$ROOT" --argjson ntok "$NTOK" \
  --rawfile cats "$TMP/cats" --argjson sel "$(printf '%s\n' ${CATS[@]+"${CATS[@]}"} | jq -R . | jq -sc 'map(select(length > 0))')" '
  ($h[0]) as $hits
  | (if ($sel | length) > 0 then $sel
     else ((($cfg.modes // {}) | keys) + ($cats | split("\n") | map(select(length > 0)))) | unique end) as $all
  | { "$schema": "blitz-drift-counts/1.0", root: $root,
      categories: ($all | map(. as $c
        | ($hits | map(select(.category == $c))) as $r
        | {key: $c, value: ({total: ($r | length),
                             by_file: ($r | group_by(.path) | map({key: .[0].path, value: length}) | from_entries)}
             + (if $c == "undefined-token" and $ntok == 0 then {skipped: "no token_files"} else {} end)
             + (if ({"raw-control": ["button","input","select","textarea","table"], "hand-rolled-card": ["card"], "hand-rolled-modal": ["dialog"]}[$c]) as $need
                   | $need != null and (($need | map(. as $k | (($cfg.components // {}) | if type == "object" then .[$k] else null end) | type == "string" and length > 0) | any) | not)
                then {skipped: "no components configured"} else {} end))})
        | from_entries) }' > "$TMP/counts.json"
if [ -n "$COUNTS_OUT" ]; then write_out "$COUNTS_OUT" < "$TMP/counts.json"; else cat "$TMP/counts.json"; fi
