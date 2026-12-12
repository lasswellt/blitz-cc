#!/usr/bin/env bats
# Tests for scripts/findings.sh, the fingerprinted audit-findings ledger
load '_helpers'

setup() {
  command -v jq >/dev/null || skip "jq not installed"
  setup_fake_repo
  export BLITZ_FINDINGS_FILE="$FAKE_REPO/docs/sweeps/findings.jsonl"
  export BLITZ_TODAY=2026-01-01
  F="$HOOKS_DIR/../../scripts/findings.sh"
}
teardown() { teardown_fake_repo; }

rows() { printf '%s\n' "$@" > "$FAKE_REPO/rows.jsonl"; }
ids()  { jq -r '.id' "$BLITZ_FINDINGS_FILE"; }

@test "same snippet at a different line keeps the id" {
  rows '{"check":"c1","path":"a.sh","line":3,"snippet":"foo bar"}'
  bash "$F" add --source s --rows "$FAKE_REPO/rows.jsonl"
  a=$(ids)
  rm "$BLITZ_FINDINGS_FILE"
  rows '{"check":"c1","path":"a.sh","line":99,"snippet":"foo bar"}'
  bash "$F" add --source s --rows "$FAKE_REPO/rows.jsonl"
  [ "$a" = "$(ids)" ]
  [[ "$a" =~ ^F-[0-9a-f]{8}$ ]]
}

@test "whitespace-collapse equivalence" {
  rows '{"check":"c1","path":"a.sh","snippet":"foo   bar"}'
  bash "$F" add --source s --rows "$FAKE_REPO/rows.jsonl"
  a=$(ids)
  rm "$BLITZ_FINDINGS_FILE"
  rows '{"check":"c1","path":"a.sh","snippet":"  foo\tbar  "}'
  bash "$F" add --source s --rows "$FAKE_REPO/rows.jsonl"
  [ "$a" = "$(ids)" ]
}

@test "occurrence index distinguishes duplicate snippets in one file" {
  rows '{"check":"c1","path":"a.sh","snippet":"dup"}' '{"check":"c1","path":"a.sh","snippet":"dup"}'
  bash "$F" add --source s --rows "$FAKE_REPO/rows.jsonl"
  [ "$(ids | sort -u | wc -l)" -eq 2 ]
}

@test "add upserts: keeps first_seen, bumps last_seen, no duplicate" {
  rows '{"check":"c1","path":"a.sh","line":1,"snippet":"x"}'
  bash "$F" add --source s --rows "$FAKE_REPO/rows.jsonl"
  BLITZ_TODAY=2026-02-02 bash "$F" add --source s --rows "$FAKE_REPO/rows.jsonl"
  [ "$(wc -l < "$BLITZ_FINDINGS_FILE")" -eq 1 ]
  [ "$(jq -r '.first_seen' "$BLITZ_FINDINGS_FILE")" = "2026-01-01" ]
  [ "$(jq -r '.last_seen' "$BLITZ_FINDINGS_FILE")" = "2026-02-02" ]
  [ "$(jq -r '.status' "$BLITZ_FINDINGS_FILE")" = "open" ]
  [ "$(jq -r '.reconcile' "$BLITZ_FINDINGS_FILE")" = "new" ]
}

@test "ledger stays sorted by id" {
  rows '{"check":"c1","path":"a","snippet":"1"}' '{"check":"c2","path":"b","snippet":"2"}' '{"check":"c3","path":"c","snippet":"3"}' '{"check":"c4","path":"d","snippet":"4"}'
  bash "$F" add --source s --rows "$FAKE_REPO/rows.jsonl"
  [ "$(ids)" = "$(ids | LC_ALL=C sort)" ]
}

@test "rule sets status=ruled and ruling; unknown id exits 3; ruled survives re-add" {
  rows '{"check":"c1","path":"a","snippet":"1"}'
  bash "$F" add --source s --rows "$FAKE_REPO/rows.jsonl"
  id=$(ids)
  run bash "$F" rule --id "$id" --note "accepted"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.status' "$BLITZ_FINDINGS_FILE")" = "ruled" ]
  [ "$(jq -r '.ruling' "$BLITZ_FINDINGS_FILE")" = "accepted" ]
  bash "$F" add --source s --rows "$FAKE_REPO/rows.jsonl"
  [ "$(jq -r '.status' "$BLITZ_FINDINGS_FILE")" = "ruled" ]
  run bash "$F" rule --id F-00000000 --note x
  [ "$status" -eq 3 ]
}

