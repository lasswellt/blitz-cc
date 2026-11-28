---
result: FAIL
ts: 2026-11-28T23:25:36Z
ref: 9e5973b26f64eb16ea55ae10ea74855735d1ca2d
scope: plan
plan: directory-residual-fixes
---
# Check report: directory-residual-fixes

Verdict **FAIL**: the reject critic confirmed four findings in commit `9e5973b`, which closed the previous report's advisory findings. The six plan tasks still verify.

## Gates

| Gate | Result | Note |
|---|---|---|
| typecheck | skipped | no language stack detected |
| lint | skipped | no language stack detected |
| build | skipped | no language stack detected |
| tests | pass | `bash scripts/ci-local.sh` via T-006 verify; Cisco skill-scanner step skipped (not installed) |

## Tasks

| Task | verify | Held-out |
|---|---|---|
| T-001 | pass | ok |
| T-002 | pass | ok |
| T-003 | pass | ok |
| T-004 | pass | ok |
| T-005 | pass | ok |
| T-006 | pass | ok |

## Registry rows

Deterministic, stack-agnostic: 13 ran, 13 pass. `check:anti-mock` and `o2-artifact-l1l2` carry a prose description, not a command, and were not evaluated.

## Findings

| Id | Severity | Authority | Where | What |
|---|---|---|---|---|
| bang-cmd-quote-mask | P1 | reject | `scripts/skill-scan.sh:52` | Single quotes are masked before double quotes and backslash escapes are ignored, so an apostrophe inside double quotes hides separators and `$(...)`. `echo "don't" ; chmod 777 a.txt ; echo 'ok'` passes. |
| rule12-quoted-shell | P1 | reject | `hooks/scripts/skill-frontmatter-validate.sh:221` | Only a leading quote is stripped from the first word, so `Bash("bash" -c *)`, `Bash('bash' -c *)`, `Bash(\\bash -c *)` and `Bash(b""ash -c *)` pass. |
| rule12-path-traversal | P1 | reject | `hooks/scripts/skill-frontmatter-validate.sh:222` | The accepted path allows `..`, so `Bash(bash ${CLAUDE_PLUGIN_ROOT}/../../tmp/x.sh *)` passes. |
| bang-cmd-sort-writes | P2 | reject | `scripts/skill-scan.sh:47` | `sort` joined the read-only allow-list but `sort -o out.txt` and `sort --compress-program=sh` pass. |
| rule12-wrappers | P3 | advisory | `hooks/scripts/skill-frontmatter-validate.sh:207` | `Bash(ksh *)`, `Bash(command bash *)`, `Bash(timeout 60 bash *)`, `Bash(node -e *)`, `Bash(python3 -c *)` pass. Mostly predates the plan. |
| rule12-unbalanced-quote | P3 | advisory | `hooks/scripts/skill-frontmatter-validate.sh:222` | An unclosed quote before the plugin root is accepted. |
| registry-env-root | P3 | advisory, unconfirmed | `skills/_shared/check-registry.json:3112` | If `CLAUDE_PLUGIN_ROOT` is not in the Bash tool environment the row passes silently, as the old relative path did. |

## Ratchet

Skipped: no `docs/sweeps/ratchet.json`.

## Critic

`MODE: reject`, effort high: **REJECT** (4 confirmed reject-authority findings).

## Not auto-verified

Architectural fit, business intent, and the live no-prompt behaviour of the new grant in a fresh 3.16.2 session.

## Before merge

- Fix the four reject findings, then re-run this check.
- Fresh-session no-prompt test of `Bash(bash ${CLAUDE_PLUGIN_ROOT}/scripts/detect-stack.sh *)`.
- Pushing 3.16.2 replaces `d9a5364` in the directory and ends the option to appeal it.
