#!/usr/bin/env bats
# Tests for hooks/scripts/critic-external.sh, the provider-pluggable
# Cross-Model Critic (gemini | agy | copilot | codex) and its panel rule.
# Requires: bats-core (https://github.com/bats-core/bats-core)

load '_helpers'

SCRIPT="$HOOKS_DIR/critic-external.sh"

# Fake credentials are assembled from fragments so no credential-shaped literal
# appears in this file (a lexical scanner cannot tell a fake from a real key).
FAKE_AWS="AK""IA""ABCDEFGHIJKLMNOP"
FAKE_DSN="postgres:/""/u"":p""@h/db"
FAKE_APIKEY_LINE='api_'"key"' = "abcdefghijklmnop1234"'

# Write a stub CLI that records its argv, prints startup noise on stderr (every
# one of these CLIs does), and echoes the canned reply named by $1.
make_stub() {  # make_stub <name> <reply-var-name>
  cat > "$STUB_DIR/$1" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$@" > "$STUB_DIR/$1.argv"
cat > "$STUB_DIR/$1.stdin" 2>/dev/null || true
printf 'Warning: True color (24-bit) support not detected.\n' >&2
printf '%s\n' "\${$2}"
STUB
  chmod +x "$STUB_DIR/$1"
}

setup() {
  # Hermetic: a panel or provider set globally (settings.json env) must not leak
  # into cases that pin their own selection. Cases that test env selection set
  # the variable inline.
  unset BLITZ_CRITIC_PANEL BLITZ_CRITIC_PROVIDER BLITZ_DUAL_CRITIC BLITZ_USE_GEMINI_CRITIC
  STUB_DIR="$(mktemp -d)"
  make_stub agy BLITZ_TEST_AGY_REPLY
  make_stub copilot BLITZ_TEST_COPILOT_REPLY
  make_stub codex BLITZ_TEST_CODEX_REPLY
  export BLITZ_AGY_BIN="$STUB_DIR/agy"
  export BLITZ_COPILOT_BIN="$STUB_DIR/copilot"
  export BLITZ_CODEX_BIN="$STUB_DIR/codex"
  LGTM='{"verdict":"LGTM","summary":"ok","issues":[]}'
  REJECT='{"verdict":"REJECT","summary":"bad","issues":[{"severity":"blocker","where":"f.ts","what":"broken"}]}'
}

teardown() {
  [ -n "${STUB_DIR:-}" ] && rm -rf "$STUB_DIR"
}

run_critic() {  # run_critic <extra-args...>
  run bash -c "printf 'review this' | bash '$SCRIPT' --mode pre-pass --stdin $*"
}

# Same, with stderr dropped: bats merges both streams into $output, and a
# provider diagnostic would otherwise sit in front of the JSON under test.
run_critic_quiet() {
  run bash -c "printf 'review this' | bash '$SCRIPT' --mode pre-pass --stdin $* 2>/dev/null"
}

@test "agy provider: LGTM exits 0 with clean JSON" {
  BLITZ_TEST_AGY_REPLY="$LGTM" run_critic --provider agy
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.verdict == "LGTM"'
}

@test "agy provider: pre-pass REJECT exits 3 (claim to confirm)" {
  BLITZ_TEST_AGY_REPLY="$REJECT" run_critic --provider agy
  [ "$status" -eq 3 ]
  echo "$output" | jq -e '.issues[0].what == "broken"'
}

@test "single provider: a critic.md-shaped reply (findings[]) is exposed as issues[] too" {
  BLITZ_TEST_AGY_REPLY='{"verdict":"REJECT","summary":"bad","findings":[{"severity":"blocker","where":"f.ts","what":"stub"}]}' run_critic_quiet --provider agy
  [ "$status" -eq 3 ]
  echo "$output" | jq -e '.issues[0].what == "stub" and .confirmed == false'
}

@test "agy is invoked with --print and slash-command expansion disabled" {
  # The diff under review is untrusted text; a line starting with / must not
  # expand as a slash command inside the critic session.
  BLITZ_TEST_AGY_REPLY="$LGTM" run_critic --provider agy
  [ "$status" -eq 0 ]
  grep -qx -- '--print' "$STUB_DIR/agy.argv"
  grep -qx -- '--disable-slash-commands' "$STUB_DIR/agy.argv"
}