@test "merge unions by id, later last_seen wins (3-arg driver and 2-arg stdout)" {
  rows '{"check":"c1","path":"a","snippet":"1"}' '{"check":"c2","path":"b","snippet":"2"}'
  bash "$F" add --source s --rows "$FAKE_REPO/rows.jsonl"
  cp "$BLITZ_FINDINGS_FILE" "$FAKE_REPO/ours.jsonl"
  cp "$BLITZ_FINDINGS_FILE" "$FAKE_REPO/base.jsonl"
  rows '{"check":"c1","path":"a","snippet":"1"}' '{"check":"c3","path":"c","snippet":"3"}'
  BLITZ_TODAY=2026-03-03 bash "$F" add --source s --rows "$FAKE_REPO/rows.jsonl"
  cp "$BLITZ_FINDINGS_FILE" "$FAKE_REPO/theirs.jsonl"
  run bash "$F" merge "$FAKE_REPO/ours.jsonl" "$FAKE_REPO/theirs.jsonl"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | wc -l)" -eq 3 ]
  [ "$(printf '%s\n' "$output" | jq -rs '[.[]|select(.check=="c1")][0].last_seen')" = "2026-03-03" ]
  bash "$F" merge "$FAKE_REPO/ours.jsonl" "$FAKE_REPO/base.jsonl" "$FAKE_REPO/theirs.jsonl"
  [ "$(wc -l < "$FAKE_REPO/ours.jsonl")" -eq 3 ]
  [ "$(jq -rs '[.[]|select(.check=="c1")][0].last_seen' "$FAKE_REPO/ours.jsonl")" = "2026-03-03" ]
}

@test "status --by category prints counts" {
  rows '{"check":"c1","category":"x","path":"a","snippet":"1"}' '{"check":"c2","category":"x","path":"b","snippet":"2"}' '{"check":"c3","category":"y","path":"c","snippet":"3"}'
  bash "$F" add --source s --rows "$FAKE_REPO/rows.jsonl"
  run bash "$F" status --by category
  [ "$status" -eq 0 ]
  [[ "$output" == *$'x\t2'* ]]
  [[ "$output" == *$'y\t1'* ]]
  run bash "$F" status --json
  [ "$(printf '%s' "$output" | jq -r '.open')" = "3" ]
}

@test "status --help exits 0" {
  run bash "$F" status --help
  [ "$status" -eq 0 ]
}

@test "bad arguments print usage through the Contract and Exit lines, exit 2" {
  run bash "$F" bogus
  [ "$status" -eq 2 ]
  [[ "$output" == *"Contract:"* ]]
  [[ "$output" == *"# Exit: 0 ok"* ]]
  [[ "$output" != *"check failed"* ]]
}

FX() { printf '%s/hooks/tests/fixtures/findings/%s' "$(cd "$HOOKS_DIR/../.." && pwd)" "$1"; }
field() { jq -r --arg c "$1" --arg f "$2" 'select(.check==$c) | .[$f]' "$BLITZ_FINDINGS_FILE"; }

@test "reconcile: new, recurring, regression, fixed transitions" {
  rows '{"check":"a","path":"p","line":1,"snippet":"1"}' '{"check":"b","path":"p","snippet":"2"}' '{"check":"c","path":"p","snippet":"3"}'
  bash "$F" add --source s --rows "$FAKE_REPO/rows.jsonl"
  # c becomes fixed first
  rows '{"check":"a","path":"p","snippet":"1"}' '{"check":"b","path":"p","snippet":"2"}'
  BLITZ_TODAY=2026-02-01 run bash "$F" reconcile --source s --seen "$FAKE_REPO/rows.jsonl"
  [ "$status" -eq 0 ]
  [ "$output" = "reconcile s: new=0 recurring=2 regression=0 fixed=1" ]
  [ "$(field c status)" = "fixed" ]
  [ "$(field c reconcile)" = "fixed" ]
  [ "$(field c last_seen)" = "2026-01-01" ]
  [ "$(field a reconcile)" = "recurring" ]
  [ "$(field a last_seen)" = "2026-02-01" ]
  # c reappears (regression), d is new, a/b gone
  rows '{"check":"c","path":"p","snippet":"3"}' '{"check":"d","path":"p","line":9,"snippet":"4"}'
  BLITZ_TODAY=2026-03-01 run bash "$F" reconcile --source s --seen "$FAKE_REPO/rows.jsonl"
  [ "$output" = "reconcile s: new=1 recurring=0 regression=1 fixed=2" ]
  [ "$(field c status)" = "open" ]
  [ "$(field c reconcile)" = "regression" ]
  [ "$(field d reconcile)" = "new" ]
  [ "$(field d first_seen)" = "2026-03-01" ]
  [ "$(field a status)" = "fixed" ]
}

