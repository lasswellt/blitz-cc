---
title: blitz as a language-agnostic autonomous SDLC platform, research and redesign
date: 2026-12-12
basis: blitz 3.18.0 (main f6cbaa8), cc_min 2.1.296
method: deep-research workflow (5 angles, 25 sources, 125 claims, 25 verified by 3-vote adversarial review, 23 confirmed, 2 refuted) + repo inventory. Claims marked (U) were extracted from a primary source but not adversarially verified.
status: implemented (3.19.0 shipped §8 items 1–4, 3.20.0 items 5–7, 3.21.0 items 8–9, 3.22.0 items 11–14 and the §8.1 decisions; item 10 measured and declined: the specialised critics stay separate)
---

# blitz as an autonomous SDLC platform

## Bottom line

blitz already has most of the target lifecycle. The gaps are in three places:

1. **Quality is Node-shaped.** 69 of the 105 checks in `check-registry.json` apply only to `node`.
2. **Reuse and duplication are barely enforced.** The only duplicate check is one minor rule (DUP1), and it runs only when the Vue/Firebase framework rules are on.
3. **Every plan gets the same depth of review regardless of risk.** In one documented case, a full multi-agent harness cost more than 20 times a solo run. The separate judge is worth that cost only at the edge of what the model can do.

Recommendation: keep the durable state ledger (`tasks.sh`, `goals.sh`, `next-state.sh`) and the gates that block. Add these five things:
- a reuse gate in `plan`;
- duplicate detection with jscpd, ratcheted against a baseline and limited to changed lines;
- three risk paths (fast, standard, deep);
- escalation on failure instead of running at maximum effort from the start;
- language-agnostic registry rows.

Do not rebuild blitz around Workflows or agent teams. Verification refuted the claim that native workflows replace the custom state machine (0-3). Agent teams are experimental and don't isolate teammates in worktrees.

## 1. Inventory and classification

| Component | Facts (main) | Class | Why |
|---|---|---|---|
| `scripts/tasks.sh`, `goals.sh`, `next-state.sh` | durable ledger, goal queue, deterministic router | RETAIN | Anthropic's harness research says compaction is not enough; long runs need external state such as a feature list, a progress log and git |
| `stop-gate.sh`, `tasks-guard.sh`, other PreToolUse guards | Stop blocks via JSON; guards exit 2 with `onFailure: block` | RETAIN | Native enforcement is exit 2. Missing scripts and `--bare` are the failure modes |
| `scripts/loop-run.sh` | per-tick `claude -p`, sentinel check, budget | ENHANCE | Move tick results to `--json-schema`. Handle exit 143 (SIGTERM), where the turn is lost unless `CLAUDE_CODE_RESUME_INTERRUPTED_TURN=1` |
| `check-registry.json` (105 rows, 135KB) | 55 deterministic, 50 semantic; 69 `node`, 36 `*`; 66 in the "design" pillar, 1 in "performance" | ENHANCE | Needs rows that work in any language for duplication, complexity, secrets, dependency vulnerabilities and SAST |
| DUP1 rule (`skills/check/references/main.md`) | identical 5-line window, minor, framework-gated | REPLACE | Swap for jscpd (§4) |
| `plan --review` + critic `plan-review` | REJECT escalates | ENHANCE | Add bounded auto-remediation (at most 2 rounds) and reuse-evidence reject classes |
| Agents: critic (opus, 31KB), dev, test-writer, research-critic, design-critic (sonnet) | 5 agents | RETAIN. research-critic and design-critic were CONSOLIDATE candidates; measured and kept separate (§8 item 10) | The critic already has modes. Merge only if evals show no loss. A merge would widen the reject critic's tools, so it was declined |
| Skills | 21 total, 19 model-invocable; 14 bodies are 13.5–15KB, right at the cap; listing descriptions about 6.5KB in all | ENHANCE | After compaction only 5 skills of 5K tokens fit the 25K re-attach budget. Make rarely auto-invoked skills slash-only (`doc-gen`, `dep-health`, `perf-profile`, `onboard`) |
| `skills/_shared/*` (about 330KB) | protocols plus references | RETAIN | Already progressive. The rule that the registry is queried with `jq`, never read whole, is policy only; enforce it with a Read guard on `check-registry.json` |
| `workflows/` (build-wave, review-fanout, audit-sweep) | fan-out scripts | RETAIN, gated by path | Fan-out multiplies tokens (multi-agent work costs about 15 times a chat, a single agent about 4 times). Use it only on the deep path (shipped as `tasks.sh fanout`, §8 item 14) |
| `learn` | 4.9KB body | ENHANCE | Feedback from check outcomes into planning defaults shipped as `plan-defaults.sh` (§8 item 13) |
| `.lsp.json` | TypeScript and Python only | ENHANCE | Add servers per `detect-stack` (Go, Rust, Java) and use LSP references in the reuse gate |
| `ship` (slash-only) | human release | RETAIN | Deliberate: a scheduled fire cannot release anything |

