#!/usr/bin/env bats
# Tests for hooks/scripts/stop-turn.sh (Stop hook, non-blocking, E-040 S2)
# Requires: bats-core, jq

load '_helpers'

setup()    { command -v jq >/dev/null || skip "jq not installed"; setup_fake_repo; }
teardown() { teardown_fake_repo; }

@test "exits 0 on empty stdin and prints nothing" {
  run_hook "stop-turn.sh" ""
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "never emits a decision (no JSON on stdout)" {
  write_session_record s1
  run_hook "stop-turn.sh" '{"session_id":"s1","stop_hook_active":false,"last_assistant_message":"done"}'
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "sets record state idle + last_activity" {
  write_session_record s1
  run_hook "stop-turn.sh" '{"session_id":"s1"}'
  [ "$(jq -r .state .cc-sessions/sessions/s1.json)" = "idle" ]
  [ "$(jq -r .last_activity .cc-sessions/sessions/s1.json)" != "null" ]
}

@test "does not store last_assistant_message" {
  write_session_record s1
  run_hook "stop-turn.sh" '{"session_id":"s1","last_assistant_message":"SECRET-MARKER"}'
  ! grep -rq "SECRET-MARKER" .cc-sessions/
}

@test "no record: still exits 0 without creating one" {
  run_hook "stop-turn.sh" '{"session_id":"ghost"}'
  [ "$status" -eq 0 ]
  [ ! -f .cc-sessions/sessions/ghost.json ]
}

@test "mailbox left untouched by the Stop hook" {
  printf '{"type":"message","text":"hi"}\n' > .cc-sessions/mailbox/s1.jsonl
  cp .cc-sessions/mailbox/s1.jsonl "$FAKE_REPO/before.jsonl"
  run_hook "stop-turn.sh" '{"session_id":"s1"}'
  [ "$status" -eq 0 ]
  cmp .cc-sessions/mailbox/s1.jsonl "$FAKE_REPO/before.jsonl"
  [ ! -f .cc-sessions/mailbox/s1.jsonl.undelivered ]
  ! feed_events | grep -qx "mailbox"
}
