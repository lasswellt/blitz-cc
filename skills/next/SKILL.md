---
name: next
description: "Recommends or, with --loop, dispatches the next unit of work from docs/plans/*/tasks.json, queued goals and the inbox. Use for 'what next', 'run the loop', 'queue a goal' or any autonomous tick. One tick runs one row (build, check, learn, or a goal's research/plan step), commits, exits."
argument-hint: "[--loop] [--plan <slug>] [--goal \"<text>\"]"
allowed-tools: Read, Glob, Grep, Skill(blitz:build), Skill(blitz:check), Skill(blitz:learn), Skill(blitz:research), Skill(blitz:plan), ScheduleWakeup, ListAgents, SendMessage, Bash(bash ${CLAUDE_PLUGIN_ROOT}/scripts/next-state.sh *), Bash(bash ${CLAUDE_PLUGIN_ROOT}/scripts/tasks.sh *), Bash(bash ${CLAUDE_PLUGIN_ROOT}/scripts/goals.sh *), Bash(bash ${CLAUDE_PLUGIN_ROOT}/scripts/test-selector.sh *), Bash(git status *), Bash(git rev-parse *), Edit(docs/plans/**), Edit(docs/solutions/**), Edit(.cc-sessions/**)
disallowed-tools: AskUserQuestion
model: inherit
compatibility: ">=2.1.296"
---
> **Session:** this skill inherits the session model. Recommended: opus, effort low. Set once (`claude --model opus --effort low` or `/model`, `/effort`); switching mid-session resets the prompt cache. Current effort: `${CLAUDE_EFFORT}`.

# Next: advisor and loop tick

Two modes:

1. **Default (suggest)**: `/blitz:next` reads state and prints the recommended next blitz command. No dispatch, no writes beyond inbox triage.
2. **`--loop` (one tick)**: `/blitz:next --loop` reads state, triages the inbox, executes **one row**, commits + pushes, and exits so the scheduler can re-tick. Exports `BLITZ_AUTONOMOUS=1` and `BLITZ_DISPATCH=agent` (§3.1). This is the only autonomous entry point for blitz.

The loop is `research → plan → build → check → ship`, with `learn` feeding `docs/solutions/` back into `plan`. State lives in `docs/plans/<slug>/{spec.md,tasks.json,progress.md,check-report.md}` and git, never in the conversation ([loop.md](/_shared/loop.md)). `ship` is slash-only (`disable-model-invocation: true`) and is never dispatched from here.

**Session protocol**: skipped in default mode. In `--loop` mode, claim the hook-created session record per [sessions.md](/_shared/sessions.md) §2 before dispatching.

---

## Flag Parsing

`--loop` (unattended tick) · `--plan <slug>` · `--goal "<text>"` (queue it with `goals.sh add`, then run the tick). Everything else is an error, not a default.

Parse order, precedence, and what each flag changes in Phases 0–4: [references/main.md](references/main.md) §Flag Parsing.

## Phase 0: OBSERVE

One deterministic script supplies every fact; do not re-derive them from `tasks.json` by hand:

```bash
STATE=$(bash "${CLAUDE_PLUGIN_ROOT}/scripts/next-state.sh")
echo "$STATE" | jq -c '{row, reason, active_plan, next_task: (.next_task.id // null), blocked, escalate, paused_plans, inbox_pending, sessions_waiting, kill_switch, check_stale, loop_breaker, check_rounds, goal: (.goal.id // null), goal_step}'
HEAD_START=$(git rev-parse HEAD); DONE_START=$(cat docs/plans/*/tasks.json 2>/dev/null | jq -s '[.[].tasks[]? | select(.status=="done")] | length')   # --loop: Phase 4 ledger
```

| Field | Meaning |
|---|---|
| `row` / `reason` | the decision row (0–5, tie-break 0 > 1 > … > 5) and a one-line why |
| `active_plan` | first `spec.md` with `status: active` (by `priority`, then `created`), or `null` |
| `next_task` | `{id, title, role, files, verify, attempts}`: first `in_progress`, else first `open` task whose `depends_on` are all `done` |
| `blocked` / `escalate` | every `blocked` task with its reason; `escalate` is the subset with reason ∈ {`hard_spec`, `oracle-underivable`, `test-assertion-suspect`} |
| `paused_plans` | plans skipped (`audit` output stays paused until a human activates it) |
| `inbox_pending` | `pending` lines in `.cc-sessions/inbox.jsonl` |
| `sessions_waiting` | live session records with `waitingFor ≠ null` |
| `kill_switch` | `.cc-sessions/STOP` exists: row 0; every tool call is already denied, print `LOOP_DEFER` and exit |
| `check_stale` | no `check-report.md` with PASS newer than the last `tasks.json` change |
| `loop_breaker` | `{open, reason}` from `.cc-sessions/loop-ticks.jsonl`: open after 3 build/check ticks with no progress or 5 with the same error → row 1 |
| `check_rounds` | row-3 ticks for the plan since the last reset; `BLITZ_MAX_CHECK_ROUNDS` (5) without PASS → row 1 |
| `goal` / `goal_step` | first open queued goal; row 5's step (`research`, `plan`, `close`) |

`--plan <slug>` overrides `active_plan` for rows 2–4; if that plan is `paused` or `done`, say so and fall through to row 5. Re-run the script after Phase 0.5 so `inbox_pending` reflects triage.

---

## Phase 0.5: INBOX TRIAGE

Drain `inbox.jsonl` before deciding: a blocked or needs-input line outranks any row. Triage table: [references/main.md](references/main.md) §Phase 0.5 INBOX TRIAGE.

## Phase 1: DECIDE

Pick the lowest matching row; `next-state.sh` already computed it, this phase only maps it to an action ([loop.reference.md](/_shared/loop.reference.md) §`next` decision rows).

| # | Condition | Default prints | `--loop` does |
|---|---|---|---|
| 0 | `inbox_pending > 0` after triage, or `sessions_waiting > 0`, or `kill_switch` | the pending items | `LOOP_DEFER` |
| 1 | `escalate[]` non-empty (`blocked_reason` ∈ {`hard_spec`, `oracle-underivable`, `test-assertion-suspect`, `check-recurring`}), `loop_breaker.open`, the check-round cap, or all tasks `done` with a fresh `CONDITIONAL` or `FAIL` report that filed nothing | the escalation (plan, id, reason, `last_verify.tail`) | notify (Phase 4 order), then `LOOP_ESCALATE` |
| 2 | active plan has an `in_progress` task or an `open` task whose deps are `done` | `/blitz:build <slug>` | `Skill({ skill: "blitz:build", args: "<slug> --autonomous" })` for `next_task` |
| 3 | all tasks `done`; report missing or stale | `/blitz:check --scope plan <slug> --fix` | `Skill({ skill: "blitz:check", args: "--scope plan <slug> --fix" })` |
| 4 | `check-report.md` PASS and fresh | `Ready: /blitz:ship --plan <slug>` | set spec `status: done`; `Skill({ skill: "blitz:learn", args: "<slug>" })`; move to `docs/plans/archive/<date>-<slug>/`; print `Ready: /blitz:ship --plan <slug>` |
| 5 | nothing open; `goal_step` set when a queued goal is open | `goal_step` ? the goal step : `LOOP_DONE` | `goal_step`: run it (§3.5); else `ScheduleWakeup stop:true` (self-paced only) + `LOOP_DONE` |

Rows beyond these do not exist: `blocked` tasks with any other reason (`scope-expansion-needed`, `circuit-breaker`, `dependency-missing`, `ratchet:<metric>`) are `build`'s or `check`'s business and never stop the loop; the tick moves on to the next ready task and lists them in the report. `ship` is never in a dispatch column: row 4 prints the ready line and stops.

---

## Phase 2: SUGGEST (default mode)

Print only. No dispatch, no commit, no gate.

```
[next] <row N>: <reason>
  plan:    <slug> (P<priority>)          # or "none active"; paused: <list>
  task:    T-003 <title> (attempt 2)     # row 2 only
  blocked: T-002 circuit-breaker         # any non-escalating blocked tasks
  → /blitz:build <slug>                  # the row's command, or Ready:/LOOP_DONE line
