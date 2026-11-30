---
title: A descoped task left blocked hard_spec stalls the whole loop; and removals need a repo-wide sweep before tasking
date: 2026-11-30
tags: [loop, tasks-sh, escalation, compat-floor, plugin-directory, removal-sweep]
stack: [bash]
files: [.claude-plugin/compat.json, skills/_shared/security.reference.md, hooks/scripts/_lib/common.sh, skills/_shared/sessions.reference.md, hooks/tests/critic-external.bats, skills/ui-audit/SKILL.md, skills/perf-profile/SKILL.md, scripts/ci-local.sh, CHANGELOG.md]
symptoms: ["blocked task needs a human: <plan>/T-nnn (hard_spec)", "next --loop row 1 on a plan whose check is PASS", "status=done is written only by 'tasks.sh verify'", "install command still present after removal task"]
plan: submission-fixes
---

## Symptom
- After `check` PASSed, `next --loop` kept returning row 1 (LOOP_ESCALATE) for T-005 (`blocked: hard_spec`, never verified). That held back every other active plan, including an unrelated new one.
- Separately, the first removal tasks (install hints, package launchers, count-tokens) each passed their verify, but `check` FAILed and needed follow-up tasks T-014 to T-019 for leftover occurrences in other shipped files.

## Root cause
- T-005 was planned on a wrong premise. The `cross_session_messaging` 2.1.224 floor in `.claude-plugin/compat.json` backs the SendMessage tool (`skills/_shared/security.reference.md:28`), not the removed socket path, so the ruling descoped it. A descoped task has no state that `tasks.sh` can close: `status=done` requires `passes: true`, and `set` accepts only `open|in_progress|blocked`. So it stays `blocked: hard_spec` forever. `next-state.sh` computes `escalate[]` across every plan, so one such task stops the loop for all of them.
- Each removal task named the files known at planning time, and its `grep_absent` verify covered only those files. The same phrase lived in more shipped text (skill bodies, references, fixtures, doctor hints) that only the plan-scope check scanned.

## Fix
- Owner ruling: set `status: done` in the plan's `spec.md`, leave T-005 blocked as the record of the descope, and archive. With the spec done, `next-state.sh` drops it from `escalate[]`.
- T-012 widened its scope on the main thread instead of splitting (one phrase, 6 more files). T-017 and T-019 closed the last launchers after the maintainer named them.

## Verify command
`bash scripts/next-state.sh | jq -e '.escalate == []'`

## Pitfalls
- Don't leave a descoped task `blocked: hard_spec` in a plan you mean to finish. Close the plan by ruling (`spec status: done` plus a `Ruling: close` line in progress.md) in the same tick as the descope, or the loop stalls later on an unrelated plan.
- Don't plan a task from a config key's name. Read where the key is consumed (`compat.json` floors map to the tool they gate) before tasking its removal.
- For a removal ("no install commands", "no launchers"), make the verify a repo-wide `grep_absent` over all shipped paths (`skills/ hooks/ agents/ scripts/ templates/`), not just the task's `files`.
- Build fake credentials in test fixtures from string fragments (`critic-external.bats`), or secret scanners and the directory review flag the fixture itself.

## Related files
- .claude-plugin/compat.json: `cross_session_messaging` floor, kept
- skills/_shared/security.reference.md: line 28 ties the floor to SendMessage
- scripts/tasks.sh: `cmd_set` refuses status=done without passes
- scripts/next-state.sh: builds escalate[] across all plans with an active spec
- hooks/tests/critic-external.bats: fragment-built fixtures
