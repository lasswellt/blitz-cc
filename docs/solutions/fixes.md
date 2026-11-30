---
title: Registry rows need a self-test of their exit contract, and a 30-turn reject critic cannot cover a 10-task plan
date: 2026-11-30
tags: [check-registry, critic, guards, inbox, tasks-sh, loop]
stack: [bash, jq]
files: [skills/_shared/check-registry.json, hooks/scripts/block-destructive-git.sh, hooks/scripts/heartbeat.sh, scripts/tasks.sh, scripts/next-state.sh, scripts/check-section-refs.sh, hooks/scripts/skill-frontmatter-validate.sh]
symptoms: ["det-01 never fires", "reject critic MISSING after maxTurns", "inbox line lost on concurrent append", "check keeps filing the same advisory task", "force-push allowed through a quoted separator"]
plan: fixes
---

## Symptom
The plan fixed ten defects found by the owed-cleanups dogfood run. Its plan-scope check needed four fix rounds:
- The first reject critic over all ten tasks hit its 30-turn limit and replied nothing (MISSING).
- Split critics then confirmed regressions: concurrent inbox appends were lost during the heartbeat rewrite, the check-filed task cycle had no real bound, and the force-push guard's "stay inside one command" bound could be bypassed through quoted separators, redirections and substitutions.
- The plan closed CONDITIONAL on 2026-10-12. It was archived by owner ruling on 2026-11-30, after later plans had reworked the same areas.

## Root cause
- `det-01` and `check:test-tamper` had exit codes inverted against their `detection.exit` contract, so det-01 could never fire. Nothing tests a registry row against its own contract.
- A guard that tries to bound a match to "one command" with a character-class regex (`[^;&|]*`) is a deny-list over shell syntax. Every quote, redirect and expansion form becomes a bypass.
- Rewriting the inbox file in place with no lock drops lines appended between the read and the write.
- A check that files advisories as tasks, with no title dedupe or per-plan cap, refiles them on every run.
- A single 30-turn critic doing verify[] plus held-out checks for ten tasks runs out of turns before it replies.

## Fix
- Registry rows were rewritten and self-tested in scratch repos. `CHANGED` falls back to `git diff BASE...HEAD` when check does not export it.
- The force-push guard was redesigned to fail closed: the base rule is unbounded, and an exception applies only across a clear unquoted command break, disabled by any substitution, expansion, heredoc or backslash-newline.
- The inbox rewrite takes a lock. `tasks.sh` dedupes check-filed titles and caps them per plan (`BLITZ_CHECK_TASK_CAP`).
- The reject critic is split into two (T-001..T-005, T-006..T-010) and both must LGTM.

## Verify command
`PATH="$HOME/.local/share/mise/installs/node/24/bin:$PATH" bats hooks/tests/block-destructive-git.bats hooks/tests/heartbeat.bats hooks/tests/tasks.bats hooks/tests/check-registry-validate.bats`

## Pitfalls
- When adding or changing a registry row, run it once against a fixture that must hit and once against one that must not, and read the exit code against `detection.exit`.
- Don't bound a guard's match with a regex character class over shell syntax. Fail closed and allow-list the exception (see `docs/solutions/directory-residual-fixes.md`).
- Any skill that rewrites a shared append-only file must lock it.
- Split a reject critic past about five tasks, and tell it to reserve its last turns for the reply.
- A plan left CONDITIONAL with nothing open blocks `next --loop` for weeks. Close it by ruling in the same session once the advisories are judged.

## Related files
- skills/_shared/check-registry.json: det-01, check:test-tamper exit contracts
- hooks/scripts/block-destructive-git.sh: fail-closed force-push rule
- hooks/scripts/heartbeat.sh: inbox lock
- scripts/tasks.sh: check-filed dedupe and cap
