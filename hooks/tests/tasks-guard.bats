#!/usr/bin/env bats
# Tests for hooks/scripts/tasks-guard.sh (PreToolUse: tasks.json is written only by scripts/tasks.sh)
load '_helpers'

setup()    { command -v jq >/dev/null || skip "jq not installed"; setup_fake_repo; }
teardown() { teardown_fake_repo; }

@test "blocks Write to a plan's tasks.json" {
  assert_blocks "tasks-guard.sh" "$(fake_edit_input "$FAKE_REPO/docs/plans/demo/tasks.json" Write)"
}

@test "blocks Edit to a plan's tasks.json" {
  assert_blocks "tasks-guard.sh" "$(fake_edit_input "docs/plans/demo/tasks.json" Edit)"
}

@test "allows edits to spec.md and progress.md" {
  assert_allows "tasks-guard.sh" "$(fake_edit_input "docs/plans/demo/spec.md" Edit)"
  assert_allows "tasks-guard.sh" "$(fake_edit_input "docs/plans/demo/progress.md" Write)"
}

@test "blocks shell redirection and sed -i into tasks.json" {
  assert_blocks "tasks-guard.sh" "$(fake_tool_input "jq '.tasks[0].passes=true' docs/plans/demo/tasks.json > docs/plans/demo/tasks.json")"
  assert_blocks "tasks-guard.sh" "$(fake_tool_input "sed -i 's/false/true/' docs/plans/demo/tasks.json")"
  assert_blocks "tasks-guard.sh" "$(fake_tool_input "cp /tmp/x docs/plans/demo/tasks.json")"
}

@test "allows reads and the canonical writer" {
  assert_allows "tasks-guard.sh" "$(fake_tool_input "cat docs/plans/demo/tasks.json")"
  assert_allows "tasks-guard.sh" "$(fake_tool_input "jq '.tasks' docs/plans/demo/tasks.json")"
  assert_allows "tasks-guard.sh" "$(fake_tool_input "bash scripts/tasks.sh verify demo T-001")"
}

@test "BLITZ_TASKS_GUARD_OFF=1 disables the guard" {
  BLITZ_TASKS_GUARD_OFF=1 assert_allows "tasks-guard.sh" "$(fake_edit_input "docs/plans/demo/tasks.json" Write)"
}

@test "still blocks in a consumer project without .claude-plugin/ (no fail-open)" {
  # A consumer repo has no .claude-plugin/; blitz_find_root must not abort the guard.
  rm -rf "$FAKE_REPO/.claude-plugin"
  git -C "$FAKE_REPO" init -q .
  assert_blocks "tasks-guard.sh" "$(fake_edit_input "docs/plans/demo/tasks.json" Edit)"
}

# ---------------------------------------------------------------------------
# progress.md is the main thread's ledger: denied from subagent context (stdin
# agent_type set), still editable from the main conversation.
# ---------------------------------------------------------------------------

sub_edit_input() {  # sub_edit_input <path> <tool>: a Write/Edit payload from a blitz:dev subagent
  jq -n --arg fp "$1" --arg tn "$2" \
    '{tool_name:$tn,tool_input:{file_path:$fp},session_id:"test-session",agent_id:"ag1",agent_type:"blitz:dev"}'
}
sub_tool_input() {  # sub_tool_input <command>: a Bash payload from a blitz:dev subagent
  jq -n --arg cmd "$1" \
    '{tool_name:"Bash",tool_input:{command:$cmd},session_id:"test-session",agent_id:"ag1",agent_type:"blitz:dev"}'
}