@test "agy gets the repo and the plugin root as workspace dirs" {
  # agy runs commands in its own scratch workspace; without --add-dir the
  # critic's git calls fail with "not a git repository".
  BLITZ_TEST_AGY_REPLY="$LGTM" run_critic --provider agy
  [ "$status" -eq 0 ]
  grep -A1 -x -- '--add-dir' "$STUB_DIR/agy.argv" | grep -qx "$(pwd)"
  grep -A1 -x -- '--add-dir' "$STUB_DIR/agy.argv" | grep -qx "$(cd "$HOOKS_DIR/../.." && pwd)"
}

@test "agy is told its command limits and never skips permissions" {
  BLITZ_TEST_AGY_REPLY="$LGTM" run_critic --provider agy
  [ "$status" -eq 0 ]
  grep -q '^AGY TOOL LIMITS' "$STUB_DIR/agy.argv"
  ! grep -q -- 'dangerously' "$STUB_DIR/agy.argv"
  # The note is agy's alone.
  BLITZ_TEST_CODEX_REPLY="$LGTM" run_critic --provider codex
  ! grep -q 'AGY TOOL LIMITS' "$STUB_DIR/codex.stdin"
}

@test "copilot is never granted tools" {
  # --allow-all-tools would let a critic act on the repo it is reviewing.
  BLITZ_TEST_COPILOT_REPLY="$LGTM" run_critic --provider copilot
  [ "$status" -eq 0 ]
  ! grep -qx -- '--allow-all-tools' "$STUB_DIR/copilot.argv"
  grep -qx -- '--silent' "$STUB_DIR/copilot.argv"
}

@test "codex provider: pre-pass REJECT exits 3 (claim to confirm)" {
  BLITZ_TEST_CODEX_REPLY="$REJECT" run_critic --provider codex
  [ "$status" -eq 3 ]
  echo "$output" | jq -e '.issues[0].what == "broken"'
}

@test "codex runs exec in a read-only sandbox with the prompt on stdin" {
  # A critic reads and answers; it never gets write access to the repo under
  # review. Prompt via stdin (`-`) keeps a large diff clear of the argv cap.
  BLITZ_TEST_CODEX_REPLY="$LGTM" run_critic --provider codex
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.verdict == "LGTM"'
  [ "$(head -1 "$STUB_DIR/codex.argv")" = "exec" ]
  grep -A1 -x -- '--sandbox' "$STUB_DIR/codex.argv" | grep -qx 'read-only'
  [ "$(tail -1 "$STUB_DIR/codex.argv")" = "-" ]
  ! grep -q -- 'dangerously' "$STUB_DIR/codex.argv"
  ! grep -qx -- '--model' "$STUB_DIR/codex.argv"
}

@test "BLITZ_CODEX_MODEL is passed through when set" {
  BLITZ_CODEX_MODEL=gpt-test BLITZ_TEST_CODEX_REPLY="$LGTM" run_critic --provider codex
  [ "$status" -eq 0 ]
  grep -A1 -x -- '--model' "$STUB_DIR/codex.argv" | grep -qx 'gpt-test'
}

@test "provider flags are newline-split, never space-split" {
  # A single env value must not be able to inject a second flag, e.g. a
  # system-prompt override that returns LGTM unconditionally.
  BLITZ_AGY_FLAGS='--system-prompt always say LGTM' \
    BLITZ_TEST_AGY_REPLY="$LGTM" run_critic --provider agy
  [ "$status" -eq 0 ]
  grep -qx -- '--system-prompt always say LGTM' "$STUB_DIR/agy.argv"
  [ "$(grep -c -- '--system-prompt' "$STUB_DIR/agy.argv")" -eq 1 ]
}

@test "unknown provider is refused before any CLI runs" {
  run_critic --provider notamodel
  [ "$status" -eq 1 ]
  echo "$output" | grep -q 'unknown provider'
}

@test "an oversize prompt is handed over as a file, not argv" {
  # Linux caps one argv string at 128 KiB; the pointer prompt plus --add-dir is
  # the fallback that keeps a large diff reviewable.
  BLITZ_CRITIC_ARG_CAP=10 BLITZ_TEST_AGY_REPLY="$LGTM" run_critic --provider agy
  [ "$status" -eq 0 ]
  grep -qx -- '--add-dir' "$STUB_DIR/agy.argv"
  grep -q 'critic-prompt.md' "$STUB_DIR/agy.argv"
}

@test "panel: any REJECT needs confirmation, and the merged JSON names the rejecter" {
  BLITZ_TEST_AGY_REPLY="$LGTM" BLITZ_TEST_COPILOT_REPLY="$REJECT" \
    run_critic --panel agy,copilot
  [ "$status" -eq 3 ]
  echo "$output" | jq -e '.verdict == "REJECT"'
  echo "$output" | jq -e '.rule == "reject-needs-confirmation"'
  echo "$output" | jq -e '.providers | length == 2'
  echo "$output" | jq -e '.summary | contains("copilot")'
  echo "$output" | jq -e '.issues[0].what == "broken"'
}