## 2. Native capability matrix

| Capability | Native (min CLI) | Replaces in blitz | Guarantees it cannot give |
|---|---|---|---|
| Subagent isolation, worktree | `isolation: worktree` | custom context offload | Worktree branches from the default branch unless `worktree.baseRef: head`; permission mode is inherited; plugin agents ignore `hooks`, `mcpServers`, `permissionMode` |
| Per-agent model and effort | model field; per-call effort 2.1.292 | custom model routing | Thinking is inherited, not set per agent; the cache is keyed on model and effort, so switch only at session start |
| Turn budget, resume | `maxTurns`, partial output 2.1.246; resume fix 2.1.304 | per-task turn counters | Not a cross-session ledger |
| Blocking hooks | exit 2; `onFailure: block` 2.1.295 | nothing new (blitz already uses them) | `onFailure` has no effect on Stop or SubagentStop; PostToolUse cannot block; "No such file" turns exit 2 into a non-blocking error |
| Lifecycle events | TaskCreated, TaskCompleted, PreCompact, PreModelSwitch, PostToolBatch | candidate: PreModelSwitch guard for cache stability | n/a |
| Headless structured output | `--output-format json --json-schema` | grep of `LOOP_DONE`/`LOOP_ESCALATE` markers | `structured_output` can be missing; the schema `format` keyword is not enforced |
| Budget and turn caps | `--max-budget-usd`, `--max-turns` | nothing new (loop-run passes both) | Budget is a client-side estimate that can be exceeded |
| Unattended permissions | `--permission-mode auto --permission-prompts none` 2.1.259; `-p` defaults to Manual from 2.1.302 | n/a | The classifier misses some actions (3.18.0 report: about 17%) |
| `--bare` | planned `-p` default | n/a | Turns off all plugin hooks: never use it for blitz runs |
| Skills re-attach after compaction | first 5K tokens of each skill, 25K pool | part of the PreCompact handoff | Durable task state |
| Agent teams | experimental, off by default | nothing | No worktree isolation; about 7 times the tokens of a standard session |
| Workflow scripts | yes | n/a | Verification refuted (0-3) that they replace bash state machines |
| Background `--bg`, `--fallback-model` | yes; `--bg` cannot combine with `-p` | candidate model fallback in loop-run | n/a |

The version floor is below several cited features: the Manual default (2.1.302), the resume fix (2.1.304), and `onFailure` on mcp_tool hooks (2.1.328). Raise `cc_min` to 2.1.304 when 3.19 ships.

## 3. Lifecycle mapping

