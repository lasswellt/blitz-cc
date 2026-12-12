# agents reference

Detail split out of [agents.md](agents.md) so the contract every skill loads stays small. The agent roster, the model-routing matrix, and when spawning is warranted at all lives there; everything below is loaded on demand.

---

## 3. Spawn contract and prompt boilerplate

### 3.1 The 11-item spec

Every `dev` / `test-writer` spawn carries all eleven items. **Items 6, 7, 9, 10 and 11 arrive through the hook**, not the prompt: `hooks/scripts/subagent-context.sh` injects [spawn-invariant.md](spawn-invariant.md) on `SubagentStart`, so they are byte-identical per spawn and stay cached. `build` assembles the rest from `tasks.json`. A spawn missing one of items 1–5 or 8 is a bug in the skill, not in the agent. When the hook is disabled (`BLITZ_DISABLE_SPAWN_INVARIANT=1`) or the spawn is not a blitz agent, inline the invariant content instead.

| # | Item | Source |
|---|---|---|
| 1 | Task id (`T-003`) | `tasks[].id` |
| 2 | Title | `tasks[].title` |
| 3 | `ROLE: <role>` followed by the inlined `skills/build/references/<role>.md` | `tasks[].role` |
| 4 | `SCOPE_FILES:` the exact `files[]` list; edits outside it are a `DONE_WITH_CONCERNS` at best; more than 3 files outside it → `ESCALATE: scope-expansion-needed` | `tasks[].files` |
| 5 | `verify[]` commands, verbatim, with timeouts | `tasks[].verify` |
| 6 | Never-edit list: `docs/plans/*/tasks.json`, `docs/plans/*/progress.md`, `.cc-sessions/**`, test files unless `role: test`, plus any project additions | `build` |
| 7 | Reply contract (§4) with the status enum | this file |
| 8 | Budget block (§3.3) | weight class |
| 9 | Commit format `feat(<slug>/<role>): T-003 <title>` with trailer `Task: <slug>/T-003`; one commit per task; `fix(<slug>/<role>): …` for auto-fix deviations | `build` |
| 10 | The canonical OUTPUT STYLE line from [output.md](/_shared/output.md), verbatim | `output.md` |
| 11 | Stop conditions: reply when `verify[]` passes; reply `BLOCKED` on `ESCALATE:`; stop before a new file when ≤3 tool calls remain | this file |

### 3.1b Preloaded skills

An agent that needs a skill on every run lists it in `skills:` frontmatter. The cost is the skill's full body injected per spawn, so this is deliberate, not a convenience: no blitz agent preloads one today, and none lists the `Skill` tool. `test-writer` is the contract a `dev` spawned with `ROLE: test` reads (`skills/build/references/test.md` points at it); it reaches `test-gen` material by path (`skills/test-gen/references/deterministic-tests.md`), not through a tool. Material an agent needs only sometimes is cited by path in the prompt or the agent body. The Task tools (`TaskCreate`/`TaskUpdate`/`TaskList`/`TaskGet`) and `TodoWrite` are off on current models unless `CLAUDE_CODE_ENABLE_TODO_TOOLS=1`, and v3 never uses them: `docs/plans/<slug>/tasks.json` is the task list.

### 3.2 Generic preamble (file-producing agents)

```
You are a <type> agent with Write access. Your task is INCOMPLETE if
{{OUTPUT_PATH}} does not exist and is non-empty when you finish.
Resolve any ${VAR} in the path with Bash before your first write; never
write to a literal placeholder path.
```

### 3.3 Weight classes and budget block

| Class | Use | File reads | Web searches | Tool calls | Output | Wall-clock |
|---|---|---|---|---|---|---|
| Light | Single pattern check, grep query, library summary | 8 | 5 | 15 | 150 lines | 3 min |
| Medium | Multi-file synthesis, review lens, research investigator | 15 | 8 | 25 | 250 lines | 5 min |
| Heavy | One task implementation, full audit pillar | 25 | 0 | 40 | 400 lines | 8 min |

Every spawn is in one class; a task that does not fit is split by file prefix, not given a bigger cap. Skills may override a cap with a one-line rationale in their SKILL.md. Turn budget is not an SDK parameter; bound it through read caps and output caps, and pass `max_turns` / `max_budget_usd` where the SDK exposes them.

Budget block, pasted near the top of every Medium/Heavy prompt:

```
BUDGET (<Light|Medium|Heavy>; agents.reference.md §3.3):
- Max file reads: <n>
- Max web searches: <n>
- Max tool calls: <n> (at <n-5>, finish the current step and reply)
- Max output: <n> lines
- Wall-clock: <n> minutes
```

Per-call output ceilings (safe single Write): sonnet ≤32 KB, opus ≤48 KB, haiku ≤16 KB. Above that, dispatch sectioned Edits; above ~1.3× that, split the source before spawning.

### 3.4 Write-as-you-go

Mandatory for Medium and Heavy agents whose deliverable is a file.