@test "reconcile: ruled rows never flip; other sources untouched" {
  rows '{"check":"a","path":"p","snippet":"1"}' '{"check":"b","path":"p","snippet":"2"}'
  bash "$F" add --source s --rows "$FAKE_REPO/rows.jsonl"
  rows '{"check":"o","path":"p","snippet":"9"}'
  bash "$F" add --source other --rows "$FAKE_REPO/rows.jsonl"
  id=$(jq -r 'select(.check=="a").id' "$BLITZ_FINDINGS_FILE")
  bash "$F" rule --id "$id" --note ok
  # a is ruled and absent; b present; o is another source and absent
  rows '{"check":"b","path":"p","snippet":"2"}'
  BLITZ_TODAY=2026-02-01 bash "$F" reconcile --source s --seen "$FAKE_REPO/rows.jsonl"
  [ "$(field a status)" = "ruled" ]
  [ "$(field o status)" = "open" ]
  [ "$(field o reconcile)" = "new" ]
  [ "$(field o last_seen)" = "2026-01-01" ]
  # ruled and present: stays ruled, last_seen bumped
  rows '{"check":"a","path":"p","snippet":"1"}'
  BLITZ_TODAY=2026-03-01 bash "$F" reconcile --source s --seen "$FAKE_REPO/rows.jsonl"
  [ "$(field a status)" = "ruled" ]
  [ "$(field a last_seen)" = "2026-03-01" ]
}

@test "import drift-inventory skips sanctioned and non-colour categories" {
  run bash "$F" import --format drift-inventory "$(FX drift-inventory.json)"
  [ "$status" -eq 0 ]
  [ "$(wc -l < "$BLITZ_FINDINGS_FILE")" -eq 3 ]
  [ "$(jq -r '.source' "$BLITZ_FINDINGS_FILE" | sort -u)" = "drift-inventory" ]
  [ "$(jq -rs '[.[]|select(.check=="drift:hex-literal")]|length' "$BLITZ_FINDINGS_FILE")" -eq 2 ]
  [ "$(jq -r 'select(.check=="drift:terminology-label")|.severity' "$BLITZ_FINDINGS_FILE")" = "low" ]
  [ "$(jq -rs '[.[]|select(.check|test("sanctioned|email"))]|length' "$BLITZ_FINDINGS_FILE")" -eq 0 ]
}

@test "import audit-findings skips Duplicate, keeps origin id" {
  run bash "$F" import --format audit-findings "$(FX audit-findings.jsonl)"
  [ "$status" -eq 0 ]
  [ "$(wc -l < "$BLITZ_FINDINGS_FILE")" -eq 3 ]
  [ "$(jq -r '.source' "$BLITZ_FINDINGS_FILE" | sort -u)" = "audit" ]
  [ "$(jq -r 'select(.origin_id=="AUD-001")|.line' "$BLITZ_FINDINGS_FILE")" = "12" ]
  [ "$(jq -r 'select(.origin_id=="AUD-001")|.severity' "$BLITZ_FINDINGS_FILE")" = "high" ]
  [ "$(jq -r 'select(.origin_id=="AUD-001")|.category' "$BLITZ_FINDINGS_FILE")" = "security" ]
  [ "$(jq -r 'select(.origin_id=="AUD-004")|.origin_status' "$BLITZ_FINDINGS_FILE")" = "Fixed" ]
  [ "$(jq -r 'select(.origin_id=="AUD-004")|.status' "$BLITZ_FINDINGS_FILE")" = "fixed" ]
  [ "$(jq -r 'select(.origin_id=="AUD-001")|.status' "$BLITZ_FINDINGS_FILE")" = "open" ]
  [ "$(jq -rs '[.[]|select(.origin_id=="AUD-003")]|length' "$BLITZ_FINDINGS_FILE")" -eq 0 ]
}

@test "import generic uses source import" {
  run bash "$F" import --format generic "$(FX generic.jsonl)"
  [ "$status" -eq 0 ]
  [ "$(wc -l < "$BLITZ_FINDINGS_FILE")" -eq 3 ]
  [ "$(jq -r '.source' "$BLITZ_FINDINGS_FILE" | sort -u)" = "import" ]
}

@test "import unknown format exits 2" {
  run bash "$F" import --format nope "$(FX generic.jsonl)"
  [ "$status" -eq 2 ]
}