@test "subagent: blocks Write, Edit and NotebookEdit to progress.md and logs the agent type" {
  assert_blocks "tasks-guard.sh" "$(sub_edit_input "$FAKE_REPO/docs/plans/demo/progress.md" Write)"
  assert_blocks "tasks-guard.sh" "$(sub_edit_input "docs/plans/demo/progress.md" Edit)"
  assert_blocks "tasks-guard.sh" "$(jq -n '{tool_name:"NotebookEdit",tool_input:{notebook_path:"docs/plans/demo/progress.md"},session_id:"t",agent_type:"blitz:dev"}')"
  [ "$(jq -r 'select(.event=="tasks_guard_block") | .detail.agent_type' .cc-sessions/activity-feed.jsonl | sort -u)" = "blitz:dev" ]
  [ "$(jq -r 'select(.event=="tasks_guard_block") | .detail.file' .cc-sessions/activity-feed.jsonl | sort -u)" = "progress.md" ]
}

@test "subagent: blocks shell writes to progress.md, allows reads and git add" {
  assert_blocks "tasks-guard.sh" "$(sub_tool_input "echo '## done' >> docs/plans/demo/progress.md")"
  assert_blocks "tasks-guard.sh" "$(sub_tool_input "sed -i 's/open/done/' docs/plans/demo/progress.md")"
  assert_blocks "tasks-guard.sh" "$(sub_tool_input "bash scripts/tasks.sh verify demo T-001 && echo ok >> docs/plans/demo/progress.md")"
  assert_allows "tasks-guard.sh" "$(sub_tool_input "tail -20 docs/plans/demo/progress.md")"
  assert_allows "tasks-guard.sh" "$(sub_tool_input "git add docs/plans/demo/progress.md")"
}

@test "main conversation (no agent_type) keeps editing progress.md" {
  assert_allows "tasks-guard.sh" "$(fake_edit_input "docs/plans/demo/progress.md" Edit)"
  assert_allows "tasks-guard.sh" "$(fake_edit_input "$FAKE_REPO/docs/plans/demo/progress.md" Write)"
  assert_allows "tasks-guard.sh" "$(fake_tool_input "echo '## done' >> docs/plans/demo/progress.md")"
}

@test "subagent: tasks.json behaviour is unchanged (writes blocked, reads and tasks.sh allowed)" {
  assert_blocks "tasks-guard.sh" "$(sub_edit_input "docs/plans/demo/tasks.json" Write)"
  assert_blocks "tasks-guard.sh" "$(sub_tool_input "cp /tmp/x docs/plans/demo/tasks.json")"
  assert_allows "tasks-guard.sh" "$(sub_tool_input "cat docs/plans/demo/tasks.json")"
  assert_allows "tasks-guard.sh" "$(sub_tool_input "bash scripts/tasks.sh verify demo T-001")"
  assert_allows "tasks-guard.sh" "$(sub_edit_input "docs/plans/demo/spec.md" Edit)"
}

# ---------------------------------------------------------------------------
# docs/sweeps/findings.jsonl is written only by scripts/findings.sh: one case per write route.
# ---------------------------------------------------------------------------

@test "findings: blocks Write and Edit" {
  assert_blocks "tasks-guard.sh" "$(fake_edit_input "$FAKE_REPO/docs/sweeps/findings.jsonl" Write)"
  assert_blocks "tasks-guard.sh" "$(fake_edit_input "docs/sweeps/findings.jsonl" Edit)"
}

@test "findings: blocks redirect >" {
  assert_blocks "tasks-guard.sh" "$(fake_tool_input "echo x > docs/sweeps/findings.jsonl")"
}

@test "findings: blocks append >>" {
  assert_blocks "tasks-guard.sh" "$(fake_tool_input "echo x >> docs/sweeps/findings.jsonl")"
}

@test "findings: blocks sed -i" {
  assert_blocks "tasks-guard.sh" "$(fake_tool_input "sed -i 's/a/b/' docs/sweeps/findings.jsonl")"
}

@test "findings: blocks tee" {
  assert_blocks "tasks-guard.sh" "$(fake_tool_input "echo x | tee docs/sweeps/findings.jsonl")"
}

@test "findings: blocks mv over the ledger" {
  assert_blocks "tasks-guard.sh" "$(fake_tool_input "mv tmp docs/sweeps/findings.jsonl")"
}