```
WRITE-AS-YOU-GO (MANDATORY):
1. Before your first tool call, stub the output file with a header line
   (or an empty JSON array for JSON outputs).
2. After each finding / phase / file, append to it.
3. Never accumulate in memory and write once at the end.
```

### 3.5 Confirmation line

For agents whose payload is a file the main thread will read: `CONFIRMATION: emit one line "<scope-id>: <N items written>". Do not echo findings.` Prevents the reply from re-transmitting the file.

### 3.6 Role-specific blocks

**Self-falsification (audit-style agents: `audit`, research-critic, `critic --mode survey` on counts).** Before recording a count-based, negative, or duplication finding, build a shell artifact and include it in the Evidence field. Count-based: `grep -n` and confirm hits are content, not path substrings; negative: grep a 4-char partial of the claim, any hit re-evaluates; duplication: require ≥35% of in-scope files and Read two alleged duplicates for structural equivalence. File counts use `grep -l … | wc -l`, hit counts use `grep -rn … | wc -l`; name which one you report. `Confidence: 0|25|50|75|100` on every finding; below 50 goes to `## Discarded Drafts`, clean checks go to `## Verified Clean`, not findings. Shell decides, not self-judgment. Not for `dev` (produces code, not claims).

**Verification-first oracle (`test-writer` in fix mode, any spec-fix dispatch).** Before editing, write the oracle: spec file, failing test ids, verbatim test source, current runner output, expected output derived from the assertions. If expected output is not derivable, reply `BLOCKED` with `ESCALATE: oracle-underivable`. Fix the implementation, never the assertions, `describe`/`it` names, or `expect(...)` lines; if the test looks wrong, `ESCALATE: test-assertion-suspect` and stop. After the fix, paste the passing runner output and stop.

### 3.7 Banned prompt patterns

1. Unbounded file set ("read all files", "scan the codebase").
2. Unbounded input (an entire diff or PR without a size cap).
3. "Write the full document at the end."
4. Consuming agent output without an existence check.
5. Retrying an identical prompt after `error_max_turns`.
6. A single Write above the per-call ceiling (§3.3).
7. Multiple tasks in one `dev` prompt.
8. A `dev` prompt that omits `SCOPE_FILES` or the never-edit list.

---

## 4. Reply contract and status enum

### 4.1 Status enum

| Status | Meaning | Main-thread action |
|---|---|---|
| `DONE` | Every `verify[]` command passed in the agent's run; edits stayed inside `SCOPE_FILES` | `tasks.sh verify <plan> <id>` re-runs verify on the main branch; on pass → `done`; on fail → fix round |
| `DONE_WITH_CONCERNS` | Verify passed but the agent touched files outside scope, made a Tier-2 deviation, or doubts the spec | Same as `DONE`, plus log each concern as a `Ruling:` candidate in `progress.md`; critic reads `concerns[]` |
| `NEEDS_CONTEXT` | Agent cannot proceed without information the prompt lacks (missing reference, ambiguous acceptance) | Answer once via `SendMessage` (same agent, same round) or re-spawn with the context; never counts as an attempt |
| `BLOCKED` | `ESCALATE:` condition, oracle underivable, dependency missing, or budget exhausted mid-task | `attempts++`; map `ESCALATE:` to `blocked_reason`; §8 decides fix round vs ruling |

Replies carry exactly one status. `PARTIAL` and `HEARTBEAT` markers are retired: budget exhaustion is `BLOCKED` with `blocked_reason: circuit-breaker` and `files_changed[]` listing what landed.

### 4.2 JSON reply block

Pasted verbatim near the end of every spawn prompt:

```
Return ONLY this JSON, nothing else (no markdown fence, no preamble):
{
  "status": "DONE|DONE_WITH_CONCERNS|NEEDS_CONTEXT|BLOCKED",
  "task": "T-003",
  "summary": "<one sentence, ≤50 words>",
  "files_changed": ["src/..."],
  "verify": [{"cmd": "...", "ok": true, "tail": "<≤200 chars>"}],
  "concerns": [{"severity": "low|med|high", "where": "path:line", "what": "<≤200 chars>"}],
  "blocked_reason": null,
  "escalate": null,
  "commit": "<sha or null>",
  "source_trust": "trusted|untrusted"
}
```

`blocked_reason` uses the `tasks.json` vocabulary (`hard_spec | oracle-underivable | test-assertion-suspect | scope-expansion-needed | circuit-breaker | dependency-missing | ratchet:<metric>`). `escalate` holds the `ESCALATE:` line when present. Critics replace `verify`/`commit` with `verdict: "LGTM|REJECT"` and `findings[]` (survey: JSON list with `severity`, `where`, `what`, `evidence`). Rich artifacts (research docs, audit reports) go to a file referenced from `files_changed[]`, never inline.

### 4.3 TB-3: agent output is not higher-trust than what it read

A subagent that fetched a URL, read a diff, or read arbitrary project files is a conduit for that content. The main thread and every fan-out do the following regardless of who sent the reply ([security.md](/_shared/security.md) §TB-3):