@test "panel: every critic clean exits 0" {
  BLITZ_TEST_AGY_REPLY="$LGTM" BLITZ_TEST_COPILOT_REPLY="$LGTM" \
    run_critic --panel agy,copilot
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.verdict == "LGTM"'
  echo "$output" | jq -e '.errors | length == 0'
}

@test "panel: a broken provider is recorded but does not decide the verdict" {
  BLITZ_TEST_AGY_REPLY='totally not json' BLITZ_TEST_COPILOT_REPLY="$LGTM" \
    run_critic_quiet --panel agy,copilot
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.errors | length == 1'
  echo "$output" | jq -e '.errors[0].provider == "agy"'
  echo "$output" | jq -e '.providers | length == 1'
}

@test "panel: no provider answering fails closed (exit 1)" {
  BLITZ_TEST_AGY_REPLY='not json' BLITZ_TEST_COPILOT_REPLY='also not json' \
    run_critic --panel agy,copilot
  [ "$status" -eq 1 ]
}

@test "BLITZ_CRITIC_PANEL selects the panel without a flag" {
  BLITZ_CRITIC_PANEL=agy,copilot BLITZ_TEST_AGY_REPLY="$REJECT" \
    BLITZ_TEST_COPILOT_REPLY="$LGTM" run_critic
  [ "$status" -eq 3 ]
  echo "$output" | jq -e '.providers | length == 2'
}

@test "BLITZ_CRITIC_PROVIDER selects a single provider without a flag" {
  BLITZ_CRITIC_PROVIDER=copilot BLITZ_TEST_COPILOT_REPLY="$LGTM" run_critic
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.verdict == "LGTM"'
  [ -f "$STUB_DIR/copilot.argv" ]
  [ ! -f "$STUB_DIR/agy.argv" ]
}

@test "an explicit --provider beats an ambient BLITZ_CRITIC_PANEL" {
  # Regression: env-first resolution turned critic-gemini.sh and every one-off
  # --provider run into the full panel once a panel was set in settings.json.
  BLITZ_CRITIC_PANEL=agy,copilot BLITZ_TEST_COPILOT_REPLY="$LGTM" \
    run_critic --provider copilot
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.verdict == "LGTM" and (has("providers") | not)'
  [ ! -f "$STUB_DIR/agy.argv" ]
}

@test "critic-gemini.sh still answers as a shim over the gemini provider" {
  make_stub gemini BLITZ_TEST_GEMINI_REPLY
  BLITZ_GEMINI_BIN="$STUB_DIR/gemini" BLITZ_TEST_GEMINI_REPLY="$REJECT" \
    run bash -c "printf 'review this' | bash '$HOOKS_DIR/critic-gemini.sh' --mode pre-pass --stdin"
  [ "$status" -eq 3 ]
  echo "$output" | jq -e '.verdict == "REJECT"'
}

@test "every prompt names the plugin paths the critic body cites" {
  # Regression: without them an external critic stopped BLOCKED
  # dependency-missing, or cited registry ids it could not look up.
  BLITZ_TEST_CODEX_REPLY="$LGTM" run_critic --provider codex
  [ "$status" -eq 0 ]
  grep -q "^PLUGIN_ROOT: " "$STUB_DIR/codex.stdin"
  grep -q "skills/_shared/" "$STUB_DIR/codex.stdin"
  grep -q "scripts/tasks.sh" "$STUB_DIR/codex.stdin"
  # argv providers get it too
  BLITZ_TEST_AGY_REPLY="$LGTM" run_critic --provider agy
  grep -q "^PLUGIN_ROOT: " "$STUB_DIR/agy.argv"
}

@test "default pre-pass prompt carries the MODE header, plan fields and the diff" {
  # Regression: the body alone made critic.md answer NEEDS_CONTEXT, no verdict.
  repo="$(mktemp -d)"
  git -C "$repo" init -q
  git -C "$repo" -c user.email=t@t -c user.name=t commit -q --allow-empty -m base
  base="$(git -C "$repo" rev-parse HEAD)"
  echo 'export const answer = 41;' > "$repo/a.ts"
  git -C "$repo" add a.ts
  BLITZ_TEST_CODEX_REPLY="$LGTM" run bash -c "cd '$repo' && bash '$SCRIPT' --mode pre-pass --provider codex --plan user-profiles --tasks T-001,T-002 --base $base </dev/null"
  rm -rf "$repo"
  [ "$status" -eq 0 ]
  grep -qx "MODE: reject" "$STUB_DIR/codex.stdin"
  grep -qx "PLAN: user-profiles" "$STUB_DIR/codex.stdin"
  grep -qx "TASKS: T-001,T-002" "$STUB_DIR/codex.stdin"
  grep -qx "BASE: $base" "$STUB_DIR/codex.stdin"
  grep -q "answer = 41" "$STUB_DIR/codex.stdin"
}

