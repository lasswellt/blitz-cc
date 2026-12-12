#!/usr/bin/env bash
# plan-defaults.sh: the only writer of docs/solutions/plan-defaults.json (blitz-plan-defaults/1.0),
# the planning defaults `learn` derives from what the check and the loop saw, and `plan` reads
# (loop.reference.md §Plan defaults).
#
# Usage:
#   plan-defaults.sh build [--min N]           aggregate every plan under docs/plans/ (active and
#                                              archive/) and docs/sweeps/findings.jsonl; rewrite the
#                                              file when its content changed; print a summary JSON
#   plan-defaults.sh match <path>...           what the defaults mean for these repo-relative paths:
#                                              {risk_floor, reasons[], verify[], holdout[], review_classes[]}
#   plan-defaults.sh show                      print the file (an empty defaults object when absent)
#
# Sources (build):
#   - tasks.json: check-filed tasks (origin check) keyed by their `rule: <id>` notes token, else by
#     fingerprint; blocked_reason of every task.
#   - progress.md: lines that say `blocked` with a blocked_reason value (task id on the line or in
#     the entry header), `Ruling: plan-review … REJECT pr-0n …`, `Ruling: risk promoted to deep (…)`.
#   - findings.jsonl: rows whose reconcile is `regression` (fixed, then seen again), unless ruled.
#
# Contract:
#   - A rule recurs when it was filed at least N times (--min, BLITZ_DEFAULTS_MIN, default 2), when
#     check blocked its task `check-recurring`, or when the ledger saw it regress.
#   - Escalation floors: hard_spec, oracle-underivable, test-assertion-suspect, check-recurring and
#     every risk promotion → deep; circuit-breaker, scope-expansion-needed, ratchet:* → standard;
#     dependency-missing → none. One occurrence on a path is enough.
#   - A review reject class is recurring when N or more plans were rejected for it.
#   - The file holds ids, paths, counts and refs only, never finding text. Paths that are not plain
#     repo-relative paths are dropped. match re-derives verify commands from the check registry at
#     read time; the file never carries a command.
#   - A path matches a recorded path when equal, or when one is a directory prefix of the other.
#   - Env: BLITZ_PLANS_DIR, BLITZ_FINDINGS_FILE, BLITZ_PLAN_DEFAULTS_FILE, BLITZ_CHECK_REGISTRY,
#     BLITZ_TODAY (date stamp, tests).
# Exit: 0 ok · 2 usage or malformed file
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../hooks/scripts/_lib/common.sh
. "$SCRIPT_DIR/../hooks/scripts/_lib/common.sh" || { echo "plan-defaults.sh: cannot load hooks/scripts/_lib/common.sh" >&2; exit 2; }

ROOT=$(git rev-parse --show-toplevel 2>/dev/null || pwd)
PLANS_DIR="${BLITZ_PLANS_DIR:-$ROOT/docs/plans}"
FINDINGS="${BLITZ_FINDINGS_FILE:-$ROOT/docs/sweeps/findings.jsonl}"
OUT="${BLITZ_PLAN_DEFAULTS_FILE:-$ROOT/docs/solutions/plan-defaults.json}"
REGISTRY="${BLITZ_CHECK_REGISTRY:-$SCRIPT_DIR/../skills/_shared/check-registry.json}"
TODAY="${BLITZ_TODAY:-$(date -u +%Y-%m-%d)}"
SCHEMA="blitz-plan-defaults/1.0"

die() { echo "plan-defaults.sh: $*" >&2; exit 2; }
usage() { sed -n '2,34p' "$0"; exit "${1:-2}"; }

EMPTY=$(jq -nc --arg s "$SCHEMA" '{"$schema":$s, generated:null, min_filings:2, sources:{plans:0, findings:false},
  recurring_rules:[], escalations:[], risk_promotions:[], review_rejects:[]}')