| Stage | blitz today | Gap → change |
|---|---|---|
| INTAKE | `goals.sh add`, `next --goal` | No risk class or acceptance criteria at intake → research writes `risk`, `acceptance[]`, `assumptions[]` to the goal record (shipped, §8 item 11) |
| DISCOVER | `detect-stack.sh`, `onboard`, LSP (TS/Py) | Rediscovery every run → cache by content (key = `git rev-parse HEAD:<path>` tree hash plus tool versions) in `.cc-sessions/index/` |
| RESEARCH | `research` + research-critic | Fine. Skip when discovery answers the question (fast path; shipped, §8 item 12) |
| ARCHITECT + PLAN | `plan` | No reuse evidence → §4 reuse gate |
| VALIDATE PLAN | `plan --review` | REJECT → escalate. Change to at most 2 remediate rounds, then escalate |
| BUILD | `build`, dev, build-wave | Escalate on failure (§6) |
| VERIFY | `tasks.sh verify`, holdout | Test-tamper guard (§5) |
| REVIEW, REMEDIATE | `check` filing → build, fingerprints, round cap | Critic only on deep path, or when deterministic gates disagree |
| INTEGRATE, RELEASE | `ship` (human) | Unchanged by design |
| LEARN | `learn` | Feed recurring fingerprints and escalation reasons into plan defaults (shipped, §8 item 13) |

## 4. Reuse gate and duplication

**Evidence that duplication is the default failure mode** (GitClear; a vendor with a stake, so read as directional):
- Duplicated blocks per million changed lines went from 40.3 (2023) to 73.0 (2026 YTD), an 81% rise. (U)
- Copy/paste went from 9.4% to 15.7% of changed lines, while moved (refactored) code fell from 21% to 3.8%. (U)
- Function connectivity, a reuse proxy, fell 35%. (U)
- The causes given are cheap insertion and limited context, which a gate that searches the repo addresses directly. (U)

**Reuse gate (plan):**
- Every task that adds a new source file or exported symbol carries `reuse: {decision: reuse|extend|generalize|consolidate|compose|create, candidates: [{path, symbol, verdict}]}`.
- `tasks.sh add` rejects a task whose `files` contain a new path without that field (deterministic).
- Critic `plan-review` gains pr-07 (`create` with no candidates searched) and pr-08 (candidate rejected without a reason).
- Candidates come from `rg` on names, plus LSP `references` where a server exists.

**Duplication tool: jscpd v5.** (U)
- MIT licence, 223 formats, token-based, 50 tokens / 5 lines by default.
- Reporters: SARIF and an `ai` reporter.
- Prebuilt binaries, 24–37 times faster than the Node.js version.
- No baseline feature, so blitz supplies the ratchet.

| Option | Licence | Languages | Notes |
|---|---|---|---|
| **jscpd v5** (pick) | MIT | 223 | Absolute threshold only; blitz adds the ratchet |
| PMD CPD | BSD-style | 30+ | Exact tokens only; misses renamed clones; JVM |
| Duplo | MIT | 5 | Little adoption |
| Semantic (LLM or embeddings) | n/a | any | Only for ambiguous cases flagged by the critic |

How the ratchet works:
- Registry row `dup-01` (`stacks: ["*"]`, deterministic) runs `jscpd --reporters json` on the repo and records the clone count in the ratchet.
- At plan scope, `check` fails only on clones where one side touches the diff's added lines. Existing duplication stays as debt, so net-new duplication is blocked without growing scope.
- If jscpd is missing, `toolchain.sh` reports the row as skipped (no silent pass).

## 5. Verifier integrity

| Evidence | Implication |
|---|---|
| LLM critique loops on their own make output worse, while an external sound verifier gives large gains and re-prompting until it passes keeps most of them (ICLR 2025, LLM-Modulo) (U) | Critic REJECT keeps its authority only with deterministic backing. Plan remediation is capped at 2 rounds |
| Telling models not to cheat barely lowers reward hacking; hacks target the verifier (METR 2025) (U) | Lock the evaluator; don't rely on prompts |
| Locking the evaluator (pristine reference plus hash check) cut tampering to 0, at a 25–31% runtime cost (arXiv 2601.20103) (U) | At plan time, hash the test files each `verify` command references. `check` re-hashes, and a change outside the owning task is a FAIL |
| Held-out tests are only a partial filter; an LLM judge caught hacks better on clear problems (EvilGenie) (U) | Keep holdout (3.18.0) and add the hash lock; the critic gets the diff of test files |
| Judges miss semantic hacks and accept a hack when the user seemed to accept it (TRACE) (U) | The critic prompt must not see the builder's own story of its work, only the diff and results |