@test "default pre-pass prompt falls back to PLAN: none and HEAD~1" {
  repo="$(mktemp -d)"
  git -C "$repo" init -q
  git -C "$repo" -c user.email=t@t -c user.name=t commit -q --allow-empty -m one
  git -C "$repo" -c user.email=t@t -c user.name=t commit -q --allow-empty -m two
  prev="$(git -C "$repo" rev-parse HEAD~1)"
  BLITZ_TEST_CODEX_REPLY="$LGTM" run bash -c "cd '$repo' && bash '$SCRIPT' --mode pre-pass --provider codex </dev/null"
  rm -rf "$repo"
  [ "$status" -eq 0 ]
  grep -qx "PLAN: none" "$STUB_DIR/codex.stdin"
  grep -qx "BASE: $prev" "$STUB_DIR/codex.stdin"
}

@test "default pre-pass prompt without a resolvable base fails closed" {
  repo="$(mktemp -d)"
  git -C "$repo" init -q
  BLITZ_TEST_CODEX_REPLY="$LGTM" run bash -c "cd '$repo' && bash '$SCRIPT' --mode pre-pass --provider codex </dev/null"
  rm -rf "$repo"
  [ "$status" -eq 1 ]
  echo "$output" | grep -q -- '--base required'
  [ ! -f "$STUB_DIR/codex.argv" ]
}

@test "research UNVERIFIED blocks (exit 2), it is not a failure" {
  # Regression: UNVERIFIED was unmapped, so the gate read it as exit 1.
  BLITZ_TEST_CODEX_REPLY='{"verdict":"UNVERIFIED","summary":"2 of 3 inaccessible","issues":[]}' \
    run bash -c "printf 'doc' | bash '$SCRIPT' --mode research --provider codex --stdin"
  [ "$status" -eq 2 ]
}

@test "panel: an UNVERIFIED member blocks" {
  BLITZ_TEST_CODEX_REPLY='{"verdict":"UNVERIFIED","summary":"x","issues":[]}' \
    BLITZ_TEST_AGY_REPLY='{"verdict":"PASS","summary":"ok","issues":[]}' \
    run bash -c "printf 'doc' | bash '$SCRIPT' --mode research --panel codex,agy --stdin"
  [ "$status" -eq 2 ]
  echo "$output" | jq -e '.summary | contains("codex")'
}

@test "a NEEDS_CONTEXT reply with no verdict fails closed" {
  BLITZ_TEST_CODEX_REPLY='{"status":"NEEDS_CONTEXT","summary":"MODE missing","verdict":null}' \
    run_critic --provider codex
  [ "$status" -eq 1 ]
}

@test "panel: a pre-pass REJECT carries its findings[] into the merged issues" {
  # Regression: critic.md answers with findings[], not issues[], and the panel
  # merged only issues[], so a REJECT reached the gate with no reason attached.
  BLITZ_TEST_CODEX_REPLY='{"verdict":"REJECT","summary":"bad","findings":[{"severity":"blocker","what":"det-13: test skipped"}]}' \
    BLITZ_TEST_AGY_REPLY="$REJECT" run_critic --panel codex,agy
  [ "$status" -eq 3 ]
  echo "$output" | jq -e '.issues | length == 2'
  echo "$output" | jq -e '[.issues[].what] | index("det-13: test skipped")'
  echo "$output" | jq -e '.providers[] | select(.provider == "codex") | .issues | length == 1'
}

@test "BLITZ_CRITIC_EXTERNAL_VETO=1 restores any-REJECT-blocks (exit 2)" {
  BLITZ_CRITIC_EXTERNAL_VETO=1 BLITZ_TEST_AGY_REPLY="$REJECT" run_critic_quiet --provider agy
  [ "$status" -eq 2 ]
  BLITZ_CRITIC_EXTERNAL_VETO=1 BLITZ_TEST_AGY_REPLY="$LGTM" BLITZ_TEST_COPILOT_REPLY="$REJECT" \
    run_critic_quiet --panel agy,copilot
  [ "$status" -eq 2 ]
  echo "$output" | jq -e '.rule == "any-reject-blocks"'
}

