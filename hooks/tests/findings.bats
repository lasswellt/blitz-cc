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