@test "findings: blocks a redirect paired with a findings.sh call" {
  assert_blocks "tasks-guard.sh" "$(fake_tool_input "bash scripts/findings.sh status; echo x > docs/sweeps/findings.jsonl")"
}

@test "findings: allows the writer and reads" {
  assert_allows "tasks-guard.sh" "$(fake_tool_input "bash scripts/findings.sh add --source s --rows r.jsonl")"
  assert_allows "tasks-guard.sh" "$(fake_tool_input "jq . docs/sweeps/findings.jsonl")"
}

@test "findings: blocks bypass spellings (cd, dd, install, rsync, perl, .., //, variable, ln, git checkout)" {
  local c
  for c in \
    'cd docs/sweeps && echo x > findings.jsonl' \
    'cd docs/sweeps; echo x >> findings.jsonl' \
    'dd of=docs/sweeps/findings.jsonl if=/tmp/x' \
    'install /tmp/x docs/sweeps/findings.jsonl' \
    'rsync /tmp/x docs/sweeps/findings.jsonl' \
    'perl -i -pe s/a/b/ docs/sweeps/findings.jsonl' \
    'jq . a > docs/sweeps/../sweeps/findings.jsonl' \
    'echo x > docs//sweeps/findings.jsonl' \
    'F=findings.jsonl; echo x > docs/sweeps/$F' \
    'ln -s docs/sweeps/findings.jsonl /tmp/l; echo x > /tmp/l' \
    'git checkout docs/sweeps/findings.jsonl'; do
    assert_blocks "tasks-guard.sh" "$(fake_tool_input "$c")"
  done
}

@test "findings: blocks Write with a non-canonical path" {
  assert_blocks "tasks-guard.sh" "$(fake_edit_input "docs//sweeps/findings.jsonl" Write)"
  assert_blocks "tasks-guard.sh" "$(fake_edit_input "docs/x/../sweeps/./findings.jsonl" Edit)"
}

@test "findings: allows git add/commit and a read piped to a redirect elsewhere" {
  assert_allows "tasks-guard.sh" "$(fake_tool_input "jq -c . docs/sweeps/findings.jsonl")"
  assert_allows "tasks-guard.sh" "$(fake_tool_input "git add docs/sweeps/findings.jsonl")"
  assert_allows "tasks-guard.sh" "$(fake_tool_input "git commit -m x docs/sweeps/findings.jsonl")"
  assert_allows "tasks-guard.sh" "$(fake_tool_input "cat docs/sweeps/findings.jsonl | jq -c . > /tmp/out")"
}

@test "findings: BLITZ_TASKS_GUARD_OFF=1 allows a Write" {
  BLITZ_TASKS_GUARD_OFF=1 assert_allows "tasks-guard.sh" "$(fake_edit_input "docs/sweeps/findings.jsonl" Write)"
}

@test "findings: allows commands naming only look-alike files or read-only ledger checks" {
  assert_allows "tasks-guard.sh" "$(fake_tool_input 'WORKER_OUT="${SESSION_TMP_DIR}/heuristic-color-findings.jsonl"')"
  assert_allows "tasks-guard.sh" "$(fake_tool_input 'cat > /tmp/s/heuristic-color-findings.jsonl <<EOF')"
  assert_allows "tasks-guard.sh" "$(fake_tool_input 'jq -c . /tmp/run/heuristic-a11y-findings.jsonl > /tmp/merged.jsonl')"
  assert_allows "tasks-guard.sh" "$(fake_tool_input 'ls docs/sweeps/findings.jsonl')"
  assert_allows "tasks-guard.sh" "$(fake_tool_input 'test -f docs/sweeps/findings.jsonl')"
}

@test "findings: blocks obfuscated names and directory-level git or write routes" {
  assert_blocks "tasks-guard.sh" "$(fake_tool_input 'mv /tmp/x docs/sweeps/findings.json""l')"
  assert_blocks "tasks-guard.sh" "$(fake_tool_input 'echo x >> docs/sweeps/findings\.jsonl')"
  assert_blocks "tasks-guard.sh" "$(fake_tool_input 'git checkout HEAD~1 -- docs/sweeps/')"
  assert_blocks "tasks-guard.sh" "$(fake_tool_input 'git restore docs/sweeps')"
}

