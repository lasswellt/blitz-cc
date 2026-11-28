---
result: FAIL
ts: 2026-11-28T01:29:24Z
ref: f9f3df0d26482ed20bad1079d5fde104a6bd95a1
scope: plan
plan: submission-fixes
---

# Check: submission-fixes

**Result:** FAIL · **Base:** 1427c41 · **Files:** 48 · **LOC:** +1654 / -464

## Summary

Critic returned REJECT on one confirmed reject-authority finding: spec outcome 4 is not met because one shipped skill line still shows a third-party install command. Everything else the plan set out to deliver holds: all 12 in-scope tasks verify, 11 of 12 held-out checks pass, no credential variable or socket path remains, `SECRET_RX` is byte-identical, versions agree on 3.16.1. Four follow-up tasks are open (T-014 to T-017).

## Gates

| Gate | Result | Note |
|---|---|---|
| typecheck | skipped | no detected stack |
| lint | skipped | no detected stack |
| tests | pass | bats suite through `scripts/ci-local.sh`, all gates passed; Cisco skill-scanner gate skipped locally (tool not installed) |
| build | skipped | no detected stack |

## Tasks (plan scope)

| Task | Status | Verify |
|---|---|---|
| T-001 to T-004, T-006 to T-013 | done | `tasks.sh verify` PASS at this content |
| T-005 | blocked hard_spec | descoped by ruling; `cross_session_messaging` floor backs `SendMessage` |
| T-014 to T-017 | open | added by this check (`origin: check`) |

## Held-out checks (critic-authored, plan scope)

| Task | ok | Note |
|---|---|---|
| T-001 to T-011, T-013 | true | mailbox delivery once per line, other session untouched, no socket or token text, regex identical, no launcher rows, versions agree, `claude plugin validate` passed |
| T-012 | false | broad install-command grep hit `skills/check/references/main.md:294` and `scripts/ci-local.sh:51` |

## Cannot verify (survey)

- Whether a Playwright MCP session exposes a tool that can add cookies to the browser context (needs a live MCP session).
- Whether the agent running registry rows prepends the target's `node_modules/.bin` to PATH (needs an end-to-end `check --only design` run in a project with a project-local impeccable only).

## Findings

### Critical (blocks)

- `skills/check/references/main.md:294`: P1 spec outcome 4 unmet. Still shows an npm install command for Stryker, in a file T-012 edited. Reword to a pointer (T-017). Source: critic.

### Major

- `hooks/scripts/_lib/common.sh:290-303`: P2 a kill between mv and rm in `blitz_mailbox_drain` orphans the moved file; its lines are lost, contradicting "nothing is lost or duplicated" in CHANGELOG 3.16.1. Recover leftovers at drain start (T-014). Source: backend survey, critic.
- `hooks/scripts/_lib/common.sh:294-295`: P2 ESC and BEL in mailbox text reach hook context; only CR and LF are stripped (T-014). Source: security survey, critic.
- `skills/ui-audit/references/main.md` § R.1: P2 `storage_state` path has no containment rule against absolute paths, `..` or symlinks (T-015). Source: security survey.
- `scripts/ci-local.sh:51`: P2 still shows a pipx install command while CHANGELOG says the file was cleaned (T-017). Source: critic.
- `hooks/tests/critic-external.bats:333,336,366,368`: P2 det-07, fake AWS-key-shaped literal and a URL with user:password in a test fixture; present at base (T-016). Source: registry.

### Minor

- `skills/ui-audit/references/main.md` § R.3: P3 restore step does not say cookies are passed as data or filtered to the base URL's host (T-015).
- `skills/ui-audit/references/main.md` § R.6: P3 previous role's HttpOnly cookies can persist; the § R.5 sentinel is the only guard. Unconfirmed.
- `scripts/design/preflight.sh:48`: P3 `semantic=OK` without `bin=` when impeccable resolves from a hoisted `node_modules`. Unconfirmed.
- `skills/_shared/sessions.reference.md:163`: P3 says `next --loop` checks for a `halt` mailbox line; no such read exists.

### Info

- Mailbox lines are delivered on the next `/blitz:*` command or session start, not on any prompt. Documented and deliberate.
- `npx tsc`, `npx vitest`, `npx stryker` remain in skill text as the target project's own runners; outside outcome 4.
- Dropped after FP-verification: "`.auth/` not gitignored" (it is the target project's ignore file, covered by the § R.4 instruction).

## Auto-fix (`--fix`)

- Applied: `hooks/hooks.json:234` Stop hook status text no longer mentions the mailbox (commit f9f3df0).
- Not auto-fixed by rule (logic, security, spec): everything under Critical and Major; carried as T-014 to T-017.

## Ratchet

Skipped: no `docs/sweeps/ratchet.json` in this repo and no stack resolves a metric.

## Critic

REJECT (derived: one confirmed reject-authority finding). The first critic exhausted its turn limit without a reply; one re-spawn with the same inputs produced this verdict.

## Security posture

Clean: registry schema valid, `startup-validate.sh --strict` exit 0, no pre-trust execution in hook scripts.

## Automation coverage

Deterministic registry lane: 15 ran, 13 pass, 1 counter at zero, 1 finding, 0 error; 4 selected rows are descriptions without a runnable command. e2e_coverage: skipped_unavailable (no rendered surface). Recommendation: needs-human-review. Not auto-verified: whether the directory's own scanner accepts the result, and the `ui-audit` storage-state flow against a real app.

## Before merge

- Build T-017, then T-014, T-015, T-016; re-run this check.
- Do not push before then: the directory re-checks the tracked branch on each new commit.

## Later

- One manual `ui-audit` role run with a storage-state file.
