---
result: CONDITIONAL
ts: 2026-11-30T06:11:17Z
ref: 59fa25d
scope: plan
plan: audit-drift-tracker
---

# Check: audit-drift-tracker

**Result:** CONDITIONAL · **Base:** 511801e · **Files:** 41 · **Fix rounds:** 2 (fe65c45, 59fa25d)

## Summary

All ten planned tasks pass `verify[]`, and the reject critic returned LGTM on 59fa25d. Both fix rounds closed real defects:
- **Round 1 (survey findings):** merge dropped ruled rows; per-row hashing took 21 s for 5k rows; the ledger guard had 11 bypasses; `drift-scan` skipped files with newlines in their names and miscounted comments; check reconciled todo hits under the wrong source.
- **Round 2 (first critic REJECT):** the no-perl id fallback was not byte-identical to the perl path; the guard over-blocked ui-audit worker files and plain reads; `drift-scan` ignored `components`.

The result is CONDITIONAL, not PASS, because two advisories became tasks (T-011, T-012).

## Gates

| Gate | Result |
|---|---|
| typecheck / lint / build | skipped: no toolchain stack (bash and markdown plugin) |
| `scripts/ci-local.sh` (every CI validate gate, bats suites included) | pass at 59fa25d; Cisco skill-scanner skipped (not installed) |
| GitHub CI on main | green at 7c33b01, the first green run since 2026-10-13 (see Out-of-plan fixes) |
| Deterministic registry rows | det-01/02/03/05–10/11/12/13/14/19 and check:test-tamper pass; det-17/18 and o2-artifact-l1l2 have no runnable command at check time; todo rows hit CHANGELOG prose and an intentional fixture (advisory) |

## Tasks (plan scope)

T-001 to T-010: `passes: true` (tasks.sh verify, bats run with the node@24 bin first on PATH). T-011 and T-012 are open, filed by this check.

## Held-out checks (critic-authored, plan scope)

All 10 ok. They cover: perl and no-perl id parity against an independent sha256 reference (T-001); the reconcile lifecycle and the three import formats (T-002); a 51-probe guard battery (T-003); the default config plus injection payloads (T-004); the enum against template modes (T-005); fixture region and exclusion counts (T-006); the ratchet docs (T-007); the todo flow and a missing seen file (T-008); a page-source row (T-009); the CHANGELOG (T-010).

## Cannot verify (survey)

None.

## Findings

### Critical (blocks)
LGTM

### Major
LGTM (three survey majors and two critic rejects fixed in fe65c45 and 59fa25d)

### Minor
- `skills/check/references/main.md` §4.1: reconcile is stopped after a failed scan only in prose. Filed as T-011.
- `scripts/findings.sh` audit-findings import: an `origin_status: Fixed` row is stored as open. Filed as T-012.

### Info
- Audit ledger ids hash an LLM-written slug and title, so rewording churns new and fixed findings. Ruling: defer to `audit --deep`.
- `hooks/tests/ci-local.bats` dropped the `node --check` needle. No action: the script-path parity test covers `scripts/check-workflow-syntax.sh`.
- Guard blocks a ledger read redirected into another file. Ruling: accept; it fails closed and no skill uses that form.

## Auto-fix (`--fix`)

Two rounds, five files per round, each re-verified by bats, the validators, `ci-local` and a membrik re-scan. The membrik counts were unchanged by both rounds.

## Ratchet

`docs/sweeps/ratchet.json` is absent in this repo (unchanged from earlier checks), so there is no regression to detect.

## Critic

Round 1 (fe65c45): REJECT, two confirmed reject findings. Round 2 (59fa25d): LGTM.

## Security posture

Clean. The survey found no injection paths: config and row text reach jq only as data, and greps use `-e`/`--`. The guard holds 51/51 probes.

## Automation coverage

`e2e_coverage`: not applicable (no rendered surface). Recommendation: needs-human-review. Architectural fit and the advisory-default ruling are not auto-verified.

## Out-of-plan fixes (required for T-010)

- b7ae68c: the CI "Workflow JS syntax" gate parses workflow scripts as async function bodies. `node --check` had rejected their top-level `return` since Node began detecting ESM, failing every main push since 2026-10-13.
- 7c33b01: the CI validate job checks out full history (`fetch-depth: 0`), so `block-destructive-git-parity.bats` can read its pinned commit. That test never ran in CI while the earlier step failed.

## Before merge

- Build T-011 and T-012, then re-check.

## Later

- `tasks.json` and `progress.md` guard rules keep their deny-list gaps (separate plan).
- Follow-up plan: edit-time drift hook, doctor CI wiring, hand-rolled-card pattern tuning, wider ids.
- Environment: bare `bats` fails under mise node@26; install bats for node@26 or pin node@24.
