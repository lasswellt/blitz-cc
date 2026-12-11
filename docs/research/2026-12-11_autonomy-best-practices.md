---
title: blitz vs. Claude Code plugin best practices, and full research-to-check autonomy
date: 2026-12-11
cc_version_basis: ">=2.1.296 (docs cite up to 2.1.341)"
method: deep-research workflow (5 angles, 22 sources, 109 claims, 25 verified 3-vote adversarial, 21 confirmed, 4 refuted) + repo cross-check
status: recommendation
---

# blitz vs. best practices, and full research-to-check autonomy

## Bottom line

blitz already meets or exceeds Anthropic's documented practice on nearly every axis: progressive disclosure, hook-enforced invariants, fail-closed guards, a kill switch, worktree `baseRef`, per-tick budget caps, and an independent critic. Four real gaps:

1. **No unattended path from `/research` to `/check`.** `next --loop` never dispatches `research` or `plan` (`skills/plan/SKILL.md:72`, `templates/loop.md`). By design, a person must start every plan.
2. **The headless recipe is one flag short and has a silent-failure trap.** It omits `--permission-prompts none`. Bare mode (`--bare`) also turns off every blitz hook, and docs say it is slated to become the `-p` default.
3. **A check FAIL never goes back to build.** It reruns `check --fix` in place until the circuit breaker escalates, and nothing caps total build-check rounds (§3a).
4. **CI validates the mod, not the plugin.** `claude plugin validate --strict` never runs on the main plugin.

Recommendation: add a **goal-driven entry row** to `next` (research, then `plan --autonomous` into `paused`, then a critic plan-review gate that activates or escalates). Harden the shell-loop driver. Keep `ship` human.

## 1. Best-practice scorecard

