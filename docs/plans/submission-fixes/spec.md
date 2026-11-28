---
status: active
priority: P1
created: 2026-11-28
ship: manual
---
# Directory submission fixes (3.16.1)

## Goal
The plugin directory's automatic policy check refused blitz v3.16.0 (`1427c41`) with "Uses a credential from the user's machine", plus findings about downloaded code and install commands. Ship 3.16.1 with every read or naming of a machine credential removed, and every launcher or install command the check can match reworded or removed, so the next check of the tracked branch can pass.

## Outcomes
- No tracked file outside `docs/` and `CHANGELOG*` reads or names `CLAUDE_CODE_MESSAGING_TOKEN`, names `AUDIT_<ROLE>_PASS`, or references `count-tokens`  → T-003, T-004, T-006, T-007, T-008, T-013
- Mailbox lines still reach their session: printed as hook context on the next prompt and at session start, then cleared, with nothing lost or duplicated  → T-001, T-002, T-003, T-004, T-005
- `ui-audit` role mode signs in from a per-role storage-state file and skips roles without one; no password passes through the skill  → T-008
- No shipped manifest, hook message, agent or skill shows an install command for a third-party tool, and no registry row runs a package launcher  → T-002, T-009, T-010, T-011, T-012
- Neither `hooks/tests/fixtures/ui-audit/run-fixture.sh` nor the Lighthouse fallback in `skills/perf-profile/SKILL.md` runs a package launcher (added 2026-11-28 on the maintainer's instruction)  → T-019
- `hooks/scripts/critic-external.sh` contains no whitespace-free word longer than 200 characters  → T-009
- Version is 3.16.1 in `plugin.json` and `marketplace.json`, CHANGELOG carries a migration note, and `scripts/ci-local.sh` passes  → T-013

## Out of scope
- Pushing, selecting **Check for new commits**, or appealing: done by the maintainer after `/blitz:check`.
- Moving the plugin into a subfolder to shrink the scanned tree (held as fallback if 3.16.1 is refused).
- `${{ secrets.ANTHROPIC_API_KEY }}` in `.github/workflows/ci.yml` (evals job) and `templates/blitz-check.yml`: repository secrets, not machine credentials.
- Embedded `python3` in validator hooks: a review hold in the checklist, not a block.
- Historic strings in `docs/` and `CHANGELOG*.md` entries for earlier versions.
- `mods/blitz-guard`.

## Assumptions
- The portal's Findings tab was not available; the four credential candidates come from the research doc's inference, so all four are fixed.
- Losing the ability to wake an idle session through the socket is acceptable (user chose next-prompt context).
- Storage-state files are created by the user outside blitz; the skill only reads the configured path (user chose storage-state).
- Generic package-manager guidance in skills that concerns the target project's own dependencies (`dep-health`, `migrate`, `security.reference.md`) is not an install command for a tool blitz needs, and stays.

## Verification
- `bash /home/lasswellt/.claude/plugins/cache/blitz/blitz/3.16.0/scripts/tasks.sh verify submission-fixes <id>` per task; `/blitz:check --scope plan submission-fixes` before ship
- Manual: after pushing, select **Check for new commits** on the plugin's directory page and read the Findings tab; if a finding names a file, record it in `progress.md`.
- Manual: in a second session, queue a mailbox line for the first, send a prompt in the first, confirm the line appears once.
