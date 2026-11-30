---
status: active
priority: P1
created: 2026-11-29
ship: manual
---
# Audit and drift tracker: findings ledger and per-file drift ratchets

## Goal
Give blitz one tracked findings ledger and per-file drift counts so audits, checks, page audits and TODO scans stop starting from zero each run. Every project that runs blitz then gets this, starting with membrik, whose 1,096 audit findings and design-drift inventory (983 bare hex colours, 1,048 hand-rolled cards, 1,136 raw buttons, 528 native form controls) currently live in one-off run directories. Membrik already had hex and token lint gates, but they were informational and mostly outside CI. The gap is cross-run tracking and per-file ratchets, not detection. Source: `docs/research/2026-11-29_audit-drift-tracker.md` (steps 1–2 of its Recommendation).

## Outcomes
- A finding keeps the same id across runs when its code moves lines, and each run labels findings `new`, `recurring`, `regression` or `fixed`. → T-001, T-002
- Membrik's `design-drift-inventory.json` and audit `findings.jsonl` import into the ledger, with sanctioned and duplicate rows skipped. → T-002
- Only `scripts/findings.sh` can write `docs/sweeps/findings.jsonl`: Write, Edit and shell writes from anywhere else are denied. → T-003
- `/blitz:check` reports drift per category and per file (hex, raw-control, hand-rolled card/modal, inline SVG icon, undefined token, terminology, TODO). It fails only for categories a project set to `ratchet` or `block` in `.blitz-drift.json`; everything else is advisory. → T-004, T-005, T-006, T-007
- Audit, todo, ui-audit and browse results land in the same ledger. → T-008, T-009

## Out of scope
- Edit-time drift hook (`post-edit-drift.sh`) and `/blitz:doctor` wiring of drift lint into CI: follow-up plan once row false-positive rates are known.
- `audit --deep`: resumable file ledger, tiers, model lanes, budget meter, refute phase.
- Delegating detection to project stylelint/ESLint output. `.blitz-drift.json` reserves the `linters` key; this plan ships the regex fallback only.
- The `block-no-verify.sh:27` false positive on non-git commands that mention the flag (separate fix).
- Modifying membrik itself.

## Assumptions
- With no `.blitz-drift.json`, every drift category is `advisory` (user ruling, 2026-11-29 interview).
- Import formats: generic jsonl, membrik `design-drift-inventory.json`, membrik audit `findings.jsonl` (user ruling).
- The ledger is tracked at `docs/sweeps/findings.jsonl`, next to the tracked `ratchet.json`. `docs/audits/` is gitignored and would lose it on clone.
- The guard extends `tasks-guard.sh` rather than adding a new hook, which keeps new files and hooks.json entries to a minimum.
- Fingerprint = sha256 of check id, path, whitespace-collapsed snippet and occurrence index. Line number is stored but not part of the id.
- Detection patterns live only in blitz's registry. `.blitz-drift.json` is data-only and holds no commands (`security.reference.md`: never parse-execute project config).

## Verification
- `bash /home/lasswellt/.claude/plugins/cache/blitz/blitz/3.16.2/scripts/tasks.sh verify audit-drift-tracker <id>` per task; `/blitz:check --scope plan audit-drift-tracker` before ship.
- Manual: from a membrik checkout, `findings.sh import --format drift-inventory` on its inventory, then `findings.sh status --by category`. Counts should be within the inventory's §7 totals minus the sanctioned categories.
