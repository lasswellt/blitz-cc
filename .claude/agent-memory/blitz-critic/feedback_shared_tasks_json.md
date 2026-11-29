---
name: shared-tasks-json
description: Never git checkout/restore docs/plans/<slug>/tasks.json during a critic run; split critics verify the same file concurrently
metadata:
  type: feedback
---

Never revert `docs/plans/<slug>/tasks.json` (or progress.md) with `git checkout`/`restore`, even to undo your own `tasks.sh verify` side effect.

**Why:** check splits large plans into parallel critics (e.g. T-001..T-005 and T-006..T-010) that write `last_verify` into the same tasks.json, and the orchestrator appends to progress.md mid-run. On 2026-10-12 a revert could have wiped the sibling critic's `last_verify` writes.

**How to apply:** leave the `tasks.sh verify` writes in place (they're the sanctioned side effect). If a revert already happened, re-run verify for your tasks and report in `concerns` that sibling tasks need a re-verify.
