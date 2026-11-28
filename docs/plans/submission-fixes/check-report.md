---
result: CONDITIONAL
ts: 2026-11-28T16:30:09Z
ref: 3aaa80e88e2f5da4ef3b9a09226084a39c23ab37
scope: plan
plan: submission-fixes
---

# Check: submission-fixes

**Result:** CONDITIONAL · **Base:** 1427c41 · **Files:** 51 · **LOC:** +2151 / -473

## Summary

Critic returned LGTM: no reject-authority finding, all 16 in-scope tasks verify, all 16 held-out checks pass, all six spec outcomes hold on the tracked tree. The previous FAIL (Stryker install command) is fixed. The result is CONDITIONAL, not PASS, because one P2 advisory finding remains (mailbox drain has no cap on line count, carried as T-018) and two items cannot be verified without a live run.

## Gates

| Gate | Result | Note |
|---|---|---|
| typecheck | skipped | no detected stack |
| lint | skipped | no detected stack |
| tests | pass | `scripts/ci-local.sh` at this ref: all gates passed; Cisco skill-scanner gate skipped locally (tool not installed) |
| build | skipped | no detected stack |

## Tasks (plan scope)

| Task | Status | Verify |
|---|---|---|
| T-001 to T-004, T-006 to T-017 | done | `tasks.sh verify` PASS at this ref (main thread and critic) |
| T-005 | blocked hard_spec | descoped by ruling; `cross_session_messaging` floor backs `SendMessage` |
| T-018 | open | added by this check (`origin: check`) |

## Held-out checks (critic-authored, plan scope)

16 of 16 ok. Three needed a second run: the first T-004 and T-013 checks were wrong as written, and the first T-017 check matched only the spec-exempt `.github/workflows/ci.yml`.

## Cannot verify

- Live Playwright MCP cookie restore for `ui-audit` storage state (needs a real app and an MCP session).
- The directory scanner's verdict on 3.16.1 (needs a push and **Check for new commits**).
- `find -mmin` and `realpath -e` behaviour on BSD/macOS.

## Findings

### Critical (blocks)

LGTM

### Major

- `hooks/scripts/_lib/common.sh:291-330`: P2 `blitz_mailbox_drain` caps line length at 200 chars but not line count; a large mailbox floods hook context and slows the hook. Cap lines per drain and keep the remainder pending (T-018). Source: security survey, critic (advisory: hardening, needs a known session id).

### Minor

- `hooks/tests/fixtures/ui-audit/run-fixture.sh:57`, `skills/perf-profile/SKILL.md:230,258`: P3 package launchers present at base (`npx --yes http-server@14.1.1`, `npx lighthouse`). Outside spec outcome 4, which covers registry rows; the directory scan may still match them.
- `hooks/tests/critic-external.bats:340-370`: P3 mid-test `! grep` lines cannot fail a bats test. Pattern predates this plan; the `.redacted == 8` count is the working assertion.
- `hooks/scripts/_lib/common.sh:300-305`: P3 `mv` keeps the mailbox mtime, so two drains of one session running at once can both print a mailbox idle for over a minute. Duplicate, not loss. Not reproduced.
- `hooks/scripts/_lib/common.sh:315`: P3 the comment says every control character is removed; Unicode control and format characters (U+0085, U+2028) pass. Folded into T-018.
- `hooks/scripts/_lib/common.sh:299`: P3 leftover glob is not anchored; a session id containing `.drain.` would match another session's leftovers. Needs a crafted id.
- `skills/ui-audit/references/main.md:584`: P3 cookie domain filter accepts a public-suffix parent domain. Unconfirmed.

### Info

- Mailbox lines are delivered on the next `/blitz:*` command or session start, not on any prompt. Chosen in `plan.md`, documented in `sessions.reference.md`.
- `npx license-checker` in `dep-health` and the codemod rows in `migrate` are exempt by the spec.

## Auto-fix (`--fix`)

- Applied: none. Removed one empty stray file this run created in the repo root.
- Not auto-fixed by rule (logic, security): the mailbox line cap, carried as T-018.

## Ratchet

Skipped: no `docs/sweeps/ratchet.json` in this repo and no stack resolves a metric.

## Critic

LGTM (derived: zero confirmed reject-authority findings; `held_out[]` covers all 16 tasks).

## Security posture

Clean: `startup-validate.sh --strict` exit 0, supply-chain scan gate passed, `SECRET_RX` byte-identical to base.

## Automation coverage

Deterministic registry lane: 19 selected, 15 ran, 14 pass, 1 counter at zero, 0 finding, 0 error; 4 rows are descriptions without a runnable command. e2e_coverage: skipped_unavailable (no rendered surface). Recommendation: needs-human-review. Not auto-verified: whether the directory's scanner accepts the result, and the `ui-audit` storage-state flow against a real app.

## Before merge

- Decide whether to ship with T-018 open (hardening) or build it first.
- Decide whether to remove the two base-level launchers listed under Minor before the directory re-check.

## Later

- One manual `ui-audit` role run with a storage-state file.
- Replace mid-test `! grep` with `run ! grep` or an explicit failure in `critic-external.bats`.
