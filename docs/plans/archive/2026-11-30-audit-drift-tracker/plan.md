# Plan: audit-drift-tracker

## Architecture

The work splits into a deterministic pipeline and a set of writers, joined by one ledger:

```
registry rows (drift_category) + .blitz-drift.json
        │
        ▼
scripts/drift-scan.sh ──► hits.jsonl (generic) + {category:{total,by_file}}
        │                                   │
        ▼                                   ▼
scripts/findings.sh reconcile        ratchet.json drift.<cat> (1.1)
        │                                   │
        ▼                                   ▼
docs/sweeps/findings.jsonl ◄── audit / todo / ui-audit / browse (findings.sh add)
        ▲
        └── tasks-guard.sh denies any other writer
```

- **Chosen:** bash + jq scripts. This matches `scripts/tasks.sh` and keeps blitz free of a Node dependency. Ids are content fingerprints, so reconcile is mechanical, and the mode is advisory unless a project opts in.
- **Rejected:** porting membrik's Node `audit-ledger.mjs` (1,610 lines across 4 scripts). It's the wrong language for blitz and is tied to membrik's units and tiers.
- **Rejected:** relying on Betterer or ESLint suppressions alone. Each covers one tool, and neither can hold LLM or page-audit findings.
- **Rejected:** a separate `findings-guard.sh`. Extending `tasks-guard.sh` reuses its shell-write detection and kill switch.

## File map

- `scripts/findings.sh`: new. `add|import|reconcile|status|rule|merge`; fingerprint; atomic sorted write.
- `hooks/tests/findings.bats`, `hooks/tests/fixtures/findings/`: new. Fingerprint stability under line shift, reconcile transitions, the three import formats.
- `hooks/scripts/tasks-guard.sh`: adds the findings.jsonl rule (Write/Edit/shell).
- `hooks/tests/tasks-guard.bats`: one case per write route.
- `hooks/scripts/README.md`: guard row mentions `docs/sweeps/findings.jsonl`.
- `templates/drift.default.json`: new. Data-only defaults, all modes advisory.
- `skills/_shared/quality.reference.md`: new §Drift (config schema, categories); ratchet schema 1.1 and migration.
- `skills/_shared/check-registry.json`: `drift_category` field; 8 new rows; hex row tagged; `detector_count` recomputed.
- `hooks/scripts/check-registry-validate.sh`, `hooks/tests/check-registry-validate.bats`: `drift_category` enum check.
- `scripts/drift-scan.sh`, `hooks/tests/drift-scan.bats`, `hooks/tests/fixtures/drift/`: new. Region-aware scan over `git ls-files`.
- `skills/check/references/main.md`, `skills/check/SKILL.md`: §4.1 runs the scan, reconciles, gates by mode; grants.
- `skills/audit/SKILL.md`: aggregation and prior-audit lookup go through findings.sh.
- `skills/todo/SKILL.md`: check mode writes the ledger; tracked TODO form.
- `skills/_shared/loop.md`: artifact table row.
- `skills/ui-audit/SKILL.md`, `skills/browse/SKILL.md`: page findings to the ledger.
- `CHANGELOG.md`: Unreleased entry.

## Coverage

| Outcome | Ledger script | Guard | Config | Registry | Scanner | Ratchet/check | Skill wiring | Test |
|---|---|---|---|---|---|---|---|---|
| Stable ids + reconcile labels | ✓ T-001, T-002 | n/a | n/a | n/a | n/a | ✓ T-007 | n/a | ✓ T-001, T-002 bats |
| Membrik import | ✓ T-002 | n/a | n/a | n/a | n/a | n/a | n/a | ✓ T-002 fixtures |
| Ledger writable only via script | n/a | ✓ T-003 | n/a | n/a | n/a | n/a | n/a | ✓ T-003 bats |
| Per-file drift in check, advisory default | ✓ T-002 | n/a | ✓ T-004 | ✓ T-005 | ✓ T-006 | ✓ T-007 | n/a | ✓ T-005, T-006 bats |
| One ledger across audit/todo/page audits | ✓ T-001 | n/a | n/a | ✓ T-005 (todo rows) | n/a | n/a | ✓ T-008, T-009 | ✓ T-010 ci-local |

No gaps.

## Risks

- **Regex false positives** (sanctioned `var()` fallbacks, composite buttons, SVG paint) make counts untrustworthy. Mitigations: advisory default, a `design.exclude` + `allow` list, region-aware scanning, and the membrik inventory's exclusion categories as fixtures (T-006).
- **Merge conflicts** in the tracked jsonl across parallel worktrees. Mitigations: rows sorted by id, and `findings.sh merge` (T-001) usable as a git merge driver. Registering the driver is left to the follow-up doctor plan.
- **Fingerprint churn on reformat.** Whitespace is collapsed. A reformatted line still shows as a fixed + new pair, and reconcile keeps `fixed` rows so the pair can be reviewed.
- **Skill body caps** (500 lines / 15 KB): audit SKILL.md is at 254 lines. T-007 and T-008 push detail into `references/` if needed.
- **T-003's first README check** (`grep -q 'findings'`) already passes. `tasks.sh` can't remove a verify entry, so a stricter check (`docs/sweeps/findings.jsonl` present) was added with `add-verify`.
- **T-005 verify count `-ge 9`** assumes 8 new rows plus the tagged hex row. A dev who merges rows must keep at least 9 categories-bearing rows or adjust with a ruling.
- **Research gaps:** whether stylelint strict-value works on SFC `<style>`, and the vuejs-accessibility and tailwind arbitrary-value rules, were not researched. They don't affect this plan because delegation is out of scope.

## Solutions consulted

- `docs/solutions/directory-residual-fixes.md`: build guards as allow-lists over a superset of inputs, never as deny-lists of spellings, with one bats case per closed bypass. Applied to T-003 (allow `scripts/findings.sh` as the only writer, not deny patterns) and T-006 (scanner patterns come only from blitz's registry). It also warns that prose in a shipped skill must not contain a bare "!" followed by a backtick, which matters for T-007, T-008 and T-009 skill edits.
- `docs/plans/BACKLOG.md`: absent.

## Research

- `docs/research/2026-11-29_audit-drift-tracker.md` (`--from-research`; critic CITATIONS_MISSING fixed in place, not re-run).
