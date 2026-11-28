---
result: PASS
ts: 2026-11-28T17:50:49Z
ref: 30d15ec019f27a3cec9729eb72d056d99adf679b
scope: plan
plan: submission-fixes
---

# Check: submission-fixes

**Result:** PASS · **Base:** 1427c41 · **Files:** 53 · **LOC:** +2424 / -481

## Summary

Critic returned LGTM: no reject-authority finding, all 18 in-scope tasks verify, all 18 held-out checks pass, all seven spec outcomes hold on the tracked tree. The P2 from the previous check (mailbox line count) is fixed by T-018 and the two base-level launchers are removed by T-019. Only P3 advisory findings remain. Three items cannot be verified locally; spec.md §Verification assigns them to manual steps after the push.

## Gates

| Gate | Result | Note |
|---|---|---|
| typecheck | skipped | no detected stack |
| lint | skipped | no detected stack |
| tests | pass | `scripts/ci-local.sh` at ec8fc39: all gates passed; two doc-only edits since (30d15ec), with skill, link and scan validators re-run green. Cisco skill-scanner gate skipped locally (tool not installed) |
| build | skipped | no detected stack |

## Tasks (plan scope)

| Task | Status | Verify |
|---|---|---|
| T-001 to T-004, T-006 to T-019 | done | `tasks.sh verify` PASS at this ref (main thread and critic) |
| T-005 | blocked hard_spec | descoped by ruling; `cross_session_messaging` floor backs `SendMessage` |

## Held-out checks (critic-authored, plan scope)

18 of 18 ok. The first broad checks for T-007 and T-008 matched only false positives (endpoint comments, PII lists); the narrowed checks pass.

## Cannot verify (manual, per spec.md §Verification)

- Live Playwright MCP cookie restore for `ui-audit` storage state (needs a real app and an MCP session).
- The directory scanner's verdict on 3.16.1 (needs a push and **Check for new commits**).
- `find -mmin` and `realpath -e` behaviour on BSD/macOS.

## Findings

### Critical (blocks)

LGTM

### Major

LGTM

### Minor

- `hooks/scripts/_lib/common.sh:375-377`: P3 when the remainder file cannot be written after the cap is hit, the source files are kept whole, so lines already printed print again later. Needs an I/O failure; a duplicate, not a loss.
- `hooks/scripts/_lib/common.sh:339,346`: P3 a source file with no final newline has its last line joined to the next file's first line when the remainder is concatenated; the two messages print as one line and may be cut at 200 chars. `blitz_mailbox_send` always ends lines with a newline.
- `hooks/scripts/_lib/common.sh:336`: P3 the remainder temp name is guessable and opened for append. Needs a same-user writer in the mailbox directory. Not reproduced.
- `skills/perf-profile/references/main.md:68,73`: P3 `npx webpack-bundle-analyzer` and `npx vue-cli-service` remain, guarded as the target project's own tools. Outside the spec; the directory scan may match them.
- `hooks/tests/skill-scan.bats:74`: P3 the scanner's own fixture holds literal pinned launcher lines to test the launcher rule. Outside the spec; the directory scan may match them.
- `hooks/tests/critic-external.bats:340-370`: P3 mid-test `! grep` lines cannot fail a bats test. Predates this plan.
- Carried from the previous check, unchanged: concurrent-drain duplicate of an idle mailbox, unanchored leftover glob, cookie filter accepting a public-suffix parent domain (all P3, not reproduced).

### Info

- Mailbox lines are delivered on the next `/blitz:*` command or session start, not on any prompt. Chosen in `plan.md`, documented in `sessions.reference.md`.
- `npx license-checker` in `dep-health` and the codemod rows in `migrate` are exempt by the spec.

## Auto-fix (`--fix`)

- Applied (commit 30d15ec): CHANGELOG 3.16.1 now records `BLITZ_MAILBOX_MAX_LINES` and its list is no longer broken by a blank line; `skills/perf-profile/SKILL.md` Safety Rule 2 no longer contradicts the build-runner steps.
- Not auto-fixed by rule (logic): the three drain P3s above.

## Ratchet

Skipped: no `docs/sweeps/ratchet.json` in this repo and no stack resolves a metric.

## Critic

LGTM (derived: zero confirmed reject-authority findings; `held_out[]` covers all 18 tasks).

## Security posture

Clean: `startup-validate.sh --strict` exit 0, supply-chain scan passed, `SECRET_RX` byte-identical to base.

## Automation coverage

Deterministic registry lane: 19 selected, 15 ran, 14 pass, 1 counter at zero, 0 finding, 0 error; 4 rows are descriptions without a runnable command. e2e_coverage: skipped_unavailable (no rendered surface). Recommendation: needs-human-review. Not auto-verified: whether the directory's scanner accepts the result, and the `ui-audit` storage-state flow against a real app.

## Before merge

- Push, then select **Check for new commits** on the plugin's directory page and read the Findings tab.

## Later

- One manual `ui-audit` role run with a storage-state file.
- If the directory flags a launcher again: `skills/perf-profile/references/main.md`, `hooks/tests/skill-scan.bats`, `dep-health`, `migrate`.
- Replace mid-test `! grep` in `critic-external.bats` with assertions that can fail.
