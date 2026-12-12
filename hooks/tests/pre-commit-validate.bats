#!/usr/bin/env bats
# Tests for hooks/scripts/pre-commit-validate.sh (PreToolUse Bash|PowerShell on
# `git commit`; BLOCKING, fail-closed through blitz_guard_input).
#
# The plugin self-checks (version sync, SKILL.md lint, registry schema, protocol
# caps, section refs) run only when the repo being committed is blitz itself, and
# resolve against that repo, never CLAUDE_PLUGIN_ROOT. The throwaway repo is not
# blitz, so most cases exercise the staged-file checks and the guard contract; the
# validators have their own suites. The cap cases below cover the scoping; the section-ref cases cover that gate.
load '_helpers'

setup() {
  command -v jq >/dev/null || skip "jq not installed"
  command -v git >/dev/null || skip "git not installed"
  setup_fake_repo
  git init -q .
  unset CLAUDE_PLUGIN_ROOT
}
teardown() { teardown_fake_repo; }

commit_input() { fake_tool_input "git commit -m 'x'"; }

@test "a command that is not a git commit passes without touching the index" {
  assert_allows "pre-commit-validate.sh" "$(fake_tool_input "ls -la")"
}

@test "a clean commit passes" {
  printf 'hello\n' > a.txt; git add a.txt
  assert_allows "pre-commit-validate.sh" "$(commit_input)"
}

@test "blocks a commit with a staged .env file, naming it" {
  printf 'SECRET=1\n' > .env; git add .env
  run_hook "pre-commit-validate.sh" "$(commit_input)"
  [ "$status" -eq 2 ]
  [[ "$output" == *"Secret file staged: .env"* ]]
}

@test "blocks a commit with a staged key file" {
  printf 'k\n' > server.pem; git add server.pem
  assert_blocks "pre-commit-validate.sh" "$(commit_input)"
}

@test ".env.example is not a secret" {
  printf 'SECRET=\n' > .env.example; git add .env.example
  assert_allows "pre-commit-validate.sh" "$(commit_input)"
}

@test "banned code patterns warn but allow" {
  printf 'console.log(1)\n' > a.js; git add a.js
  run_hook "pre-commit-validate.sh" "$(commit_input)"
  [ "$status" -eq 0 ]
  [[ "$output" == *"WARNING: console.log"* ]]
}

@test "fails closed on stdin that is not a JSON object" {
  assert_blocks "pre-commit-validate.sh" 'not json at all'
}

@test "fails closed when jq is missing, and says why" {
  local p; p="$(nojq_path)"
  run env PATH="$p" bash "$HOOKS_DIR/pre-commit-validate.sh" <<< "$(commit_input)"
  [ "$status" -eq 2 ]
  [[ "$output" == *"jq is not installed"* ]]
  rm -rf "$p"
}

@test "BLITZ_GUARD_FAIL_OPEN=1 lets unreadable input through" {
  BLITZ_GUARD_FAIL_OPEN=1 assert_allows "pre-commit-validate.sh" 'not json at all'
}

@test "hooks.json wires it with onFailure: block" {
  run jq -r '[.hooks.PreToolUse[].hooks[] | select(.command | endswith("pre-commit-validate.sh")) | .onFailure] | unique | join(",")' "$HOOKS_DIR/../hooks.json"
  [ "$status" -eq 0 ]
  [ "$output" = "block" ]
}

# oversized_loop_md <dir>: a skills/_shared/loop.md over its 9500 B cap, with its
# reference sibling so only the cap can fire.
oversized_loop_md() {
  mkdir -p "$1/skills/_shared"
  head -c 10059 /dev/zero | tr '\0' x > "$1/skills/_shared/loop.md"
  printf 'loop.reference.md\n' >> "$1/skills/_shared/loop.md"
  : > "$1/skills/_shared/loop.reference.md"
}

@test "a consumer commit ignores the installed plugin's own protocol caps" {
  local install; install="$(mktemp -d)"
  oversized_loop_md "$install"
  printf 'hello\n' > a.txt; git add a.txt
  CLAUDE_PLUGIN_ROOT="$install" assert_allows "pre-commit-validate.sh" "$(commit_input)"
  rm -rf "$install"
}

@test "a commit in the blitz repo itself still enforces the loop.md cap" {
  printf '{"name":"blitz","version":"0.0.0"}\n' > .claude-plugin/plugin.json
  oversized_loop_md "$PWD"
  git add -A
  run_hook "pre-commit-validate.sh" "$(commit_input)"
  [ "$status" -eq 2 ]
  [[ "$output" == *"loop.md is"*"over its 9500B contract cap"* ]]
}

# blitz_protocol_tree <dir> <agents-line>: a blitz-shaped tree that passes the
# caps and reference-sibling checks, with the real check-section-refs.sh, so only
# the section-reference gate can fire. <agents-line> goes into agents.md, and
# §11.1 exists only in agents.reference.md.
blitz_protocol_tree() {
  local d="$1" n
  mkdir -p "$d/skills/_shared" "$d/scripts" "$d/hooks/scripts"
  printf '{"name":"blitz","version":"0.0.0"}\n' > "$d/.claude-plugin/plugin.json"
  cp "$HOOKS_DIR/../../scripts/check-section-refs.sh" "$d/scripts/"
  chmod +x "$d/scripts/check-section-refs.sh"
  : > "$d/README.md"; : > "$d/SECURITY.md"; : > "$d/hooks/scripts/README.md"
  for n in loop agents quality sessions security output; do
    printf '# %s\n\n## 1. Head\n\nDetail: [%s.reference.md](%s.reference.md).\n' "$n" "$n" "$n" > "$d/skills/_shared/$n.md"
    printf '# %s reference\n\n## 11. Tail\n\n### 11.1 Detail\n\nText.\n' "$n" > "$d/skills/_shared/$n.reference.md"
  done
  printf '%s\n' "$2" >> "$d/skills/_shared/agents.md"
}

@test "a blitz commit with a bare section citation that resolves only in the reference is blocked" {
  blitz_protocol_tree "$PWD" 'Kept out for the same reason (§11.1).'
  git add -A
  run_hook "pre-commit-validate.sh" "$(commit_input)"
  [ "$status" -eq 2 ]
  [[ "$output" == *"bare §11 resolves only in agents.reference.md"* ]]
  [[ "$output" == *"unresolved section citation"* ]]
}

@test "a blitz commit whose section citation links the reference is allowed" {
  blitz_protocol_tree "$PWD" 'Kept out for the same reason ([agents.reference.md](agents.reference.md) §11.1).'
  git add -A
  assert_allows "pre-commit-validate.sh" "$(commit_input)"
}