## 6. Efficiency and risk paths

| Evidence | Change |
|---|---|
| Running everything at low effort and re-running only failures at higher effort costs about 40% less at the same pass rate (U) | Escalation ladder, tied to the existing attempt counter: attempt 1 default, attempt 2 effort `high`, attempt 3 model `opus`, then `circuit-breaker` |
| On SWE-bench Verified, Haiku 4.5 scored 70.0, Sonnet 4.5 72.8, Opus 4.5 76.8 (U) | dev stays on sonnet; mechanical lanes (det-lane) stay on haiku |
| The cache is keyed on model and effort; a mid-session switch prefills everything again | Switch only at a tick boundary (fresh `-p` per tick already does this) |
| A full harness cost more than 20 times a solo run; the judge adds value only at the edge of capability | Risk paths below |
| Multi-agent work costs about 15 times a chat (single agent about 4 times) (U) | build-wave and review-fanout only on the deep path |

Risk classifier, deterministic, in `next-state.sh`. It is computed from the plan, needs no model call, and stored as `risk` on the plan:

| Path | Trigger | Gets |
|---|---|---|
| fast | ≤3 files, no shared module (fan-in < 3 by `rg -l` import count), no security paths | reuse and dup gates, verify, deterministic check; no critic |
| standard | default | plus plan-review critic, check critic at plan scope |
| deep | shared module, auth/crypto/infra paths, migration, schema change, or promoted on a P0/P1 or `check-recurring` | plus research, holdout, build-wave fan-out, threat-model pass |

Promotion only goes up within a goal.

## 7. Language-agnostic gates (licences checked against package metadata 2026-12-12)

| Gate | Tool | Licence | Registry row |
|---|---|---|---|
| Duplication | jscpd 5.4.3 (npm) | MIT | det-21 |
| Secrets | gitleaks v8.30.1 (Go module LICENSE) | MIT | det-22 `*` |
| Dependency vulns | osv-scanner v1.9.2 (Go module LICENSE) | Apache-2.0 | det-23 `*` |
| SAST | semgrep 1.189.0 (PyPI) | LGPL-2.1-or-later engine; rules vary by licence | det-24 `*`, `--baseline-commit` gives diff-aware results |
| Complexity | lizard 1.26.1 (PyPI) | MIT | det-25 `*`, ratchet on CCN > 15 count |

Each row is optional through `toolchain.sh` and ratcheted against a baseline the way det-03 and det-04 are.

## 8. Implementation order