@test "import is idempotent" {
  bash "$F" import --format drift-inventory "$(FX drift-inventory.json)"
  a=$(cat "$BLITZ_FINDINGS_FILE")
  bash "$F" import --format drift-inventory "$(FX drift-inventory.json)"
  [ "$(wc -l < "$BLITZ_FINDINGS_FILE")" -eq 3 ]
  [ "$a" = "$(cat "$BLITZ_FINDINGS_FILE")" ]
}

@test "ids are unchanged versus the documented fingerprint contract" {
  rows '{"check":"c1","path":"a.sh","snippet":"  foo\tbar  "}' '{"check":"c1","path":"a.sh","snippet":"dup"}' '{"check":"c1","path":"a.sh","snippet":"dup"}'
  bash "$F" add --source s --rows "$FAKE_REPO/rows.jsonl"
  [ "$(jq -r 'select(.snippet|test("foo"))|.id' "$BLITZ_FINDINGS_FILE")" = "F-2a84d550" ]
  [ "$(jq -r 'select(.snippet=="dup")|.id' "$BLITZ_FINDINGS_FILE" | paste -sd,)" = "F-de3ac32e,F-f593e470" ]
}

@test "no-perl fallback yields the same ids as the perl path" {
  jq -nc '{check:"c",path:"p\\q.sh",snippet:"a\\nb \\\\ c"},
          {check:"c",path:"p\tq",snippet:"x\ty\\tz"},
          {check:"c",path:"u.sh",snippet:"caf\u00e9 \u2603 \ud83d\ude00"},
          {check:"c",path:"e.sh",snippet:""},
          {check:"c",path:"e.sh",snippet:""}' > "$FAKE_REPO/rows.jsonl"
  bash "$F" add --source s --rows "$FAKE_REPO/rows.jsonl"
  a=$(ids | paste -sd,)
  rm "$BLITZ_FINDINGS_FILE"
  BLITZ_FINDINGS_NO_PERL=1 bash "$F" add --source s --rows "$FAKE_REPO/rows.jsonl"
  b=$(ids | paste -sd,)
  [ -n "$a" ] && [ "$a" = "$b" ]
  [ "$(printf '%s' "$a" | tr ',' '\n' | wc -l)" -eq 4 ]
}

@test "add of 2000 rows finishes in under 5s" {
  jq -nc 'range(0;2000) | {check:"c1", path:"p\(. % 50).sh", snippet:"snippet number \(.)"}' > "$FAKE_REPO/rows.jsonl"
  start=$SECONDS
  bash "$F" add --source s --rows "$FAKE_REPO/rows.jsonl"
  [ $((SECONDS - start)) -lt 5 ]
  [ "$(wc -l < "$BLITZ_FINDINGS_FILE")" -eq 2000 ]
}

@test "no-perl fallback handles 300 rows" {
  jq -nc 'range(0;300) | {check:"c1", path:"p\(. % 20).sh", snippet:"snippet number \(.)"}' > "$FAKE_REPO/rows.jsonl"
  BLITZ_FINDINGS_NO_PERL=1 bash "$F" add --source s --rows "$FAKE_REPO/rows.jsonl"
  [ "$(wc -l < "$BLITZ_FINDINGS_FILE")" -eq 300 ]
}

merge_pair() {  # merge_pair <a-file> <b-file>
  bash "$F" merge "$1" "$2"
}

@test "merge keeps a ruled row over a newer open row, both directions" {
  R='{"id":"F-aaaaaaaa","check":"c","path":"p","snippet":"s","status":"ruled","ruling":"ok","first_seen":"2026-01-05","last_seen":"2026-01-10"}'
  O='{"id":"F-aaaaaaaa","check":"c","path":"p","snippet":"s","status":"open","ruling":null,"first_seen":"2026-01-02","last_seen":"2026-02-01"}'
  echo "$R" > "$FAKE_REPO/r.jsonl"; echo "$O" > "$FAKE_REPO/o.jsonl"
  for pair in "r o" "o r"; do
    set -- $pair
    out=$(merge_pair "$FAKE_REPO/$1.jsonl" "$FAKE_REPO/$2.jsonl")
    [ "$(jq -r .status <<<"$out")" = "ruled" ]
    [ "$(jq -r .ruling <<<"$out")" = "ok" ]
    [ "$(jq -r .last_seen <<<"$out")" = "2026-02-01" ]
    [ "$(jq -r .first_seen <<<"$out")" = "2026-01-02" ]
  done
}