@test "findings: other docs/sweeps files (ratchet.json) keep tmp + mv and git restore" {
  assert_allows "tasks-guard.sh" "$(fake_tool_input 'jq . docs/sweeps/ratchet.json > /tmp/r && mv /tmp/r docs/sweeps/ratchet.json')"
  assert_allows "tasks-guard.sh" "$(fake_tool_input 'git restore docs/sweeps/ratchet.json')"
  assert_blocks "tasks-guard.sh" "$(fake_tool_input 'git restore docs/sweeps/findings.jsonl')"
  assert_blocks "tasks-guard.sh" "$(fake_tool_input 'rm docs/sweeps/findings.jsonl')"
}

# ---------------------------------------------------------------------------
# goals.jsonl (scripts/goals.sh only) and holdout.json (tasks.sh holdout only;
# hidden from builder subagents).
# ---------------------------------------------------------------------------

critic_tool_input() {  # a Bash payload from a blitz:critic subagent
  jq -n --arg cmd "$1" '{tool_name:"Bash",tool_input:{command:$cmd},session_id:"test-session",agent_id:"ag2",agent_type:"blitz:critic"}'
}

@test "goals.jsonl: blocks Write/Edit and shell writes; allows goals.sh and reads" {
  assert_blocks "tasks-guard.sh" "$(fake_edit_input "$FAKE_REPO/docs/plans/goals.jsonl" Write)"
  assert_blocks "tasks-guard.sh" "$(fake_edit_input "docs/plans/goals.jsonl" Edit)"
  assert_blocks "tasks-guard.sh" "$(fake_tool_input "echo '{}' >> docs/plans/goals.jsonl")"
  assert_blocks "tasks-guard.sh" "$(fake_tool_input "sed -i 's/pending/done/' docs/plans/goals.jsonl")"
  assert_blocks "tasks-guard.sh" "$(fake_tool_input "bash scripts/goals.sh list; echo x > docs/plans/goals.jsonl")"
  assert_allows "tasks-guard.sh" "$(fake_tool_input "bash scripts/goals.sh set G-001 status=done")"
  assert_allows "tasks-guard.sh" "$(fake_tool_input "jq -c . docs/plans/goals.jsonl")"
}

@test "holdout.json: blocks every non-script write from any context" {
  assert_blocks "tasks-guard.sh" "$(fake_edit_input "docs/plans/demo/holdout.json" Write)"
  assert_blocks "tasks-guard.sh" "$(fake_tool_input "echo '[]' > docs/plans/demo/holdout.json")"
  assert_blocks "tasks-guard.sh" "$(fake_tool_input "rm docs/plans/demo/holdout.json")"
  assert_allows "tasks-guard.sh" "$(fake_tool_input "cat docs/plans/demo/holdout.json")"
}

@test "plan-defaults.json: blocks file-tool and shell writes; allows plan-defaults.sh and reads" {
  assert_blocks "tasks-guard.sh" "$(fake_edit_input "$FAKE_REPO/docs/solutions/plan-defaults.json" Write)"
  assert_blocks "tasks-guard.sh" "$(fake_edit_input "docs/solutions/plan-defaults.json" Edit)"
  assert_blocks "tasks-guard.sh" "$(fake_tool_input "echo '{}' > docs/solutions/plan-defaults.json")"
  assert_blocks "tasks-guard.sh" "$(fake_tool_input "sed -i 's/deep/fast/' docs/solutions/plan-defaults.json")"
  assert_blocks "tasks-guard.sh" "$(fake_tool_input "bash scripts/plan-defaults.sh build; rm docs/solutions/plan-defaults.json")"
  assert_allows "tasks-guard.sh" "$(fake_tool_input "bash scripts/plan-defaults.sh build")"
  assert_allows "tasks-guard.sh" "$(fake_tool_input "jq . docs/solutions/plan-defaults.json")"
  assert_allows "tasks-guard.sh" "$(fake_edit_input "docs/solutions/plan-defaults.json" Read)"
  assert_allows "tasks-guard.sh" "$(fake_edit_input "docs/solutions/auth-pitfall.md" Write)"
}

