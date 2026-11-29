---
result: CONDITIONAL
ts: 2026-11-29T01:42:15Z
ref: b377336317b1040ee3f5e1475e601c562b094001
scope: plan
plan: directory-residual-fixes
---
# Check report: directory-residual-fixes

Verdict **CONDITIONAL**: the reject critic returned LGTM on `b377336` with no reject-authority finding, and all six tasks verify. One confirmed P2 advisory finding remains open, which keeps the result below PASS.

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

## Registry rows

Deterministic, stack-agnostic: 14 ran, 14 pass. `check:anti-mock` and `o2-artifact-l1l2` carry a prose description, not a command, and were not evaluated.

## Fix rounds in this run

| Commit | Closed |
|---|---|
| `70b33b5` | both grant checks moved from deny-lists to allow-lists |
| `5267e50` | every unquoted `>` is a file write unless to the null device or a descriptor duplicate; git subcommand allow-list; case-insensitive tool name |
| `09cc7cd` | fenced form flagged anywhere; inline matching no longer swallows a later command |
| `b377336` | inline scan checks a superset of what the platform runs; `--output` pattern regression from round 3 fixed |

## Findings

| Id | Severity | Authority | Where | What |
|---|---|---|---|---|
| output-via-expansion | P2 | advisory, confirmed | `scripts/skill-scan.sh:116` | `--output` built by brace or parameter expansion (`--outpu{t,t}=F`, `--outp${X}ut=F`) passes the scan and writes the file when run. The changelog claims only the quoted and escaped spellings. |
| git-wildcard-output | P3 | advisory, confirmed | `hooks/scripts/skill-frontmatter-validate.sh:235` | `Bash(git log *)` is accepted and covers `git log --output=f` at run time. Predates the plan; the spec scopes git grants out. |
| allowlist-arguments | P3 | advisory, confirmed | `scripts/skill-scan.sh:52` | Argument-level effects of allow-listed commands pass: `cat /etc/passwd`, `git diff --ext-diff`, `jq -n env`. Predates the plan. |
| tilde-fence | P3 | advisory, unconfirmed | `scripts/skill-scan.sh:51` | A `~~~!` fence is not flagged. The platform's block pattern matches backtick fences only, so it is probably never run; not replayed. |

## Ratchet

Skipped: no `docs/sweeps/ratchet.json`.

## Critic

`MODE: reject`, effort high: **LGTM** (0 confirmed reject-authority findings, 6 of 6 held-out checks ok). The critic stopped at its turn limit before replying and was resumed once to emit its report; the skill calls for a critic that is never resumed.

## Deviations

- Deterministic lane run inline, no survey lenses this run.
- Four fix rounds ran; the fourth followed a statement that the third would be the last, because it fixed a regression the third introduced.

## Not auto-verified

Architectural fit, business intent, and the live no-prompt behaviour of the new grant in a fresh 3.16.2 session.

## Before merge

- Decide whether to close `output-via-expansion` (flag `{` and any `$` other than the plugin root in an inline command) or accept it.
- Fresh-session no-prompt test of `Bash(bash ${CLAUDE_PLUGIN_ROOT}/scripts/detect-stack.sh *)`.
- Pushing 3.16.2 replaces `d9a5364` in the directory and ends the option to appeal it.