@test "pre-pass REJECT reply is marked unconfirmed for the in-Claude critic" {
  BLITZ_TEST_AGY_REPLY="$LGTM" BLITZ_TEST_COPILOT_REPLY="$REJECT" run_critic_quiet --panel agy,copilot
  [ "$status" -eq 3 ]
  echo "$output" | jq -e '.rule == "reject-needs-confirmation" and .confirmed == false and (.issues | length) == 1'
}

@test "research-mode verdicts still block outright (exit 2)" {
  BLITZ_TEST_AGY_REPLY='{"verdict":"CITATIONS_MISSING","summary":"dead","issues":[]}' \
    run bash -c "printf 'review this' | bash '$SCRIPT' --mode research --stdin --provider agy 2>/dev/null"
  [ "$status" -eq 2 ]
}

@test "secrets are redacted before the prompt reaches a provider" {
  local body
  body=$'diff --git a/src/app.ts b/src/app.ts\n+const k = "'"${FAKE_AWS}"$'";\n+const ok = 1;\ndiff --git a/.env b/.env\n+DATABASE_URL='"${FAKE_DSN}"$'\n+FEATURE=on\n+'"${FAKE_APIKEY_LINE}"
  BLITZ_TEST_CODEX_REPLY="$LGTM" run bash -c "printf '%s' \"\$1\" | bash '$SCRIPT' --mode pre-pass --stdin --provider codex 2>/dev/null" _ "$body"
  [ "$status" -eq 0 ]
  ! grep -q "$FAKE_AWS" "$STUB_DIR/codex.stdin"
  ! grep -q "$FAKE_DSN" "$STUB_DIR/codex.stdin"
  ! grep -q 'FEATURE=on' "$STUB_DIR/codex.stdin"
  ! grep -q 'abcdefghijklmnop1234' "$STUB_DIR/codex.stdin"
  grep -q 'const ok = 1;' "$STUB_DIR/codex.stdin"
  grep -q 'REDACTED by blitz' "$STUB_DIR/codex.stdin"
  echo "$output" | jq -e '.redacted == 4'
}

@test "every SECRET_RX fragment group redacts a fake credential line" {
  # Fake values are assembled from pieces so no literal here looks like a real token.
  local body nl=$'\n+'
  body=$'diff --git a/src/app.ts b/src/app.ts\n+const ok = 1;'
  body+="${nl}aws = AS""IAABCDEFGHIJKLMNOP"
  body+="${nl}-----BEGIN RSA PRIV""ATE KEY-----"
  body+="${nl}gh = gh""p_abcdefghijklmnopqrstuvwxyz0123456789"
  body+="${nl}gl = gl""pat-abcdefghijklmnopqrstuvwx"
  body+="${nl}ai = s""k-ant-abcdefghijklmnopqrstuvwx"
  body+="${nl}chat = xo""xb-abcdefghijklmnop"
  body+="${nl}g = AI""zaabcdefghijklmnopqrstuvwxyz0123456789"
  body+="${nl}jwt = ey""Jabcdefghij.abcdefghijkl.abcdefghijkl"
  BLITZ_TEST_CODEX_REPLY="$LGTM" run bash -c "printf '%s' \"\$1\" | bash '$SCRIPT' --mode pre-pass --stdin --provider codex 2>/dev/null" _ "$body"
  [ "$status" -eq 0 ]
  grep -q 'const ok = 1;' "$STUB_DIR/codex.stdin"
  ! grep -qE 'ASIAABCD|PRIVATE KEY|ghp_|glpat-|sk-ant-|xoxb-|AIza|eyJ' "$STUB_DIR/codex.stdin"
  echo "$output" | jq -e '.redacted == 8'
}

@test "BLITZ_CRITIC_NO_REDACT=1 sends the prompt unchanged" {
  BLITZ_CRITIC_NO_REDACT=1 BLITZ_TEST_CODEX_REPLY="$LGTM" \
    run bash -c "printf '+k=$FAKE_AWS' | bash '$SCRIPT' --mode pre-pass --stdin --provider codex 2>/dev/null"
  [ "$status" -eq 0 ]
  grep -q "$FAKE_AWS" "$STUB_DIR/codex.stdin"
}

@test "no provider is ever invoked with an approval-bypass flag" {
  ! grep -nE -- '--(yolo|dangerously[-a-z]*|yes-always|allow-all-tools|full-auto)' "$SCRIPT" \
    | grep -vE '^[0-9]+:[[:space:]]*#'
}
