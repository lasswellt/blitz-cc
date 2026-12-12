#!/usr/bin/env bats
# skill-slash-only.bats: rarely auto-invoked skills stay slash-only, so their
# descriptions are not listed in every turn (docs/research/2026-12-12_autonomous-sdlc-redesign.md
# §8 item 8), and no other skill tries to reach them through the Skill tool, which
# cannot invoke a disable-model-invocation skill.
load _helpers

setup() { REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"; }

SLASH_ONLY="doc-gen dep-health perf-profile onboard ship migrate site-audit"

fm() { awk 'NR==1 && $0=="---"{f=1; next} f && $0=="---"{exit} f' "$REPO_ROOT/skills/$1/SKILL.md"; }

@test "each slash-only skill sets disable-model-invocation: true and says so" {
  for s in $SLASH_ONLY; do
    fm "$s" | grep -qx 'disable-model-invocation: true' || { echo "$s is model-invocable"; return 1; }
  done
  for s in doc-gen dep-health perf-profile onboard ship site-audit; do
    fm "$s" | grep -q '^description: .*Slash-only' || { echo "$s description lacks Slash-only"; return 1; }
  done
}

@test "no skill grants Skill(...) on a slash-only skill" {
  for s in $SLASH_ONLY; do
    run grep -rln "Skill(blitz:$s)" "$REPO_ROOT/skills" "$REPO_ROOT/agents" "$REPO_ROOT/workflows"
    [ -z "$output" ] || { echo "Skill(blitz:$s) granted in: $output"; return 1; }
  done
}