# plan_record <dir> <ref>: one JSON object for a plan directory (tasks + parsed progress.md).
plan_record() {
  local dir="$1" ref="$2" name tasks="[]" progress=""
  name="${ref##*/}"
  case "$ref" in archive/*) name=$(printf '%s' "$name" | sed -E 's/^[0-9]{4}-[0-9]{2}-[0-9]{2}-//');; esac
  if [ -f "$dir/tasks.json" ]; then
    tasks=$(jq -c '[.tasks[]? | {id, files: (.files // []), origin: (.origin // null),
             fingerprint: (.fingerprint // null), blocked_reason: (.blocked_reason // null), notes: (.notes // "")}]' \
             "$dir/tasks.json" 2>/dev/null) || { echo "plan-defaults.sh: skipping unreadable $dir/tasks.json" >&2; tasks="[]"; }
  fi
  [ -f "$dir/progress.md" ] && progress=$(cat "$dir/progress.md")
  jq -nc --arg plan "$name" --arg ref "$ref" --argjson tasks "$tasks" --arg p "$progress" '
    def reasons: [scan("(?<![A-Za-z0-9_-])(?:hard_spec|oracle-underivable|test-assertion-suspect|check-recurring|scope-expansion-needed|circuit-breaker|dependency-missing|ratchet:[A-Za-z0-9_.-]+)")];
    def ids: [scan("(?<![A-Za-z0-9-])T-[0-9]{3,}(?![0-9])")];
    def rule_of: (split("\n") | map(split("; ")[]) | map(capture("^\\s*rule:\\s*(?<r>[A-Za-z0-9][A-Za-z0-9._:-]{0,63})\\s*$").r) | first) // null;
    ($p | split("\n")
      | reduce .[] as $l ({hdr: "", out: []};
          if ($l | startswith("## ")) then .hdr = $l else . end
          | . as $s
          | .out += [{hdr: $s.hdr, line: $l}])
      | .out) as $lines
    | {plan: $plan, ref: $ref,
       tasks: ($tasks | map(. + {rule: (.notes | rule_of)} | del(.notes))),
       blocked: ([$lines[] | select(.line | test("(?<![A-Za-z])blocked(?![A-Za-z])"))
                  | (.line | reasons) as $r | ((.line | ids) + (.hdr | ids) | unique) as $t
                  | $r[] as $x | $t[] as $y | {task: $y, reason: $x}]),
       rejects: ([$lines[].line | select(test("Ruling: plan-review\\b.*\\bREJECT\\b"))
                  | sub("^.*?\\bREJECT\\b"; "") | split(";")[0] | scan("pr-[0-9]{2,}")] | unique),
       promotions: ([$lines[].line | select(test("Ruling: risk promoted to deep"))
                  | if test("lock") then "lock" elif test("check-recurring") then "check-recurring"
                    elif test("\\bP[01]\\b"; "i") then "p0-p1" else "other" end] | unique)}'
}

cmd_build() {
  local min="${BLITZ_DEFAULTS_MIN:-2}"
  while [ $# -gt 0 ]; do
    case "$1" in
      --min) min="${2:-}"; shift 2;;
      -h|--help) usage 0;;
      *) die "build: unknown arg '$1'";;
    esac
  done
  case "$min" in ''|*[!0-9]*|0) die "build: --min needs a positive integer";; esac
  local tmp; tmp=$(mktemp -d)
  trap 'rm -rf "${tmp:-}"' EXIT
  : > "$tmp/plans.jsonl"
  local d ref
  if [ -d "$PLANS_DIR" ]; then
    for d in "$PLANS_DIR"/*/ "$PLANS_DIR"/archive/*/; do
      [ -d "$d" ] || continue
      d="${d%/}"; ref="${d#"$PLANS_DIR"/}"
      [ "$ref" = archive ] && continue
      [ -f "$d/tasks.json" ] || [ -f "$d/progress.md" ] || continue
      plan_record "$d" "$ref" >> "$tmp/plans.jsonl"
    done
  fi
  local has_findings=false
  : > "$tmp/regressions.jsonl"
  if [ -s "$FINDINGS" ]; then
    has_findings=true
    jq -c 'select(type=="object" and .reconcile == "regression" and .status != "ruled")
           | {rule: .check, path: .path, id: .id}' "$FINDINGS" > "$tmp/regressions.jsonl" 2>/dev/null \
      || die "build: $FINDINGS is not valid JSONL"
  fi
  local body
  body=$(jq -nc --slurpfile plans "$tmp/plans.jsonl" --slurpfile regs "$tmp/regressions.jsonl" \
          --argjson min "$min" --arg s "$SCHEMA" --argjson hf "$has_findings" '
    def safe: select(type == "string" and test("^[A-Za-z0-9_.@+-][A-Za-z0-9._/@+-]*$") and (test("(^|/)\\.\\.(/|$)") | not));
    def rid: if type == "string" and test("^[A-Za-z0-9][A-Za-z0-9._:-]{0,63}$") then . else null end;
    def floor($r): if ($r | test("^(hard_spec|oracle-underivable|test-assertion-suspect|check-recurring)$")) then "deep"
                   elif ($r | test("^(circuit-breaker|scope-expansion-needed|ratchet:.+)$")) then "standard"
                   else null end;
    def files_of($p; $id): [$p.tasks[] | select(.id == $id) | .files[]] ;
    # (plan, task, reason) pairs: the current blocked_reason plus what progress.md recorded.
    ([$plans[] as $p
      | ([$p.tasks[] | select(.blocked_reason != null) | {task: .id, reason: .blocked_reason}] + $p.blocked)
      | unique[] | . + {plan: $p.plan, files: files_of($p; .task)}]) as $esc
    # check files tasks (origin check) and reopens done ones with add-verify plus a rule: token.
    | ([$plans[] as $p | $p.tasks[]
        | select((.origin == "check" or (.rule | rid) != null or .blocked_reason == "check-recurring")
                 and ((.rule | rid) != null or (.fingerprint | rid) != null))
        | {key: (if (.rule | rid) != null then .rule else "fp:" + .fingerprint end),
           rule: (.rule | rid), fingerprint: .fingerprint, plan: $p.plan, ref: ($p.ref + ":" + .id),
           files: .files, regression: false,
           recurring: (.blocked_reason == "check-recurring"
                       or (. as $t | any($esc[]; .plan == $p.plan and .task == $t.id and .reason == "check-recurring")))}]
       + [$regs[] | select((.rule | rid) != null) | {key: .rule, rule: .rule, fingerprint: null, plan: null,
           ref: ("findings:" + .id), files: [.path], regression: true, recurring: false}]) as $filed
    | {"$schema": $s, min_filings: $min, sources: {plans: ($plans | length), findings: $hf},
       recurring_rules: ($filed | group_by(.key) | map(
          ([.[] | select(.regression | not)] | length) as $n
          | ([.[] | select(.regression)] | length) as $g
          | (any(.[]; .recurring)) as $cr
          | select($n >= $min or $g > 0 or $cr)
          | {rule: .[0].rule, fingerprint: (if .[0].rule then null else .[0].fingerprint end),
             paths: ([.[].files[] | safe] | unique | .[:50]), filings: $n, regressions: $g,
             plans: ([.[].plan | select(. != null)] | unique | .[:20]), refs: ([.[].ref] | unique | .[:10]),
             signals: ([if $n >= $min then "filed" else empty end, if $cr then "check-recurring" else empty end,
                        if $g > 0 then "regression" else empty end])})),
       escalations: ($esc | group_by(.reason) | map(
          {reason: .[0].reason, risk_floor: floor(.[0].reason), count: length,
           plans: ([.[].plan] | unique | .[:20]), paths: ([.[].files[] | safe] | unique | .[:50])})),
       risk_promotions: ([$plans[] as $p | $p.promotions[] as $c
          | {reason: $c, plan: $p.plan,
             files: ([$p.tasks[] | select(.origin == "check") | .files[]] as $cf
                     | if ($cf | length) > 0 then $cf else [$p.tasks[].files[]] end)}]
          | group_by(.reason) | map({reason: .[0].reason, risk_floor: "deep", count: length,
             plans: ([.[].plan] | unique | .[:20]), paths: ([.[].files[] | safe] | unique | .[:50])})),
       review_rejects: ([$plans[] as $p | $p.rejects[] | {class: ., plan: $p.plan}]
          | group_by(.class) | map({class: .[0].class, count: length, recurring: (length >= $min),
             plans: ([.[].plan] | unique | .[:20])}))}')
  local old_body="" changed=false
  if [ -f "$OUT" ]; then old_body=$(jq -c 'del(.generated)' "$OUT" 2>/dev/null || true); fi
  if [ "$old_body" != "$(printf '%s' "$body" | jq -c 'del(.generated)')" ]; then
    changed=true
    local doc
    doc=$(printf '%s' "$body" | jq --arg t "$TODAY" '{"$schema": .["$schema"], generated: $t} + del(.["$schema"])') \
      || die "build: could not render $OUT"
    mkdir -p "$(dirname "$OUT")"
    blitz_atomic_write "$OUT" "$doc"$'\n'
  fi
  jq -nc --arg out "${OUT#"$ROOT"/}" --argjson c "$changed" --argjson b "$body" \
    '{out: $out, changed: $c, plans: $b.sources.plans,
      recurring_rules: ($b.recurring_rules | length), escalations: ($b.escalations | length),
      risk_promotions: ($b.risk_promotions | length),
      review_rejects: ([$b.review_rejects[] | select(.recurring)] | length)}'
}

load_defaults() {
  [ -f "$OUT" ] || { printf '%s' "$EMPTY"; return 0; }
  jq -ce --arg s "$SCHEMA" 'select(type == "object" and .["$schema"] == $s
      and (.recurring_rules | type) == "array" and (.escalations | type) == "array"
      and (.risk_promotions | type) == "array" and (.review_rejects | type) == "array")' "$OUT" 2>/dev/null \
    || die "$OUT is not a $SCHEMA file; rebuild it with plan-defaults.sh build"
}

cmd_match() {
  [ $# -gt 0 ] || die "match needs at least one path"
  local q
  for q in "$@"; do
    printf '%s' "$q" | grep -Eq '^[A-Za-z0-9_.@+-][A-Za-z0-9._/@+-]*$' || die "match: '$q' is not a repo-relative path"
    case "/$q/" in */../*) die "match: '$q' leaves the repo";; esac
  done
  local defaults reg='{"checks":[]}'
  defaults=$(load_defaults)
  [ -f "$REGISTRY" ] && reg=$(jq -c '{checks: [.checks[]? | {id, detection}]}' "$REGISTRY" 2>/dev/null || echo '{"checks":[]}')
  # The file is tracked and could be hand-edited: every field match passes on is re-validated
  # here (ids, vocabulary, plain paths), and anything else is dropped.
  jq -nc --argjson raw "$defaults" --argjson reg "$reg" --arg sq "'" --args '
    def safe: select(type == "string" and test("^[A-Za-z0-9_.@+-][A-Za-z0-9._/@+-]*$") and (test("(^|/)\\.\\.(/|$)") | not));
    def rid: if type == "string" and test("^[A-Za-z0-9][A-Za-z0-9._:-]{0,63}$") then . else null end;
    def paths: [(.paths // [])[]? | safe];
    ($raw | {
      recurring_rules: [.recurring_rules[] | select(type == "object") | {rule: (.rule | rid), fingerprint: (.fingerprint | rid),
        paths: paths, refs: [(.refs // [])[]? | select(type == "string" and test("^[A-Za-z0-9._/-]+:[A-Za-z0-9-]+$"))],
        signals: [(.signals // [])[]? | select(. == "filed" or . == "check-recurring" or . == "regression")]}
        | select(.rule != null or .fingerprint != null)],
      escalations: [.escalations[] | select(type == "object" and (.reason | type) == "string"
        and (.reason | test("^(hard_spec|oracle-underivable|test-assertion-suspect|check-recurring|scope-expansion-needed|circuit-breaker|dependency-missing|ratchet:[A-Za-z0-9_.-]+)$")))
        | {reason, risk_floor: (if .risk_floor == "deep" or .risk_floor == "standard" then .risk_floor else null end), paths: paths}],
      risk_promotions: [.risk_promotions[] | select(type == "object" and (.reason | type) == "string"
        and (.reason | test("^(lock|check-recurring|p0-p1|other)$"))) | {reason, paths: paths}],
      review_rejects: [.review_rejects[] | select(type == "object" and (.class | type) == "string" and (.class | test("^pr-[0-9]{2,}$")))
        | {class, recurring: (.recurring == true)}]}) as $d
    | ($ARGS.positional | map(sub("/+$"; ""))) as $q
    | def hits($paths): [$paths[] as $r | $q[] as $x
        | select($x == $r or ($x | startswith($r + "/")) or ($r | startswith($x + "/"))) | $x] | unique;
      def rank: {"fast": 0, "standard": 1, "deep": 2}[.] // 0;
      def hint($id): first($reg.checks[] | select(.id == $id)
          | .detection | select((.type == "command" or .type == "git" or .type == "regex")
              and (.command | type) == "string" and ((.command | test("\n")) | not)
              and (.exit.skip == null) and (.exit.pass == [0] or .exit.pass == [1]))) // null;
    ([$d.escalations[] | select(.risk_floor != null) | . as $e | hits($e.paths) as $h | select($h | length > 0)
       | {floor: $e.risk_floor, why: ("escalation " + $e.reason + " on " + ($h | join(",")))}]
     + [$d.risk_promotions[] | . as $e | hits($e.paths) as $h | select($h | length > 0)
       | {floor: "deep", why: ("risk promoted to deep (" + $e.reason + ") on " + ($h | join(",")))}]) as $fl
    | ([$d.recurring_rules[] | . as $r | hits($r.paths) as $h | select($h | length > 0) | {r: $r, h: $h}]) as $rules
    | {risk_floor: (if ($fl | length) == 0 then "fast" else ($fl | max_by(.floor | rank) | .floor) end),
       reasons: [$fl[].why],
       verify: [$rules[] | select(.r.rule != null and hint(.r.rule) != null) | hint(.r.rule) as $x
         | ("CHANGED=" + $sq + (.h | join(" ")) + $sq + "; export CHANGED; ( " + $x.command + " )"
            + (if $x.exit.pass == [1] then "; test $? -eq 1" else "" end)) as $cmd
         | {rule: .r.rule, paths: .h, cmd: $cmd, timeout: 120}],
       holdout: [$rules[] | select(.r.rule == null or hint(.r.rule) == null)
         | {rule: .r.rule, fingerprint: .r.fingerprint, paths: .h, refs: .r.refs, signals: .r.signals}],
       review_classes: [$d.review_rejects[] | select(.recurring) | .class]}' "$@"
}

[ $# -ge 1 ] || usage
cmd="$1"; shift
case "$cmd" in
  build) cmd_build "$@";;
  match) cmd_match "$@";;
  show)  load_defaults | jq .;;
  -h|--help|help) usage 0;;
  *) die "unknown command '$cmd'";;
esac