| Practice (source) | blitz state | Verdict |
|---|---|---|
| Progressive disclosure: name+description preloaded, body <500 lines, references on demand ([skills best practices](https://platform.claude.com/docs/en/agents-and-tools/agent-skills/best-practices)) | Largest SKILL.md is 412 lines; `references/main.md` pattern throughout | Meets |
| Descriptions third person, what + when, ≤1,024 chars | Catalog descriptions follow "Does X. Use for 'a', 'b'" | Meets |
| Side-effect skills set `disable-model-invocation: true` ([features overview](https://code.claude.com/docs/en/features-overview)) | `ship`, `next`, `migrate` are DMI | Meets. `build`/`check` must stay model-invocable because `next --loop` dispatches them via `Skill()`. The generic advice does not apply. |
| Guarantees in hooks, not prompts; blocking hooks must exit 2 / JSON deny / `onFailure: block` ([hooks](https://code.claude.com/docs/en/hooks)) | 12 `onFailure` entries; guards fail closed (`_shared/security.md:61`) | Meets |
| Stop hook blocking continues the loop; prefer `decision: block` JSON on stdout + exit 0 (exit 2 with blank stdout and "No such file" on stderr is read as a missing script) | `stop-gate.sh:111` uses `exit 2` + stderr | Minor gap: switch to JSON `{"decision":"block","reason":...}` + exit 0 |
| Plugin subagents ignore `permissionMode`, `hooks`, `mcpServers` ([sub-agents](https://code.claude.com/docs/en/sub-agents)) | Documented in `agents/dev.md:23`; hooks shipped plugin-level | Meets |
| `isolation: worktree` branches from default branch unless `worktree.baseRef: head`; uncommitted work not copied; gitignored files need `.worktreeinclude` ([worktrees](https://code.claude.com/docs/en/worktrees)) | `doctor` and `build` handle `baseRef` | Meets. Confirm `doctor` also checks `.worktreeinclude` when waves need gitignored env files. |
| Workflow scripts for fan-out and cross-checked findings; script decides, not the model | `build-wave`, `review-fanout`, `audit-sweep` | Meets. Setting a `workflows` manifest key would replace the `workflows/` scan; blitz doesn't set it, so it's safe. |
| `claude plugin validate --strict` as CI gate ([plugins reference](https://code.claude.com/docs/en/plugins-reference)) | Runs only on `mods/blitz-guard` (`scripts/ci-local.sh:53`, `ci.yml:85`) | **Gap** |
| Headless: `-p` without bare, `--permission-mode auto --permission-prompts none --max-budget-usd` ([headless](https://docs.claude.com/en/docs/claude-code/headless)) | Recipe has `auto`, `--max-turns 80`, `--max-budget-usd 8` (`loop.reference.md:189`) | **Gap**: missing `--permission-prompts none`; no guard against bare mode |
| Auto mode is not a safety net (misses ~17% of overeager actions, n=52) ([auto mode](https://anthropic.com/engineering/claude-code-auto-mode)) | Own deny hooks + kill switch + sandbox profile | Meets |
| Completion judged by checks the agent can't see or edit; agents reward-hack, worse on vague specs ([METR](https://metr.org/blog/2025-06-05-recent-reward-hacking), [EvilGenie](https://arxiv.org/html/2511.21654v1)) | `tasks-guard`, test-deletion/disabling blocks, critic REJECT mode, diagnostic ratchet | Meets for build. **Gap for autonomous plans**: the agent that writes the plan also writes the `verify[]` commands. |

Refuted claims, not to rely on: a built-in auto-mode denial-count circuit breaker for headless (0-3); "anti-cheat prompting doesn't help" (0-3). blitz's own `loop_breaker` (3 no-progress / 5 same-error ticks) is the only circuit breaker. Keep it.

## 2. The autonomy gap

```mermaid
flowchart LR
  R[/blitz:research/] -->|human| P[/blitz:plan/]
  P --> N{{next --loop}}
  N --> B[build] --> N
  N --> C[check --fix] --> N
  N --> L[learn + archive] --> S[Ready: ship]
  S -->|human| SH[/blitz:ship/]
  style R stroke-dasharray: 5
  style P stroke-dasharray: 5
```

Everything right of `plan` is already unattended. The left edge needs a person because autonomous plans are where reward hacking starts: the planner writes its own acceptance tests. Removing the human without replacing that check moves the risk to the least-checked step.

## 3. Options

| Option | Change | Pros | Cons |
|---|---|---|---|
| A. Driver script only | Shell script: `-p research`, find newest doc, `-p plan --autonomous --from-research`, then the `next --loop` shell loop | No skill changes; works today | Brittle file discovery; no plan review; bypasses `next` state machine and inbox |
| **B. Goal row in `next` (recommended)** | Queue goals in `.cc-sessions/inbox.jsonl` (`type: goal`) or `docs/plans/GOALS.md`. New row between 4 and 5: dispatch `research`, then `plan --autonomous` writing `status: paused`, then `critic MODE: plan-review`; PASS sets `active`, REJECT escalates | One state machine, one marker protocol, existing breakers/kill switch apply; plan review replaces the human gate | Skill + `next-state.sh` + bats changes; edits the `templates/loop.md` "never start a plan" rule |
| C. Fully autonomous incl. ship | B + dispatch ship | Zero touch | Contradicts Anthropic's high-stakes guidance and blitz's own design. Don't. |

### B: detail

- **New row 4.5 `goal`**: fires only when no active plan has work and a `pending` goal exists. One tick runs one step (research, or plan, or plan-review), so a crash or budget cutoff resumes cleanly.
- **Plan-review gate** (`critic MODE: plan-review`, opus, read-only): rejects a plan when any task's `verify[]` is missing, trivially true (`true`, `echo`, `exit 0`), only greps for the agent's own strings, or targets files the same task creates without an independent assertion. It also checks spec outcomes against research Recommendation. REJECT → `blocked_reason: hard_spec` → row 1 `LOOP_ESCALATE`.
- **Holdout verify**: the plan-review critic appends one or more `verify` commands per plan to a file `tasks-guard` keeps the dev agent from reading or writing (e.g. `docs/plans/<slug>/holdout.json`). `check` runs them. This puts the completion signal outside what the builder can see.
- **Goal budget**: `max_ticks` and `max_usd` per goal in the queue line; `next-state.sh` escalates when exceeded. Per-tick `--max-budget-usd` alone doesn't bound a whole run.
- **Stop at check PASS**: row 4 already prints `Ready: /blitz:ship`. Your target endpoint, `/check`, is already where the loop stops.

## 3a. Build-check convergence loop

Requirement: build, check, build, check until check PASSes, unattended.

### Current behaviour (`scripts/next-state.sh`, `skills/check`)

| Check verdict | What the loop does next | Converges via build? |
|---|---|---|
| PASS | row 4: learn, archive, print `Ready: ship` | n/a |
| CONDITIONAL, advisories fileable | files `origin check` tasks (max 5/run) → row 2 build → row 3 check | Yes |
| CONDITIONAL, nothing filed | row 1 escalates to a human | No (correct) |
| **FAIL** | row 3 again: `check --fix` patches code in place. Only an issue `--fix` fails `max` times on becomes a task. Critic REJECT and P0/P1 findings are not filed. | **No**: check, check, check until `loop_breaker` opens (3 no-progress ticks), then escalates |

### Gaps

1. **FAIL loops check on itself, not through build.** `check --fix` writes code outside the `dev` agent and the `tasks.sh verify` gate, then the same run grades it. That is the self-grading pattern the critic exists to prevent.
2. **No cap on total build-check rounds.** `check/references/main.md:138`: build ticks reset the breaker, so the only bound is the per-plan task cap (`BLITZ_CHECK_TASK_CAP`). A plan can cycle to that cap without a human seeing it.
3. **No oscillation detection.** The same finding can reappear under a reworded title and pass the title dedupe.

### Design

```mermaid
flowchart LR
  B[build: dev agent + tasks.sh verify] --> C[check --scope plan]
  C -->|PASS| L[learn + archive + Ready: ship]
  C -->|FAIL / CONDITIONAL| F[file findings as tasks]
  F -->|round < cap, no repeat| B
  F -->|round = cap or same fingerprint twice| E[LOOP_ESCALATE]
```

- **FAIL files work instead of fixing it.** Each confirmed critic REJECT finding, each P0/P1, and each red gate becomes a task:
  - attributable to a `done` task: `tasks.sh add-verify <slug> <id> '<failing check>'`, which reopens it with the failure as a new verify, so the fix has to make that exact check pass;
  - not attributable: `tasks.sh add <slug> --origin check --verify-cmd '<failing check>'`.
- **`--fix` limited to mechanical fixes** (formatter, lint autofix, import sort) at plan scope under `BLITZ_AUTONOMOUS=1`. Anything needing judgement goes through build.
- **Round cap.** `next-state.sh` counts check verdicts per plan (from `loop-ticks.jsonl`); `BLITZ_MAX_CHECK_ROUNDS` (default 5) opens row 1 with `check-cycle cap`.
- **Oscillation stop.** Each filed task carries a finding fingerprint (`registry id or critic rule` + `file` + normalized message hash). A fingerprint filed in two rounds escalates instead of re-filing.
- **Fresh critic every round.** It receives the previous round's confirmed findings as "verify these are fixed", not as its verdict, to avoid anchoring.

## 4. Recommended configuration (unattended run)

Driver: shell loop of fresh `claude -p` processes (already blitz's preferred runner). Fresh context per tick avoids context rot; markers drive termination.

```bash
#!/usr/bin/env bash
# scripts/loop-run.sh
set -euo pipefail
: > .cc-sessions/hooks-alive
while :; do
  out=$(claude -p "/blitz:next --loop" \
    --permission-mode auto --permission-prompts none \
    --max-turns 80 --max-budget-usd 8 2>&1 | tee -a loop.log)
  [[ -s .cc-sessions/hooks-alive ]] || { echo "blitz hooks did not run (bare mode?)" >&2; exit 3; }
  grep -qE 'LOOP_DONE|LOOP_ESCALATE' <<<"$out" && break
  [[ -e .cc-sessions/STOP ]] && break
done
```

`hooks-alive` is written by `session-start.sh` (one line added there). This catches the bare-mode default flip, which would otherwise run the loop with no Stop gate, no guards and no kill switch.

| Setting | Value | Why |
|---|---|---|
| Permission | `--permission-mode auto --permission-prompts none` | `-p` defaults to Manual since v2.1.302; prompts become denies instead of hangs |
| Never | `--bare`, `--safe-mode`, `disableAllHooks`, `bypassPermissions` | Each disables blitz enforcement |
| Sandbox | `failIfUnavailable: true`, `allowUnsandboxedCommands: false`, `blockReadsOutsideWorkingDirectories: true` | Already in `_shared/security.md:61` |
| Settings | `worktree.baseRef: head`, `crossSessionInbound: accept` | Waves build on in-progress work; `-p` workers receive BLOCK messages |
| Budget | per tick `--max-budget-usd`; per goal cap (option B) | Per-tick alone doesn't bound total spend |
| Models | main thread opus/low for `next`; `dev` sonnet; `critic` opus | Current blitz split. The research found no evidence for a better split; this is judgment, not a sourced finding. |
| Kill | `touch .cc-sessions/STOP` | Denies every tool call; model cannot remove it |
| Runner options | cloud scheduled task (fresh session per fire), GitHub Actions, or the local shell loop | All are fresh-context; pick by where the repo and secrets live. The research did not verify how GitHub Actions interacts with plugin hooks; test before relying on it. |

## 5. Action list

| # | Change | Files | Size |
|---|---|---|---|
| 1 | Add `claude plugin validate --strict .` to CI and ci-local (keep bats parity test green) | `scripts/ci-local.sh`, `.github/workflows/ci.yml` | S |
| 2 | Add `--permission-prompts none` to both shell-loop recipes; add a "never `--bare`" line | `skills/_shared/loop.reference.md:189`, `skills/next/references/main.md:143` | S |
| 3 | Ship `scripts/loop-run.sh` with the hooks-alive sentinel; `session-start.sh` writes it | `scripts/`, `hooks/scripts/session-start.sh`, bats | S |
| 4 | `stop-gate.sh`: emit `{"decision":"block","reason":...}` on stdout, exit 0 | `hooks/scripts/stop-gate.sh`, bats | S |
| 5 | Goal row + `critic MODE: plan-review` + holdout verify + per-goal budget | `skills/next`, `scripts/next-state.sh`, `agents/critic.md`, `hooks/scripts/tasks-guard.sh`, `skills/check`, `templates/loop.md`, `_shared/loop*.md` | L (needs its own `/blitz:plan`) |
| 7 | Build-check convergence: FAIL files tasks (reopen via `add-verify` or `add --origin check`), `--fix` mechanical-only when autonomous, `BLITZ_MAX_CHECK_ROUNDS`, finding fingerprints | `skills/check/{SKILL.md,references/main.md}`, `scripts/next-state.sh`, `scripts/tasks.sh`, `_shared/quality.md`, bats | M |
| 6 | `doctor`: warn when `.worktreeinclude` is missing but waves need gitignored files | `skills/doctor/references/main.md` | S |

## Caveats

- Nearly all confirmed claims are from Anthropic docs: they describe mechanisms, not whether full autonomy works in practice.
- The research produced no surviving claims on Ralph/GSD/BMAD/claude-flow, mutation testing, LLM-judge reliability, per-phase model split, or claude-code-action. Recommendations there are judgment.
- Reward-hacking data uses 2025 models and small samples; treat it as directional.
- Version-gated behaviour (Manual `-p` default, planned bare default, classifier) may change after Dec 2026.
