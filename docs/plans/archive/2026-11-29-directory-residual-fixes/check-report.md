---
result: PASS
ts: 2026-11-29T04:58:12Z
ref: 92494c23b06a83275cabeca7903e9a332092f230
scope: plan
plan: directory-residual-fixes
---
# Check report: directory-residual-fixes

Verdict **PASS**: a fresh reject critic returned LGTM on `92494c2` with no reject-authority finding and no confirmed finding above P3; all six tasks verify. The previous report's open P2 (`--output` built by shell expansion) is closed by `92494c2`.

## Gates

| Gate | Result | Note |
|---|---|---|
| typecheck | skipped | no language stack detected |
| lint | skipped | no language stack detected |
| build | skipped | no language stack detected |
| tests | pass | `bash scripts/ci-local.sh`; Cisco skill-scanner step skipped (not installed) |

## Tasks

| Task | verify | Held-out |
|---|---|---|
| T-001 | pass | ok |
| T-002 | pass | ok |
| T-003 | pass | ok |
| T-004 | pass | ok |
| T-005 | pass | ok |
| T-006 | pass | ok (critic relied on the main-thread `ci-local.sh` pass) |

## Fix in this run

`92494c2`: an inline command is flagged for brace expansion or any `$` expansion, except the braced plugin root and an argument that is one whole quoted variable.

## Findings

All advisory; none blocks.

| Id | Severity | Confirmed | Where | What |
|---|---|---|---|---|
| quoted-arguments-var | P2 | no | `scripts/skill-scan.sh:65` | The whole-quoted-variable exception also accepts `"$ARGUMENTS"`. If the platform substitutes that into the skill body before running the inline command, invocation text could close the quotes. Order of substitution not checked. Not made worse: before `92494c2` every variable passed. |
| var-word-boundary | P3 | yes | `scripts/skill-scan.sh:83` | The exception's word-boundary test accepts an escaped space or a no-break space before the quote. No flag can be built this way. |
| var-value-is-flag | P3 | no | `scripts/skill-scan.sh:65` | A whole quoted variable can still hold a flag as its value; no allow-listed command can set one within the line. |
| glob-output | P3 | yes | `scripts/skill-scan.sh` DANGER | `--outp?t=F` and `--outp[u]t=F` pass because unquoted globs are not flagged; they expand only if a matching file name exists. |
| git-wildcard-output | P3 | yes | `hooks/scripts/skill-frontmatter-validate.sh:235` | `Bash(git log *)` covers `--output` at run time. Predates the plan. |
| allowlist-arguments | P3 | yes | `scripts/skill-scan.sh` | Argument-level effects of allow-listed commands pass (`cat` of any path, `git diff --ext-diff`, `jq -n env`). Predates the plan. |
| rule-text-underclaims | P3 | yes | `.claude/rules/skills.md:18` | The rule line no longer names process substitution, which the code still flags. |

PASS rests on a judgement: the only P2 is unconfirmed, and this gate does not act on unconfirmed advisory findings.

## Registry rows

Not re-run this run; 14 of 14 passed on `b377336` and `92494c2` touches the scanner, its tests and two prose lines.

## Ratchet

Skipped: no `docs/sweeps/ratchet.json`.

## Critic

`MODE: reject`, effort high, fresh context: **LGTM** (0 reject-authority findings, 6 of 6 held-out checks ok).

## Not auto-verified

Architectural fit, business intent, and the live no-prompt behaviour of the new grant in a fresh 3.16.2 session.

## Before merge

- Fresh-session no-prompt test of `Bash(bash ${CLAUDE_PLUGIN_ROOT}/scripts/detect-stack.sh *)`.
- Pushing 3.16.2 replaces `d9a5364` in the directory and ends the option to appeal it.