@test "holdout.json: a dev or test-writer subagent may not read it; the critic and main thread may" {
  assert_blocks "tasks-guard.sh" "$(sub_edit_input "$FAKE_REPO/docs/plans/demo/holdout.json" Read)"
  assert_blocks "tasks-guard.sh" "$(sub_tool_input "cat docs/plans/demo/holdout.json")"
  assert_blocks "tasks-guard.sh" "$(jq -n '{tool_name:"Read",tool_input:{file_path:"docs/plans/demo/holdout.json"},session_id:"t",agent_type:"blitz:test-writer"}')"
  assert_allows "tasks-guard.sh" "$(critic_tool_input "cat docs/plans/demo/holdout.json")"
  assert_allows "tasks-guard.sh" "$(fake_edit_input "docs/plans/demo/holdout.json" Read)"
}

@test "Read never trips the write guards (tasks.json, progress.md, findings.jsonl)" {
  assert_allows "tasks-guard.sh" "$(fake_edit_input "docs/plans/demo/tasks.json" Read)"
  assert_allows "tasks-guard.sh" "$(sub_edit_input "docs/plans/demo/progress.md" Read)"
  assert_allows "tasks-guard.sh" "$(fake_edit_input "docs/sweeps/findings.jsonl" Read)"
}

@test "holdout: a builder subagent may not run tasks.sh holdout; the main thread may" {
  assert_blocks "tasks-guard.sh" "$(sub_tool_input "bash scripts/tasks.sh holdout demo --run")"
  assert_allows "tasks-guard.sh" "$(fake_tool_input "bash scripts/tasks.sh holdout demo --run")"
  assert_allows "tasks-guard.sh" "$(sub_tool_input "bash scripts/tasks.sh verify demo T-001")"
}

# --- check-registry.json read guard ------------------------------------------

reg_read() {  # reg_read <path> [limit] [agent_type]
  jq -n --arg fp "$1" --arg lim "${2:-}" --arg at "${3:-}" \
    '{tool_name:"Read",tool_input:({file_path:$fp} + (if $lim == "" then {} else {limit:($lim|tonumber)} end)),session_id:"test-session"}
     + (if $at == "" then {} else {agent_id:"ag1",agent_type:$at} end)'
}

@test "a whole Read of check-registry.json is blocked, main thread and subagent" {
  run bash "$HOOKS_DIR/tasks-guard.sh" <<<"$(reg_read /plugins/blitz/skills/_shared/check-registry.json)"
  [ "$status" -eq 2 ]
  [[ "$output" == *"query it with jq"* ]]
  assert_blocks "tasks-guard.sh" "$(reg_read skills/_shared/check-registry.json '' blitz:critic)"
}

@test "a ranged Read of check-registry.json passes; an oversized range is blocked" {
  assert_allows "tasks-guard.sh" "$(reg_read skills/_shared/check-registry.json 200)"
  assert_blocks "tasks-guard.sh" "$(reg_read skills/_shared/check-registry.json 5000)"
  BLITZ_REGISTRY_READ_LINES=6000 assert_allows "tasks-guard.sh" "$(reg_read skills/_shared/check-registry.json 5000)"
}

@test "other JSON reads pass, and the guard switch turns the registry rule off" {
  assert_allows "tasks-guard.sh" "$(reg_read templates/toolchain.default.json)"
  assert_allows "tasks-guard.sh" "$(reg_read docs/my-check-registry.json.bak)"
  BLITZ_TASKS_GUARD_OFF=1 assert_allows "tasks-guard.sh" "$(reg_read skills/_shared/check-registry.json)"
}