```

Follow with one sentence on what the command will do, then stop. Row 1 prints the escalation body (plan, id, `blocked_reason`, `last_verify.tail`) and the ruling a human must make; nothing is notified in suggest mode.

---

## Phase 3: ACT (--loop only)

Observe → Decide happened in Phases 0–1; this is Act + Report. Every step is loop-only.

### 3.1 Set the unattended environment

With `BLITZ_AUTONOMOUS=1` the child skills skip their own task-boundary stops; the remaining safety overrides (always logged, never silently bypassed) are rollback of tracked plan files and deleting user files outside the task's `files`. Permission prompts are the platform's, not blitz's: an unattended loop needs auto mode or allow rules ([SECURITY.md](../../SECURITY.md) §Running unattended).

The variable does not cover a platform Workflow per-run confirmation either, so force the portable dispatch path for every child skill this loop dispatches (an unattended loop must not stall on a platform Workflow per-run confirmation):

```bash
export BLITZ_DISPATCH=agent   # loop-safe: child fan-out skills take the Agent() path (no Workflow confirm prompt)
export BLITZ_AUTONOMOUS=1     # build/check run to completion without task-boundary stops; build arms its own gate
```

Loop-only: interactive `/blitz:next` leaves `BLITZ_DISPATCH` at its default (`auto`). Consistent with [agents.md](/_shared/agents.md)'s dispatch gate: `auto` / `workflow` / `agent`.

### 3.2 Arm the Stop gate for this tick

Writes `gate.json` for the tick so the Stop hook can hold the turn until verification runs. Arming fields: [loop.reference.md](/_shared/loop.reference.md) §Stop gate; procedure in [references/main.md](references/main.md) §3.2 Arm the Stop gate.

### 3.3 Session-conflict pre-check (soft fail)

`ListAgents` (rows per [sessions.reference.md](/_shared/sessions.reference.md) §3). If another live `build` / `check` session (overlay `state ∈ {working, blocked}`, not stale) holds the same plan, do NOT abort; message it and defer per [sessions.reference.md](/_shared/sessions.reference.md) §5 (`SendMessage(to, "blitz: next --loop deferring to your build <slug>", notify_when_idle: true)` when the tool is available; WARN-only text otherwise). A peer with `waitingFor ≠ null` is never messaged; that is row 0.

Tick shape: [references/main.md](references/main.md) §Tick report examples.

### 3.4 Dirty-tree pre-check (soft fail)

`git status --porcelain`: if non-empty, report it and continue (operator changes never block a tick). `tasks.json` in the diff is a red flag (only `scripts/tasks.sh` writes it): report the path.

### 3.5 Dispatch the row

Map the row to one Skill invocation (Phase 1 table). Row 4 runs entirely here: flip `spec.md` to `status: done`, log it in `progress.md`, `Skill(blitz:learn <slug>)`, `git mv` the plan to `docs/plans/archive/<date>-<slug>/`, print `Ready: /blitz:ship --plan <slug>` ([references/main.md](references/main.md) §Row 4 commands).

`learn` runs before the move. Never dispatch `ship` or `audit`, and `plan`/`research` only as a queued goal's step (below). **Do NOT dispatch `/blitz:next --loop` from here**: that recurses.

**Row 5 goal steps** (`goal_step`): `research` → `Skill(blitz:research)`; `plan` → `Skill(blitz:plan <slug> --autonomous --from-research <doc> --review)`; `close` → mark the goal done. Record each with `goals.sh set`, and `goals.sh tick <id>` on every tick spent on the goal or its plan: [references/main.md](references/main.md) §Goal steps.

Rows 0, 1, and 5 without a `goal_step` dispatch nothing. Row 1 notifies first (Phase 4 order), appends a `Ruling:` line to `progress.md` naming the task and reason, then prints its marker. Row 5 calls `ScheduleWakeup stop:true` only in self-paced mode (§3.7) and prints `LOOP_DONE`.

### 3.6 Commit + push the tick

Each tick runs in a fresh context; the next tick cannot see uncommitted work. Every commit carries the `Task:` trailer that `learn` and `check --scope plan` key on:

```bash
git add -A
if [ -n "$(git status --porcelain)" ]; then
  git commit -m "feat(loop): tick (row ${ROW}): ${ROW_LABEL}" -m "Task: ${SLUG}/${TASK:-plan}" || true
  git push origin HEAD || true
