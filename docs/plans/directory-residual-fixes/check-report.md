---
result: PASS
ts: 2026-11-28T21:26:43Z
ref: 64f5f256482ed4d1626c8f2bcab32bdfc69ad755
scope: plan
plan: directory-residual-fixes
---

# Check: directory-residual-fixes

**Result:** PASS · **Base:** d9a5364 · **Files:** 26 · **LOC:** +882 / -33 (code outside `docs/`: about 80 changed lines)

## Summary

Eleven skills now grant and inject `detect-stack.sh` through `bash`; the validator and the scanner refuse the direct form; 3.16.2 is cut. Nothing blocked. A human still owns the live no-prompt test in a fresh 3.16.2 session and the portal's verdict.

## Gates

| Gate | Result | Note |
|---|---|---|
| typecheck | skipped | no detected stack |
| lint | skipped | no detected stack |
| build | skipped | no detected stack |
| tests | pass | `scripts/ci-local.sh` at HEAD: all gates passed (T-006 verify, run twice in this check). Cisco skill-scanner step skipped locally, tool not installed. bats cases: 619 at base, 622 at HEAD |

## Tasks (plan scope)

| Task | passes | Checks |
|---|---|---|
| T-001 | true | 4 |
| T-002 | true | 5 |
| T-003 | true | 4 |
| T-004 | true | 3 |
| T-005 | true | 3 |
| T-006 | true | 4 |

## Held-out checks (critic-authored, plan scope)

| Task | Check | ok |
|---|---|---|
| T-001 | scanner accepts the bash form for another script name with arguments | true |
| T-002 | no direct grant or injection outside docs; each grant line differs from base only in the detect-stack entry | true |
| T-003 | validator refuses the direct grant when it is not the first entry and for a `hooks/scripts` path; bash and quoted-bash forms pass | true |
| T-004 | scanner flags quoted direct, direct with arguments, and `bash` on a non-`scripts/` plugin path | true |
| T-005 | no remaining direct-form injection or grant mention outside docs | true |
| T-006 | version strings agree; blitz-guard unchanged; CHANGELOG skill list matches the diff; no out-of-scope file touched | true |

## Cannot verify (survey)

- Resolved from the Claude Code permissions documentation (code.claude.com/docs/en/permissions): a rule ending in a space and `*` also matches the bare command, and does not approve a chained command. The new grant therefore covers the argument-less injection. The live test in spec.md §Verification stays a manual step.

## Findings

### Critical (blocks)

LGTM

### Major

LGTM

### Minor

LGTM

### Info

- `scripts/skill-scan.sh:43`: P3. `ALLOW_FIRST` checks only the start of an inline line, so a plugin-script line followed by `; <cmd>` passes unless `DANGER` names the command. Same width as before this plan.
- `hooks/scripts/skill-frontmatter-validate.sh:213`: P3. Rule 12 refuses only the braced `${CLAUDE_PLUGIN_ROOT}/` spelling; the unbraced variable, a leading space, and relative or absolute script paths pass.
- `hooks/scripts/skill-frontmatter-validate.sh:209`: P3, unchanged by this plan. `Bash(bash -c *)` passes the runner-wildcard check.
- `skills/check/references/main.md:414`, `skills/_shared/loop.reference.md:125`: P3. Ordinary bash blocks run plugin scripts directly; a command copied from them does not match the `Bash(bash ...)` grants and prompts.
- `skills/_shared/check-registry.json:3112`: P3, predates the plan. A detection command runs `scripts/detect-stack.sh` by relative path.
- `evals/README.md:87`: P3. Prose names `tasks.sh` by path without `bash`.

## Auto-fix (`--fix`)

Nothing applied: no finding falls in a fixable category (imports, types, lint, framework rows, naming, unused). The gate was not armed because no stack resolves a typecheck or lint row.

## Ratchet

Skipped: no `docs/sweeps/ratchet.json` in this repo and no stack resolves a metric.

## Critic

LGTM (derived: zero confirmed reject-authority findings; `held_out[]` covers all six tasks; effort high, plan scope).

## Security posture

Clean: `check-registry-validate.sh` OK, `startup-validate.sh --strict` exit 0, no pre-trust execution in `hooks/scripts`.

## Automation coverage

Deterministic 6/6 of the rows that apply (the remaining selected rows scan `src/` or a typecheck lane this repo does not have). `e2e_coverage: skipped_unavailable` (no rendered surface). Recommendation: needs-human-review, for the two manual steps below.

## Before merge

- In a fresh session on 3.16.2, run `/blitz:research --codebase "where is detect-stack.sh called"` and confirm no permission prompt.
- Pushing replaces `d9a5364` in the directory and ends the option to appeal it.

## Later

- Tighten rule 12 to the unbraced and relative spellings, and anchor `ALLOW_FIRST` to the whole command.
- Move the direct invocations in `skills/check/references/main.md` and `skills/_shared/loop.reference.md` to the bash form.
- Three directory findings (credential, downloads-code, arrow line) wait for file names from a draft portal validation.
