---
status: active
priority: P2
created: 2026-11-28
ship: manual
---
# Directory residual fixes (3.16.2)

## Goal
The plugin directory refused v3.16.1 (`d9a5364`) because the organization is not Verified. A Verified request is open (CASE-F41E6AF2, 2026-11-28). Four of the portal's findings carry a separate instruction for Verified organizations and are expected to remain after verification. Only one of them maps to known files: eleven skills pre-approve and inject `scripts/detect-stack.sh` run directly, where the portal's accepted form runs a plugin script through `bash`. Ship 3.16.2 with that one fixed and guarded, and leave the other three until the portal names their files.

## Outcomes
- No skill or agent pre-approves a plugin script run directly; all eleven stack-detecting skills grant and inject `bash ${CLAUDE_PLUGIN_ROOT}/scripts/detect-stack.sh`  → T-002
- The skill validator refuses a `Bash(${CLAUDE_PLUGIN_ROOT}/...)` grant, and the skill scanner refuses an inline line that runs a plugin script without `bash`, so the old form cannot return  → T-001, T-003, T-004
- The authoring contract, the script's own header and the `doctor` reference show the `bash` form  → T-005
- Version is 3.16.2 in `plugin.json` and `marketplace.json`, CHANGELOG has a 3.16.2 section, and `scripts/ci-local.sh` passes  → T-006

## Out of scope
- The credential finding. The only candidate is `${{ secrets.ANTHROPIC_API_KEY }}` in `templates/blitz-check.yml`; replacing it with a literal placeholder would steer users toward pasting a key into a workflow file. Waits for a file name.
- The downloads-code finding. About 170 lines outside `docs/` match a launcher or install pattern (137 `npx`), including `templates/toolchain.default.json`. Waits for a file name.
- The "remove the # or ; after the arrow" finding. The line is not identified.
- The nine tier findings (hooks, language servers, inline shell, workflow scripts, file types, frontmatter keys, manifest fields). They are cleared by Verified status, not by an edit.
- `git` and `date` grants (`Bash(git status *)` and similar). They already match the portal's example of a specific command.
- `tools:` lines in `agents/*.md`.
- Pushing, **Check for new commits**, the draft validation, and anything on the Verified case: done by the maintainer.
- `mods/blitz-guard`.

## Assumptions
- The portal counts `Bash(${CLAUDE_PLUGIN_ROOT}/scripts/detect-stack.sh)` as broad. Its text says a script "run by another interpreter or directly" can count as broad; no finding names the file.
- `Bash(bash ${CLAUDE_PLUGIN_ROOT}/scripts/detect-stack.sh *)` pre-approves the injected command, which has no arguments. Seven skills already use this shape for `tasks.sh`, always with arguments, so the no-argument case is checked by hand (see Verification).
- A patch release is wanted for a grant change that users can see in the permission prompt.
- Scope was chosen by the maintainer on 2026-11-28: the certain fix only.

## Verification
- `bash /home/lasswellt/.claude/plugins/cache/blitz/blitz/3.16.0/scripts/tasks.sh verify directory-residual-fixes <id>` per task; `/blitz:check --scope plan directory-residual-fixes` before ship
- Manual, after T-002: in a fresh session run `/blitz:research --codebase "where is detect-stack.sh called"` and confirm the Project Context block is filled with no permission prompt.
- Manual, by the maintainer: start a new submission from the same repository, folder and branch in the portal, validate it without submitting, and record the file each finding names in `progress.md`. Those names scope the follow-up tasks for the three findings left out here.
- Manual: pushing 3.16.2 replaces the refused version and ends the option to appeal `d9a5364`.