1. Agents that processed untrusted input set `"source_trust": "untrusted"` (research-critic always; `critic` on external diffs; `dev` on files outside the repo). Absent means `trusted`.
2. Any reply field interpolated into a downstream prompt or shell command is capped at 200 chars and injection-scanned: `summary`, `concerns[].what`, `escalate`. `files_changed[]` entries are validated as repo-relative paths, never executed.
3. The main thread validates the reply with `jq` before reading any field. A reply that does not parse is `MALFORMED`.

### 4.4 Output classification and gate

| Outcome | Definition | Action |
|---|---|---|
| SUCCESS | Reply parses, status present, referenced files exist and are non-empty | Consume |
| MALFORMED | Reply does not parse or lacks `status` | Failure; do not retry the same prompt |
| EMPTY | Expected output file is zero-byte | Failure (crash or budget hit before first write) |
| MISSING | No reply / no file after wall-clock + 30 s | Failure |
| TIMEOUT | Wall-clock exceeded, file non-empty | Treat as `BLOCKED` with `circuit-breaker`; `files_changed` = best effort |

Fan-out gate (`MISSING_COUNT` = MALFORMED + EMPTY + MISSING): N=1 → abort on 1; N=2 → warn on 1, abort on 2; N=3 → abort on 2; N≥4 → abort at ⌈N/2⌉. Skills do not define their own thresholds. Main-thread check before consuming any file-producing agent:

```bash
for f in "${EXPECTED_OUTPUTS[@]}"; do
  [ -s "$f" ] || { echo "MISSING: $f" >&2; MISSING_COUNT=$((MISSING_COUNT+1)); }
done
[ "$MISSING_COUNT" -ge "$THRESHOLD" ] && { echo "ABORT: $MISSING_COUNT/${#EXPECTED_OUTPUTS[@]} agents failed"; exit 1; }
```

Under `Workflow`, `schema:` validation plus `null`-on-throw and `.filter(Boolean)` replace this block.

---

## 5. Sequential by default; the parallel exception

**Why sequential is the default.** The platform docs put agent teams at roughly 7× the tokens of a single session when teammates run in plan mode, and recommend a single session or subagents for sequential work, same-file edits, or many dependencies. A 33,596-agent-PR study put cross-agent conflicts at 41.7% against 19.8% intra-agent, 42% of them structural. The defenses that worked were file scoping, worktrees, sequential merge and `merge-tree` preflight, which is exactly what waves require before they run. Waves are also gated by risk: `tasks.sh fanout` selects them only for a `risk: deep` plan or when the user passed `--parallel` ([loop.reference.md](loop.reference.md) §Risk paths).


### 5.1 Default: one `dev` per task, fresh context

`build` walks `tasks.json` in dependency order (Kahn layering on `depends_on`; a cycle is a hard failure with a cycle report, never partial execution) and dispatches one `dev` per open task, sequentially, each with a fresh context. Between tasks the main thread, on the main branch: runs `tasks.sh verify`, updates `tasks.json` and `progress.md`, commits with the `Task:` trailer, and arms `gate.json` per [loop.md](/_shared/loop.md). Nothing about a task's outcome is carried in the next agent's context except what `tasks.json` and `progress.md` say.

Why sequential: superpowers SDD ("never dispatch multiple implementers in parallel"); merge-conflict study of 33,596 agent PRs: cross-agent conflicts 41.7% vs 19.8% intra-agent, 42% structural and not mechanically resolvable.

### 5.2 Wave preconditions

All of the following, checked by `build` Phase 0 after `tasks.sh fanout` returned `waves`; any miss falls back to sequential with a one-line reason:

1. ≥3 open tasks whose `files[]` are pairwise disjoint (exact path match; a shared barrel or config file disqualifies both).
2. `worktree.baseRef: "head"` in project settings (default `fresh` branches from `origin/<default>` and silently drops uncommitted main-branch state; `doctor` warns).
3. No other live session on the plan ([sessions.md](/_shared/sessions.md) conflict matrix).
4. Cap 4 concurrent `dev` agents per wave; excess tasks queue by priority `schema/type > server > store > component > test`.

### 5.3 Wave execution

1. Wave N = tasks whose `depends_on` are all `done`; dispatch via `build-wave.js` (§7) or an `Agent({isolation: "worktree"})` pool, one task per agent, `SCOPE_FILES` = that task's `files[]`.
2. Barrier: no wave N+1 task starts until every wave N agent replied.
3. Sequential merge, in task order: for each branch, `git merge-tree --write-tree <main> <branch>`; on conflict, do not merge: mark the task `BLOCKED` with `blocked_reason: scope-expansion-needed`, write a `Ruling:` line, continue with the next branch. Clean trees merge with `--no-ff`, then `tasks.sh verify` on main before the task flips to `done`.
4. Main thread only: `tasks.json`, `progress.md`, commits on main, `gate.json`. Agents commit inside their worktree on `build/<slug>/<role>` and never touch plan files.
5. Wave end: emit the phase one-liner (`build wave 2/3 · 3/4 done`), append `task_complete` feed lines, commit `feat(<slug>): wave N`.