| # | Release | Item | Files |
|---|---|---|---|
| 1 | 3.19 ✅ | Reuse gate: `reuse` field in `tasks.sh add` for new paths, plus critic pr-07/pr-08 | `scripts/tasks.sh`, `agents/critic.md`, `skills/plan/*`, `skills/_shared/loop.md` |
| 2 | 3.19 ✅ | jscpd duplicate check with diff-aware ratchet (shipped as det-21, `scripts/dup-scan.sh`); retire DUP1 | `check-registry.json`, `scripts/dup-scan.sh`, `skills/check/references/main.md` |
| 3 | 3.19 ✅ | Plan-review auto-remediation, at most 2 rounds (`tasks.sh reset-verify`; no `next-state.sh` change was needed) | `skills/plan/*`, `scripts/tasks.sh`, `agents/critic.md` |
| 4 | 3.19 ✅ | Test-file hash lock (`tasks.sh holdout --lock`) | `scripts/tasks.sh holdout`, `skills/check/*` |
| 5 | 3.20 ✅ | Risk paths (`tasks.sh risk`, `spec.md` `risk:`); the existing fix ladder starts at effort high on deep plans | `next-state.sh`, `skills/build/*`, `skills/check/*` |
| 6 | 3.20 ✅ | `loop-run.sh --json-schema` tick result, `--total-budget`, exit 143 counted as a failed tick (re-derived, not replayed); `cc_min` 2.1.304 | `scripts/loop-run.sh`, `compat.json` |
| 7 | 3.20 ✅ | `*` rows det-22…25: gitleaks, osv-scanner, semgrep, lizard, with a `skip` exit code | registry, `quality.reference.md` |
| 8 | 3.21 ✅ | Slash-only `doc-gen`, `dep-health`, `perf-profile`, `onboard`; Read guard on `check-registry.json` in `tasks-guard.sh` | skill frontmatter, `tasks-guard.sh` |
| 9 | 3.21 ✅ | Content-keyed stack-profile cache (`.cc-sessions/index/`); LSP servers for Java, Ruby, C#, PHP, Swift | `detect-stack.sh`, `.lsp.json` |
| 10 | measured, not merged | Merge research-critic and design-critic into critic modes, if evals hold. Declined: each needs a tool the reject critic must not carry (see below) | `evals/research-critic-*`, `evals/design-critic-defect`, `agents.reference.md` §11.1 |
| 11 | 3.22 ✅ | Goal intake (`goals.sh intake`: risk, acceptance, assumptions); `plan --goal` maps each criterion to an Outcome | `scripts/goals.sh`, `skills/research/*`, `skills/plan/*`, `agents/critic.md` |
| 12 | 3.22 ✅ | Research fast path (`goals.sh fastpath`): a concrete, low-risk goal goes straight to `plan --goal` | `scripts/goals.sh`, `scripts/next-state.sh`, `skills/next/*` |
| 13 | 3.22 ✅ | Plan defaults from check outcomes (`plan-defaults.sh`): recurring rules and escalations floor a new plan's risk and checks | `scripts/plan-defaults.sh`, `skills/learn/*`, `skills/plan/*`, `scripts/tasks.sh` |
| 14 | 3.22 ✅ | Fan-out on the deep path only (`tasks.sh fanout`): waves on `risk: deep` or `--parallel` | `scripts/tasks.sh`, `skills/build/*` |

Each item: bats coverage, an eval in `evals/` where behaviour changes, `ci-local.sh` green.

**Item 10 result (2026-12-12).** Three eval cases now measure what the specialised critics do, with-arm only, 3 runs each, before any merge:

| Case | What it plants | Pass rate |
|---|---|---|
| `research-critic-uncited` | a `scope:` claim ("reduces p99 latency by 73%") with no source behind it | 3/3, verdict CITATIONS_MISSING naming the claim |
| `research-critic-sourced` | three sourced claims on three domains, verbatim spans | 3/3, verdict PASS, every URL probed LIVE through WebFetch |
| `design-critic-defect` | a grayscale screenshot with a #F4F4F4 "Start free" CTA against a playful coral/teal `DESIGN.md` | 3/3, verdict REWORK on the static fallback |

The first sourced-case fixture cited one domain and scored 0/3: the critic applied its own §2.4 single-domain rule. The fixture was fixed, and the rule held.

No merge. The critic's tools are Read, Grep, Glob and Bash. research-critic's PASS depends on WebFetch probes, and design-critic's primary path drives the live page through Playwright MCP. Agent `tools:` are per file, so one critic carrying both modes would carry both grants in every mode, including `reject`, which reads untrusted diffs. That is network egress and browser control on the role `agents.md` §1.1 holds to its read-only tools line. A design MODE limited to the static fallback would need no new tool but would drop live navigation, a loss these evals cannot measure without a browser. The cases stay in `evals/` as the baseline for any later attempt.

