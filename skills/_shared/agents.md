# Agents: roster, spawn contract, execution policy

Canonical protocol for every `Agent()` spawn and `Workflow` dispatch in blitz. Skills that spawn agents follow this file; agent definitions in `agents/*.md` implement it. Siblings: [loop.md](/_shared/loop.md) (tasks.json, `next`, gate), [sessions.md](/_shared/sessions.md) (session records, messaging, feed), [quality.md](/_shared/quality.md) (checks, ratchet, structural done), [security.md](/_shared/security.md) (trust boundaries TB-1…TB-5), [output.md](/_shared/output.md) (OUTPUT STYLE line, feed schema).

Platform facts cite code.claude.com and the Claude Code changelog at 2.1.296 (Oct 2026).

---


> **Reference:** [agents.reference.md](agents.reference.md) carries the rest of this protocol: The 11-item spawn spec, prompt boilerplate, the reply contract and status enum, `--parallel` preconditions and wave execution, worktree platform facts, the Workflow dispatch contract, the fix loop, deviations, and anti-patterns. Load it when you need one of those; this file is the contract every consumer obeys.

## 1. Roster and model routing

### 1.1 Blitz plugin agents

| Agent | Model · effort | Tools | Purpose | Notes |
|---|---|---|---|---|
| `blitz:dev` | sonnet · medium; opus · high on fix rounds 4–5 | Read, Write, Edit, Bash, Glob, Grep, ToolSearch | Implements one task from `tasks.json` | Role passed in the prompt as `ROLE: backend\|frontend\|infra\|test`, with `skills/build/references/<role>.md` inlined below it. `experimental.cacheTtl: 1h`. |
| `blitz:test-writer` | sonnet · medium | Read, Write, Edit, Bash, Glob, Grep | Writes or fixes tests for one task | Verification-first oracle ([agents.reference.md](agents.reference.md) §3.6); `ESCALATE: oracle-underivable` maps to `blocked_reason`. Anti-mock guidance from [quality.md](/_shared/quality.md). `experimental.cacheTtl: 1h`. |
| `blitz:critic` | `--mode reject`: opus · high (medium on small green diffs); `--mode survey`: sonnet · medium; `MODE: plan-review`: opus · high (sonnet · medium at `risk: fast`) | Read, Grep, Glob, Bash (read subset) | Fresh-context evaluator | No Write/Edit. `omitClaudeMd: true`, `memory: project`. Runs `tasks[].verify[]` through `scripts/tasks.sh verify`. Reject must emit `LGTM` before `check` reports PASS. Prompted to flag only correctness and requirement gaps; style findings are parked. |
| `blitz:research-critic` | sonnet · medium | Read, Grep, Glob, Bash, WebFetch | Refutes research claims against sources | The only blitz agent with WebFetch. Every reply is `source_trust: untrusted`. Kept out of `critic` modes so the reject critic gains no egress ([agents.reference.md](agents.reference.md) §11.1). |
| `blitz:design-critic` | sonnet · medium | Read, Grep, Glob, Bash, Playwright MCP | Evaluates rendered UI against `design-criteria.md` | Browser via Playwright MCP only; no source edits. Kept out of `critic` modes for the same reason ([agents.reference.md](agents.reference.md) §11.1). |

Consumer-project `CLAUDE.md` loads for `dev` and `test-writer` (they must follow project conventions) and is omitted for every critic (the reviewed project must not steer the verdict). Plugin agents ignore `permissionMode`, `hooks`, and `mcpServers` frontmatter; a user who needs those fields copies the agent file to `~/.claude/agents/`.

### 1.2 Built-in subagent types

| Type | Tools | Model | Use for |
|---|---|---|---|
| `Explore` | Read, Grep, Glob, read-only Bash | haiku | Codebase search whose result is returned as text |
| `Plan` | Read, Grep, Glob, read-only Bash | inherits | Plan-mode pre-flight research |
| `general-purpose` | all | inherits | Read + write work that fits no blitz role (research notes, doc drafts) |

`statusline-setup` and `claude-code-guide` are harness-invoked; never select them from a skill.

Model routing matrix (was §1.3): [agents.reference.md](agents.reference.md) §11.

### 1.4 What subagents never receive

Subagents never get `AskUserQuestion`, `Workflow`, `ScheduleWakeup`, the Task tools, or `TodoWrite`; `agent-frontmatter-validate.sh` rejects an agent file that lists one. The platform lets subagents spawn subagents up to three layers below the main conversation; blitz does not: no blitz agent lists `Agent`, so every fan-out originates on the main thread, which owns state and the fan-out gate ([agents.reference.md](agents.reference.md) §4.4). An operator who wants the platform to enforce that for every agent sets `CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH=1`. Subagents do not inherit skills; one needed on every run goes in `skills:` frontmatter ([agents.reference.md](agents.reference.md) §3).

Visibility (was §1.5): [agents.reference.md](agents.reference.md) §12.

---

## 2. When to spawn

| Situation | Do this | Not this |
|---|---|---|
| Diff describable in one sentence, ≤5 files | Inline on the main thread (`build` inline path) | Spawning `dev` for a one-liner |
| One open task with `files[]` and `verify[]` | One `dev` with fresh context, sequential | Batching several tasks into one agent |
| `tasks.sh fanout` says `waves` (`risk: deep`, or the user's `--parallel`), ≥3 open tasks with pairwise-disjoint `files[]`, `worktree.baseRef: head` | `build` waves → `build-wave.js` or `Agent()` fan-out, cap 4 | Fan-out on a standard or fast plan the user did not flag; parallel dispatch on overlapping files |
| Independent read-only surveys (audit pillars, review lenses, research refuters) | `Workflow` `parallel()` when present, else `Agent()` pool | Sequential single-agent scan of everything |
| Verdict before PASS | `critic --mode reject` (opus), fresh context | Main thread grading its own diff |
| Codebase lookup returned as text | `Explore` | `general-purpose` on haiku-class work |
| Findings that must land in a file | `general-purpose` or a blitz role with Write | `Explore` (cannot Write; fails silently) |

Rules of thumb:

1. The main thread owns state. Only it edits `docs/plans/*/tasks.json` (through `scripts/tasks.sh`) and `progress.md`; dev agents carry both in their never-edit list.
2. If the agent needs Write or Edit, it is `general-purpose` or a blitz role that lists Write. Anything else returns text and the main thread writes the file.
3. Never retry the same prompt after `error_max_turns`; narrow the scope or stop.
4. Multi-agent is the exception; sequential single-agent with fresh context is the default. Fan-out is a deep-path tool ([loop.reference.md](loop.reference.md) §Risk paths). The evidence, and the wave preconditions, are in [agents.reference.md](agents.reference.md) §5.

---