Waves earn their bookkeeping only when `depends_on` edges are real. Flat pools (audit pillars, review lenses, research investigators) use a single `parallel()` or one background pool with a completion check, not waves.

---

## 6. Worktrees (platform facts)

Blitz manages no worktree lifecycle of its own. What the platform does:

- `Agent({isolation: "worktree"})` and `Workflow` `agent(prompt, {isolation: "worktree"})` create the worktree under `.claude/worktrees/<id>`, branching from `origin/<default>` unless `worktree.baseRef: "head"`.
- The platform locks a worktree while its agent runs and sweeps unlocked ones by `cleanupPeriodDays`. Never remove a worktree returned by `claude agents --json`; it holds uncommitted work.
- `${CLAUDE_PROJECT_DIR}` stays at the launch root for hooks; `cwd` in hook stdin follows the worktree. Hook scripts that resolve plan paths use `${CLAUDE_PROJECT_DIR}`, never `cwd`.
- **Blitz registers no `WorktreeCreate` hook, and must not.** Configuring one *replaces* the platform's `git worktree` creation entirely: the hook owns the checkout, must print the created directory as the last non-empty line of stdout, and "if the hook fails or produces no path, worktree creation fails with an error". A configured hook also makes the platform skip [`.worktreeinclude`](https://code.claude.com/docs/en/worktrees#copy-gitignored-files-into-worktrees). There is no observe-only mode. The event's only extra input field is `name` (a slug); `worktree_path` and `branch` do not exist on it. Register `WorktreeCreate` only to drive a non-git VCS, and then implement the whole checkout.
- `WorktreeRemove` **is** additive for git worktrees (the platform still runs `git worktree remove`). Its input carries the real `worktree_path`. A non-zero exit **fails the removal** when the directory still exists afterwards, so `worktree-remove.sh` always exits 0 and does its branch cleanup best-effort.
- Stale-branch collision (GH#51596: an 8-hex `worktree-agent-<id>` branch reused from a prior session) is a **pre-flight** check, not a creation veto: `doctor` D-314 and `build` Phase 0.4 scan `git for-each-ref` before a wave dispatches. `BLITZ_ALLOW_WORKTREE_COLLISION=1` downgrades it to a warning.
- Background sessions (`claude --bg`, `/bg`) auto-isolate into the same directory; `worktree.bgIsolation: "none"` disables that when a skill owns isolation.
- `build/<slug>/<role>` is a label the agent puts on its commits and branch name inside the prompt; it is not a branch blitz creates, tracks, or prunes. `sessions worktrees` lists what the platform left behind.

---

## 7. Workflow dispatch contract

`Workflow` is a deterministic JS orchestration primitive (`agent()`, `parallel()`, `pipeline()`, `phase()`, `log()`) with `schema:` structured output, `null`-on-throw, and same-session `resumeFromRunId`. It is a research preview, off by default on Enterprise, and per-user opt-in gated, so blitz treats it as a capability-gated fast path over the always-present `Agent()` path.

### 7.1 Hard constraints

1. Main thread only. A subagent cannot call `Workflow`. Only slash-invoked orchestrators (`build`, `check`, `audit`, `research`, `site-audit`) dispatch through it; single-spawn skills do not.
2. The script is sandboxed: no filesystem, no `Date.now()`, `Math.random()`, argless `new Date()`, `import()`, or Node API. It cannot touch `.cc-sessions/`, `tasks.json`, or `gate.json`.
3. Spawned agents are not sandboxed: full Read/Write/Bash per their agent definition; they stub-and-append their own files exactly as under `Agent()`.
4. Opt-in is satisfied by skill instructions: a SKILL.md that says "call Workflow" counts. First-trigger confirmation stays platform-controlled.

### 7.2 Tool API (2.1.296)

| Item | Value |
|---|---|
| Concurrency | `min(16, cores-2)`; override `CLAUDE_CODE_WORKFLOW_MAX_CONCURRENT_AGENTS=<1..256>`; excess `parallel()` items queue |
| Lifetime cap | ≤1000 agents per run; ≤4096 items per `parallel()`/`pipeline()` call |
| Per-agent routing | `agent(prompt, {label, phase, model, effort, agentType, isolation, schema})`; blitz scripts set `model` and `effort` on every call; matrix at [agents.reference.md](agents.reference.md) §11. `CLAUDE_CODE_WORKFLOW_SUBAGENT_MODEL` (≥2.1.296) overrides every `model` in the run |
| Display | `meta.phases[].title` must match each `phase()` exactly or the agents get their own unnamed group; `label` is the row name in `/workflows` and the background workflow row (≥2.1.281) |
| Budget | `{ total, spent(), remaining() }`; `spent()` shared with the main loop |
| Nesting | `workflow(name | {scriptPath}, args)` one level only |
| Resume | `resumeFromRunId` same-session; replays completed agents from cache until the first prompt that differs, then re-runs that agent and everything after it. Keep `args` deterministic (sorted rosters, no clock labels) |
| Usage-limit pause | Interactive subscription sessions pause and resume (≤2 waits); `-p`, background, Remote Control fail the agent → `Agent()` fallback |
| Headless | `claude -p` shows no approval; needs a `Workflow(blitz:<name>)` allow rule, auto mode, or bypass. `next --loop` sets `BLITZ_DISPATCH=agent` when no rule exists |

### 7.3 Plugin workflows

Files under `workflows/` at the plugin root, invoked as `/blitz:<meta.name>` with structured `args`. `export const meta = { name, description, phases }` is the first statement and a pure literal; inputs come only from the `args` global; agents may return `null`; filter or mark `ok: false`. Load `/workflow-authoring` before editing; `/reload-skills` re-reads the directory in a live session.

| File | Command | Invoked by | `args` |
|---|---|---|---|
| `workflows/build-wave.js` | `/blitz:build-wave` | `build` waves (`risk: deep` or the user's `--parallel`), one call per wave | `{ plan, wave, tasks:[{id, role, prompt}], replySchema }` |
| `workflows/review-fanout.js` | `/blitz:review-fanout` | `check`, survey lenses at plan scope with `risk: deep` | `{ lenses:[{name, prompt}], sequential, criticPrompt, surveySchema, criticSchema }` |
| `workflows/audit-sweep.js` | `/blitz:audit-sweep` | `audit`, every run (no plan risk; [loop.reference.md](loop.reference.md) §Risk paths) | `{ roster:[{name, prompt}], findingsSchema }` |
| `workflows/site-audit.js` | `/blitz:site-audit-lenses` | `site-audit` Phase 3, once per audit after the collectors ran | `{ out, url, app, competitors:[url \| {name, url, reason}], source, findingSchema, lenses?, tool?, rubric? }`; returns `{ lenses, benchmark, deduped, verdicts, completeness }` |

### 7.4 Hybrid wrapper boundary

```
skill (main thread)
 ├─ Bash: session record, feed task_start, task inventory, precondition checks   [pre]
 ├─ Workflow({script}): parallel()/pipeline() dispatch + schema validation        [dispatch]
 │    └─ agent() × N → real subagents → own findings I/O
 ├─ Read: validated return objects + agents' files                                [post]
 └─ Bash: tasks.sh verify, progress.md, commits, gate.json, feed task_complete    [post]
```

The skill owns all filesystem and clock state; `Workflow` owns dispatch and schema validation; agents own their own findings I/O. Timestamps arrive through `args` or are stamped after return.

### 7.5 Capability gate and fallback

```
USE_WORKFLOW = (Workflow tool present) AND (BLITZ_DISPATCH != "agent")
USE_WORKFLOW is forced ON when BLITZ_DISPATCH == "workflow"   # error if absent
```

On any dispatch failure (tool absent, script error, abort, `CLAUDE_CODE_DISABLE_WORKFLOWS=1`) fall back to the `Agent()` path; never hard-fail the skill. Log `detail.dispatch: "workflow"|"agent"` on the feed `task_start` line.

### 7.6 Prompt invariants carried into `agent()`

Identical to `Agent()`: the 11-item spec for dev/test-writer, the OUTPUT STYLE line, the JSON reply block (prefer `schema:` over `jq`), explicit `opts.model` per the routing matrix (§11), a `budget` ceiling and an explicit round limit on any loop, `isolation: "worktree"` only under §5.2 preconditions.

### 7.7 Escape hatches

| Setting | Default | Effect |
|---|---|---|
| `BLITZ_DISPATCH` | `auto` | `workflow` forces `Workflow` (error if absent); `agent` forces `Agent()` |
| `CLAUDE_CODE_WORKFLOW_MAX_CONCURRENT_AGENTS` | `min(16, cores-2)` | Platform concurrency cap (1–256) |
| `CLAUDE_CODE_DISABLE_WORKFLOWS` | unset | `1` disables workflows platform-wide; every skill takes `Agent()` |
| `worktree.baseRef` | `fresh` | `head` required for `build` waves |
| `worktree.bgIsolation` | platform default | `none` stops background-session auto-isolation |
| `disableAgentView` / `CLAUDE_CODE_DISABLE_AGENT_VIEW=1` | off | Agent view off; `sessions` falls back to `.cc-sessions/sessions/*.json` |

### 7.8 Background dispatch

`claude --bg "/blitz:build demo"` or `/bg` from a session runs a skill as one row in agent view (`claude agents`); `claude --agent dev --bg "…"` runs a blitz agent as the main-session agent. Manage with `claude attach|logs|stop|respawn|rm <id>`. A row's one-line summary is haiku-generated from recent output, and spawned subagents are not separate rows, so the orchestrator emits the [output.md](/_shared/output.md) phase one-liner often enough that the row reads true (`build wave 2/3 · 3/4 done`).

Off-screen alerts: `PushNotification` (deferred tool; load via `ToolSearch`; no-op without Remote Control; hooks cannot call it) fires only at human-escalation points (a `BLOCKED` task after round 5 and a Tier-4 escalation), never on completion.

---

## 8. Fix loop and escalation

Applies after a `dev` or `test-writer` reply when `tasks.sh verify` fails or `critic --mode reject` returns `REJECT`.

| Round | Who | How | Context |
|---|---|---|---|
| 1 | same `dev` (sonnet) | `SendMessage` to the agent with the failing `verify` tail (≤200 chars) and the critic finding, one item per message | resumed |
| 2 | same `dev` | same | resumed |
| 3 | same `dev` | same; on failure `attempts` reaches 3 → `status: blocked`, `blocked_reason: circuit-breaker` unless the operator or `next --loop` continues | resumed |
| 4 | fresh `dev` on opus | new spawn, full 11-item spec plus `progress.md` tail (last 3 rounds' verify tails and rulings) | fresh |
| 5 | fresh `dev` on opus | same; then adjudicate | fresh |
| after 5 | main thread | `Ruling:` line in `progress.md` naming the decision (`descope`, `split`, `spec-defect`, `defer`); task stays `blocked` with the ruling's reason; `PushNotification` if configured | n/a |

Rounds 1–3 run at effort `medium`, or `high` when the plan's `spec.md` says `risk: deep` ([loop.reference.md](loop.reference.md) §Risk paths); rounds 4–5 are always opus `high`.

Rules:

- A `NEEDS_CONTEXT` reply is answered in place and does not consume a round. A `BLOCKED` reply with `ESCALATE:` skips straight to a ruling when the reason is Tier 3 or 4 (§9); otherwise it counts as a failed round.
- Resume payloads state remaining work explicitly ("verify item 2 failing: <tail>; fix `src/x.ts` only"); a bare "continue" burns the budget on rediscovery.
- Never retry an unchanged prompt. Each round changes at least the evidence tail.
- The critic runs fresh each time; it is never resumed and never sees its previous verdict. `check` reports PASS only after `critic --mode reject` emits `LGTM` on the final state; survey findings are parked as `concerns`, not gates.
- Stuck detection: no reply within wall-clock + 30 s → `SendMessage STATUS?`; no answer in 90 s → classify `MISSING`, do not wait further.

---

## 9. Deviations and rulings

A dev agent that meets something the task did not cover acts by tier; the tier maps to the reply status and to what the main thread writes in `progress.md`.

| Tier | Situations | Agent action | Reply status | Main thread |
|---|---|---|---|---|
| 1 Auto-fix | Blocking bug in existing code, missing import/export, obvious type error, barrel entry, test broken by own change | Fix, commit separately `fix(<slug>/<role>): <what> (during T-003)` | `DONE` | Nothing |
| 2 Auto-add | Helper not in the task, error handling a dependency needs, extra type, related fix <20 lines | Do it, list under `concerns[]` with `severity: low` | `DONE_WITH_CONCERNS` | Log a `decision` feed line; `Ruling:` only if the concern changes scope. >30 new lines promotes to Tier 3 |
| 3 Escalate | New module boundary, public API contract change, >3 files outside `SCOPE_FILES`, contradictory acceptance, another task's files, performance redesign | Stop; `escalate: "ESCALATE: <what>; options: a|b"` | `BLOCKED` (`scope-expansion-needed` or `hard_spec`) | Ruling required before any retry; `plan` may split the task |
| 4 Never auto-fix | Auth/security rules, schema migrations, breaking shared APIs, env vars, new dependencies, license-affecting changes | Stop; escalate with the completed work described | `BLOCKED` (`hard_spec`) | Ruling requires the operator; `next --loop` skips the task and prints the escalation |

`Ruling:` lines are append-only in `progress.md`: `Ruling: <decision>; <why> (T-003, round N)`. `learn` harvests rulings into `docs/solutions/`. Priority when several deviations arrive at once: blocking bugs > missing critical checks > blockers for dependent tasks > convention issues; wider file impact first within a level.

---

## 10. Anti-patterns

| Anti-pattern | Cost | Fix |
|---|---|---|
| Subagent Reads a whole file when a range suffices | 500–5K tokens | `offset` + `limit` |
| Raw tool output pasted into the reply | Multiplies per agent | Reply contract caps; tails ≤200 chars |
| Reply restates the task prompt | ~200 tokens | Contract omits preamble |
| Progress prose ("I am now analyzing…") | 50–300 tokens/step | OUTPUT STYLE line |
| Main thread keeps every raw reply in context | Compounds across N | Consume `summary` and `status`; rest goes to files |
| Bulk-enabling MCP servers in an agent | ~18K tokens/turn/server | `ToolSearch` lazy load |
| Preloading every skill body | 25K+ tokens | `skills:` only where needed on every run |
| Default-inheritance opus on haiku-class work | 5× per token | Explicit `model:` in every spawn |
| Parallel `dev` agents on overlapping files | Structural merge conflicts | §5.2 preconditions or sequential |
| Dev agent editing `tasks.json` / `progress.md` in a worktree | Multi-writer corruption of plan state | Never-edit list; `tasks-guard.sh` denies the write |
| Grading your own diff on the main thread | Self-approval bias | Fresh-context `critic --mode reject` |
| Mocking the dependency under test to make `verify[]` pass | Green tests, broken behavior | Anti-mock rows in [quality.md](/_shared/quality.md); non-test check in `verify[]` |
| Infinite fix loop on one task | Unbounded spend | §8: 3 rounds same agent, 2 on opus, then a ruling |
| Fan-out because it looks thorough | ~7× tokens vs one session | §2: spawn when the table says so |

## 11. Model routing matrix

Every `agents/*.md` and every dynamic `Agent({model})` sets `model:` explicitly, so routing and cost stay deterministic whatever the main thread runs. Resolution order: `CLAUDE_CODE_SUBAGENT_MODEL` env > per-invocation `model` > agent frontmatter `model:` > main-conversation model. Workflow agents read `CLAUDE_CODE_WORKFLOW_SUBAGENT_MODEL` first (≥2.1.296); blitz never sets it, and an operator who does overrides every per-agent choice below.

Family aliases resolve to the newest model in the family:

| Alias | Resolves to | Context | $/Mtok in · out · cache read | Since |
|---|---|---|---|---|
| `haiku` | Claude Haiku 5.5 (`claude-haiku-5-5`) | 1M | 0.10 · 0.50 · n/a (prompts over 100K: 0.50 · 2.50) | 2.1.293 |
| `sonnet` | Claude Sonnet 5.5 (`claude-sonnet-5-5`) | 1M | 2 · 10 · 0.10 | 2.1.284; cache-read price cut in 2.1.296 |
| `opus` | Claude Opus 5.5 (`claude-opus-5-5`) | 1M | 4 · 20 · 0.20 | 2.1.280 |

Sonnet 5.5 is half the price of Opus 5.5 on input and output and half again on cache reads. That is why every implementation and survey lane is sonnet, and opus is kept for the one call whose cost of being wrong is a shipped defect. All three default to a 1M window, so the old `[1m]`-inheritance load failure no longer bites on the 5.5 family; the explicit `model:` rule stays because inheritance would put every spawn on the operator's (usually opus) model and at the operator's effort.

| Work | Model | Effort | Why |
|---|---|---|---|
| Triage, classification, one-line summaries, `next` row selection | haiku | low | Single-shot pattern-following; cheapest lane |
| Deterministic check-lane collection (`det-*`, `check:*`) | haiku | low | Running a registry row's `detection.command` and reporting `{id, exit_code, stderr_head}` is bookkeeping, not judgement. Keep the semantic lane and the verdict on the session model. |
| Retrieval research (`library-docs`, `web-researcher`, `infra-analyst`), gap-fill | haiku | medium | Multi-step search. Anthropic documents Haiku 5.5 at `low` skipping searches and stopping early in long agent prompts; `medium` roughly halves early stopping. Put today's date in the prompt and keep it under 100K tokens (the price steps up 5×). |
| Build (`dev`), test-writer, `critic --mode survey`, research-critic, design-critic, `codebase-analyst` | sonnet | medium | Sufficient for implementation and survey-grade review |
| `critic --mode reject`, `critic MODE: plan-review`, fix rounds 4–5 | opus | high; reject critic `medium` on a diff ≤200 lines with every deterministic gate green and no risky path (`check` references §Critic effort); plan-review critic sonnet · `medium` at `risk: fast` (`plan` references §Plan review) | Adversarial verdict and stuck-loop recovery need depth. Escalate a stuck Sonnet to Opus rather than raising Sonnet to `xhigh`/`max`: Sonnet 5.5 at max used ~60% more output tokens than Opus 5.5 and cost more per task |
| Main thread running `build` / `check` / `next --loop` | operator's choice (`claude --model opus --effort high` recommended; `--model sonnet` for cost-bound loops) | operator's | Heavy reasoning is delegated; the main thread routes |

Effort is set per spawn: agent frontmatter `effort:`, the Agent tool's `effort` parameter (≥2.1.292), or `agent(..., {effort})` in a Workflow script. A spawn that omits it inherits the session effort, so an `--effort high` main thread would run every haiku collector at high. Fix rounds 4–5 pass `model: "opus", effort: "high"` together.

Cost controls that apply to every spawn:

- `subagentPromptCacheTtl: 1h` in project settings; `experimental.cacheTtl: 1h` on every blitz agent (≥2.1.248; the platform ignores `1h` while a subscription is on usage credits). The critics need it most: each re-spawns once per fix round, and the 5-minute subagent default guarantees a cold prefix from round 2 on.
- The invariant half of the `dev`/`test-writer` spawn spec (never-edit list, reply contract, commit format, output style, stop conditions, mock policy) is injected by `hooks/scripts/subagent-context.sh` through `SubagentStart.additionalContext`, not pasted into the prompt. It is byte-identical per spawn and the platform leaves the subagent's cache intact when it re-injects after auto-compaction. Anything that varies per call stays in the prompt: [spawn-invariant.md](spawn-invariant.md).
- Agent bodies ≥1024 tokens are static-prefix-first (role, protocol, output style) with dynamic content (task, files, feed slice) last, so the cached prefix survives across tasks.
- Lazy tool loading: `ToolSearch` on demand, never bulk-enable MCP servers in an agent.
- Effort: routing skills run `effort: low`; multi-phase orchestrators (`build` waves) keep the session effort; every spawn names its own (table above).
- `autoCompactWindow` (agent frontmatter, ≥2.1.296) lets a subagent compact earlier than the main thread. Blitz agents leave it unset: their budgets ([agents.reference.md](agents.reference.md) §3.3) keep them far below 1M, and an early compaction only buys a cache rewrite mid-task.
- `skills:` preload is capped at 32 per subagent (≥2.1.295); blitz preloads none.
- Usage: `hooks/scripts/subagent-usage.sh` (SubagentStop, async) reads each finished subagent's transcript and appends its exact input, cache-read, 5m/1h cache-write and output tokens and their cost to `.cc-sessions/agent-usage.jsonl`, attributed by the prompt's `PLAN:` line and first task id; `/blitz:sessions dashboard` sums them per task. Transcript output counts are streaming snapshots, so a row without a final line is a lower bound (`output_final: false`); the optional `blitz-guard` mod records the final counts from `turn.complete` and the dashboard prefers them. `/usage` and the status line cover the main conversation only.

### 11.1 Why the specialised critics stay separate

`research-critic` and `design-critic` are not `critic` modes, by measurement (research [2026-12-12_autonomous-sdlc-redesign.md](../../docs/research/2026-12-12_autonomous-sdlc-redesign.md) §8 item 10). Agent `tools:` are per file, so a merged critic would carry WebFetch and the Playwright MCP tools in every mode, `reject` included. That gives the reject critic, which reads untrusted diffs, network egress and browser control beyond its read-only tools line (`agents.md` §1.1). Evals measured before the decision, 3 runs each: `research-critic-uncited` 3/3 (CITATIONS_MISSING on an uncited `scope:` claim), `research-critic-sourced` 3/3 (PASS, every URL probed LIVE), `design-critic-defect` 3/3 (REWORK on a ghost CTA, static fallback). Rerun them, plus `critic-false-block`, before any later merge attempt; keep it only if no pass rate drops.

## 12. Visibility: background agents, workflows, teams

Blitz fan-outs run where the operator can watch them in Claude Code's own views instead of in blitz-specific polling. Every multi-agent dispatch follows this:

| Surface | What the operator sees | What blitz does to feed it |
|---|---|---|
| `/tasks`, VS Code agent map, agents view (`claude agents`) | One row per background agent: status icon, label, live token count, transcript on Enter | Every spawn passes a `description` of the form `<skill> <unit>` (`research web-researcher`, `build T-004`, `audit security`), ≤5 words, unique within the fan-out. With agent teams on, also `name: <skill>-<unit>` (lowercase, hyphens) so the row is addressable. |
| Background agents | Spawns return immediately and notify on completion; the main thread is free to talk | Fan-outs set `run_in_background: true` (the interactive default since 2.1.232; stated so `-p` and SDK runs behave the same). The main thread waits on completion notifications, then applies the fan-out gate ([agents.reference.md](agents.reference.md) §4.4). It never sleeps or polls output files in a loop. |
| `/workflows` and the background workflow row (≥2.1.281) | Run name, progress bar, phase boxes, agent count, elapsed time, tokens | Workflow scripts name every `phase()` in `meta.phases`, give each `agent()` a `label` matching the Agent-path `description` unit, and `log()` one line per dropped or failed agent. |
| Monitor rows (≥2.1.284) | What each event printed | `build` waves grep the wave log for `DONE`/`BLOCKED`/`NEEDS_CONTEXT` lines that start with the task id, so each row reads `T-004 DONE`. |
| Phase one-liner | One status line per boundary in the transcript and the agents-view preview | Orchestrators print `<skill> <phase> N/M · k/n done` at each boundary (`build wave 2/3 · 3/4 done`). |

**Names are for resume and visibility, not teams.** `SendMessage(to: "<name>")` resumes a completed named subagent in the background with its context intact, and it does not need agent teams. `build` names every `dev` `dev-<ID>` so fix rounds 1–3 and `NEEDS_CONTEXT` answers go back to the same agent.

**Agent teams (opt-in, and a trap for named spawns).** With `CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS=1` an `Agent()` call that passes `name` launches a *teammate* instead of a subagent, unless it is a fork or passes `isolation`. A teammate does not get the agent definition's `skills` preload and an in-process teammate cannot be resumed. So:

- `build` waves pass `isolation: "worktree"` with `name`, which keeps every wave `dev` a subagent whether or not teams are on.
- Every other named spawn (sequential `build`, fix rounds) checks the flag: when it is `1`, omit `name` and address the agent by the agent id the `Agent()` result returns. `session-start.sh` prints a one-line notice when the flag is set.
- `research`, `audit`, `check` and `doc-gen` do not pass `name`; their `description` label carries the row.

Teams stay off by default and blitz never turns them on: the platform puts a team at about 7× the tokens of one session in plan mode and recommends subagents for sequential, dependency-heavy work like a task DAG ([agents.md](agents.md) §2 rule 4).