fi
```

`ROW_LABEL` ∈ {`build <slug> T-nnn`, `check <slug>`, `learn+archive <slug>`}; rows 0/1/5 commit only when triage or a `Ruling:` line changed a tracked file. Push failures are reported, never retried in the same tick.

### 3.7 Self-schedule the next tick (self-paced only)

Only when `CLAUDE_CODE_LOOP_MANAGED != 1` (no `/loop` wrapper): `ScheduleWakeup(delaySeconds: 270, prompt: "/blitz:next --loop")` bridges to the next tick inside this process only; it is per-session, not restored on `--resume`, and never makes the loop durable ([references/main.md](references/main.md) §Self-scheduling). Row 5 replaces this with `ScheduleWakeup stop:true`. Under `/loop`, a Routine, or `claude -p`, this block is a no-op.

### 3.8 Exit immediately

Do NOT continue to another row in the same tick. Single-tick semantics is load-bearing: one unit of work, one commit, one marker, then the scheduler re-evaluates from disk.

---

## Phase 4: REPORT (--loop only)

Print a concise tick report; per-row examples in [references/main.md](references/main.md#tick-report-examples---loop). Disarm the gate first: `rm -f ".cc-sessions/sessions/${CLAUDE_SESSION_ID}/gate.json"`. Append `task_complete` to the feed with `{summary: "<row>: <label>"}`. Append the tick to the breaker ledger ([loop.reference.md](/_shared/loop.reference.md) §Loop circuit breaker): `progress` is true when the done-task count rose or the tick changed a file outside `docs/plans/` and `.cc-sessions/`; `error` is `<task>:<blocked_reason or last_verify.failed>` for row 2, `check:<result>` for row 3, else null.

### Markers

The tick's last line is one of these; outer wrappers key on it and `stop-gate.sh` stands down on it:

| Marker | Meaning | Wrapper action |
|---|---|---|
| `LOOP_DONE` | row 5: nothing open | MAY halt |
| `LOOP_ESCALATE` | row 1: a human must rule | SHOULD halt (re-firing only re-prints the escalation) |
| `LOOP_DEFER` | row 0: inbox, kill switch, or live-session conflict (§3.3) | keep ticking; the next tick may find it resolved |
| `HEARTBEAT_OK` | inbox clean, nobody `waitingFor` (Phase 0.5); printed beside whichever marker applies | "nothing needs a human" |
| (none) | a skill was dispatched (rows 2–4) | re-tick and re-evaluate |

### Escalation notification order (row 1)

Notify through the first available channel, then print `LOOP_ESCALATE`. The body is plan, task id, `blocked_reason`, and `last_verify.tail`, plus the ruling needed (`hard_spec`: clarify the spec; `oracle-underivable`: supply the expected output; `test-assertion-suspect`: review the test; `check-recurring`: the fix did not hold, decide whether the finding or the task is wrong; check-cycle cap or nothing fileable: read `check-report.md` and rule).

1. A channel `reply` tool (Telegram/Discord/iMessage channel attached to the session): reply with the body.
2. `PushNotification`.
3. An inbox line: `blitz_inbox_append escalation "<plan>/<id> <reason>: <tail ≤120 chars>"` (`status: pending`; the helper records `source: hook`), which row 0 surfaces on every later tick until a human triages it.

Never notify twice for the same task in one tick; a re-fire re-prints, it does not re-send.

---

## Headless rules

- Never `AskUserQuestion` (declared in `disallowed-tools`; `-p` disables it anyway). A question becomes a `blocked_reason` on the task via `scripts/tasks.sh set` and surfaces as row 1 or in the report.
- No Task tools (`TaskCreate/Update/List`, `TodoWrite`); `tasks.json` is the task list and `scripts/tasks.sh` is its only writer.
- Every tick commits and pushes before printing its marker, so a killed session loses nothing.
- `-p` workers set `crossSessionInbound: accept`; Routines set `hold` ([sessions.reference.md](/_shared/sessions.reference.md) §5, [security.md](/_shared/security.md) TB-5).
- `/blitz:doctor --loop-md` writes `.claude/loop.md` so a bare `/loop` runs `/blitz:next --loop`; `doctor` also checks the messaging settings above.

---

## Additional Resources

- Rows, markers, `tasks.json` schema, `blocked_reason` vocabulary, gate arming table, scheduling runtimes, `/goal` companion, fresh-session guidance: [/_shared/loop.md](/_shared/loop.md)
- Session records, inbox kinds and triage, `SendMessage` / mailbox, conflict matrix, `HANDOFF.json`, kill switch: [/_shared/sessions.md](/_shared/sessions.md)
- Verification stack (prompt check → `/goal` → Stop gate → `critic` → `/verify`), PASS/CONDITIONAL/FAIL, ratchet: [/_shared/quality.md](/_shared/quality.md)
- Tick report examples per row: [references/main.md](references/main.md)