### 8.1 Decisions on the remaining candidates (3.22)

| Candidate | Decision | Why |
|---|---|---|
| §3 REVIEW / §6 fast path: critic only on deep or when gates disagree | Declined. Every path keeps the adversarial critic; risk changes its model and effort (`loop.reference.md` §Risk paths) | The critic is the only check that reads intent against the diff. A fast path with no critic leaves held-out checks as the sole guard against reward hacking (§5) |
| §6 deep path: threat-model pass | Covered by the `check` survey fan-out, which runs on the deep path only and includes a `security` lens (auth, injection, secrets, rules files) | A separate per-plan threat model would repeat that lens; blitz's own threat model lives in `security.md` |
| §6 escalation ladder keyed to attempts (default, effort high, opus) | Kept the existing fix ladder: rounds 1–3 resume the same sonnet `dev`, at effort high on deep plans; rounds 4–5 spawn fresh on opus | Same shape (cheap first, stronger later). Resuming keeps the failing context, which the attempt-keyed ladder drops. The ~40% figure (U) was never measured here |
| §2 `--fallback-model` in `loop-run` | No dedicated flag. `loop-run.sh` passes unknown flags through to `claude -p`, so `--fallback-model sonnet` works today | A fixed default would silently change the model mid-loop and reset the prompt cache |
| §2 PreModelSwitch guard | Prevention, not a hook: every model-invokable skill is `model: inherit`, enforced by `skill-frontmatter-validate.sh`, and slash-only skills that pin must say so | Nothing in the loop switches models on its own, so a guard would only fire on a human `/model` |
| §1 `CLAUDE_CODE_RESUME_INTERRUPTED_TURN=1` on exit 143 | Not set. `loop-run.sh` counts 143 as a failed tick and the next tick re-derives state from `next-state.sh` (§8 item 6) | Replaying a half-finished turn can repeat a commit or a `tasks.sh` write; re-deriving is idempotent |
| §9 risk threshold calibration | Data now collected: each `loop-ticks.jsonl` line carries `risk`, and `loop.reference.md` §Loop circuit breaker gives the per-class `jq` | Thresholds stay at their defaults until real runs exist |

## 9. Risks and open questions

- Verified evidence for the GitClear, efficiency and reward-hacking items is single-pass (U). The tool licences in §7 were checked against package metadata on 2026-12-12.
- The harness findings come from one author's web-app experiments and may not carry over to other languages or to existing codebases.
- The risk classifier's thresholds are guesses. Each tick now records its `risk` class; calibrate on `loop-ticks.jsonl` once real runs exist.
- No measured evidence that a reuse gate improves benchmark scores. The `evals/` reuse cases check that the gate fires, not that it raises quality. The argument rests on the GitClear trend plus the reasoning that wider context leads to more reuse.

## Sources

Primary:
- code.claude.com/docs/en/{sub-agents, agents, worktrees, hooks, headless, cli-reference, skills, costs}
- anthropic.com/engineering/{effective-harnesses-for-long-running-agents, harness-design-long-running-apps, multi-agent-research-system}
- platform.claude.com/docs/en/about-claude/models/optimizing-for-cost-and-intelligence
- claude.com/blog/maximizing-the-value-of-your-claude-code-sessions
- metr.org/time-horizons, metr.org/blog/2026-11-20-q4-2026-capability-update, metr.org/blog/2025-06-05-recent-reward-hacking
- epoch.ai/benchmarks/swe-bench-verified
- arXiv 2511.21654 (EvilGenie), 2601.20103 (evaluator locking), 2603.11337 (TRACE)
- ICLR 2025 LLM-Modulo self-critique paper
- gitclear.com/the_ai_code_quality_maintainability_gap
- jscpd 5.0.11 README

Secondary:
- devclass.com (GitClear 2025)
- simonwillison.net/2026/Feb/19/swe-bench
- pistack.xyz (duplication tool comparison)
