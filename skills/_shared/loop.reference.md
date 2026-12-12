# loop reference

Detail split out of [loop.md](loop.md) so the contract every skill loads stays small. Artifacts, the `tasks.json` schema, and the structural rules every skill must obey lives there; everything below is loaded on demand.

---

## Schemas (detail)

### `notes` tokens

The `notes` field of a task is one free-text string of `key: value` (or `key:value`) tokens, separated by newlines or `; `; a reader matches its own key and ignores the rest. `tasks.sh add --notes` sets it; `tasks.sh set … notes="…"` replaces it whole, so a writer re-sends the existing text with its token appended. Tokens in use:

| Token | Set by | Notes |
|---|---|---|
| `design_quality: skip`, `standard` or `high` | the planner or an operator, through `tasks.sh add --notes` or `tasks.sh set … notes=`; nothing sets it automatically | read by `ui-build` references §5.4.2; absent means `standard` |
| `issue:#<n>` | `plan --issues` | |
| `rule: <id>` | `check`, on every task it files or reopens with `add-verify` (the registry id, critic rule or gate name it passed to `tasks.sh fp`) | `plan-defaults.sh build` groups recurring findings by it; a task without it is grouped by `fingerprint` |
| `scope+<path>` | `build`, on a `scope-expansion-needed` re-dispatch | |
| `test-only: <why>` | `plan`, beside `--test-only-ok` | |

Because `build` passes the field verbatim into the `dev` prompt, `startup-validate.sh` injection-scans it together with `title` at every session start.

### `last_verify.runs[]`

One entry per command that actually ran, in order, each with `cmd`, `exit`, `duration_ms`, `tail` (≤2 KB, `BLITZ_VERIFY_EVIDENCE_CAP`) and `recorded_at`. This is what lets the critic adjudicate from the record instead of re-running the suite, and what makes `cannot_verify` a defensible reviewer answer. The run stops at the first failure, so a command after the failing one has no entry.

### progress.md example

```
## 2026-09-19T14:02:11Z build T-003 start (attempt 2)
## 2026-09-19T14:19:40Z verify T-003 ok=false failed="npx vitest run src/x.test.ts" tail="…"
## 2026-09-19T14:20:02Z build T-003 blocked
Ruling: blocked circuit-breaker; three attempts failed on the same assertion and a human oracle is needed
## 2026-09-19T15:00:00Z check PASS check-report.md
```

`## <ISO-8601> <event>` opens every entry; `Ruling: <decision>; <why>` lines record non-trivial choices and are what `learn` mines.

---

## Reuse-first gate

A task with `origin: plan` or `issue:N` whose `--files` names a path that does not exist yet carries `reuse`, or `tasks.sh add` refuses it (exit 2). Fix tasks (`check`, `audit`, `learn`) are exempt.

```json
"reuse": {"decision": "extend", "searched": "rg -n 'formatDate|fmtDate' src/",
          "candidates": [{"path": "src/utils/date.ts", "symbol": "formatDate", "verdict": "extend with a locale option"}]}
```

`decision` is the first of reuse → extend → generalize → consolidate → compose → create that fits. `create` needs `candidates[]` or `searched`; every other decision names its candidate. Each `verdict` (≤200 chars) says why that candidate was taken or rejected. The planner searches names with `rg` and callers with LSP references where a server is configured; the plan-review critic re-searches and rejects an unjustified `create` (pr-07) or a candidate dismissed without a reason (pr-08). Existing duplication found along the way is debt for a later plan, not scope for this one. Research: [2026-12-12_autonomous-sdlc-redesign.md](../../docs/research/2026-12-12_autonomous-sdlc-redesign.md) §4.

## Risk paths

`tasks.sh risk <slug>` classifies a plan from its tasks' `files[]`; `plan` writes the result to `spec.md` `risk:` and `next-state.sh` reports it. `tasks.sh risk --diff <base>` classifies a diff the same way for `check`.

| Path | Rule (any one for deep; all for fast) | Env |
|---|---|---|
| deep | a path matches `RISK_PATH_RX` (auth, session, payment, billing, migrations, secrets, crypto, permissions, schema, CI workflows, Dockerfile, Terraform, security rules, the loop's own guards); max fan-in ≥10; >15 files; >8 tasks | `BLITZ_RISK_FANIN_DEEP`, `_FILES_DEEP`, `_TASKS_DEEP` |
| fast | ≤2 tasks, ≤3 files, max fan-in <3, nothing risky | |
| standard | everything else | |

History raises the class, never lowers it: `signals.history` is the floor `plan-defaults.sh match` gives the same paths (§Plan defaults), and `risk` is the higher of the two.

Fan-in counts the files that mention a changed file's stem (`git grep -l -F`); stems under 4 characters and generic ones (`index`, `utils`, `types`, `config`…) are skipped.

| | fast | standard | deep |
|---|---|---|---|
| plan-review critic | sonnet, `medium` | opus, `high` | opus, `high` |
| `dev` fix rounds 1–3 | sonnet, `medium` | sonnet, `medium` | sonnet, `high` |
| `check` reject critic | the effort table | the effort table | `high`, plus the survey fan-out |
| multi-agent fan-out (`build-wave`, `review-fanout`) | none: one `dev` per task, one reject critic | none | `build` waves (`tasks.sh fanout`); `check` survey lenses at plan scope |

Fan-out multiplies tokens, so it runs on the deep path only. A user's `--parallel` is a human decision and runs `build` waves on any plan; `build` logs `Ruling: waves by user flag; --parallel overrides risk: <risk>` when the plan is not deep. `next --loop` never passes the flag. `BLITZ_FANOUT=off` keeps a deep plan sequential. `audit` keeps `audit-sweep` on every run: it has no plan risk, the user invokes it by name, and its two independent passes per pillar are the agreement signal its confidence scoring rests on. `--pillar` and a scope path narrow what the passes read; they never drop a pass.

Every path keeps the adversarial critic, the held-out checks and the locks; risk changes depth, never whether a gate runs. Promotion only goes up: at plan scope, `check` rewrites `risk: deep` on any P0/P1 finding, a lock violation or `check-recurring`, and logs `Ruling: risk promoted to deep (<reason>)`. Nothing lowers it. Research: [2026-12-12_autonomous-sdlc-redesign.md](../../docs/research/2026-12-12_autonomous-sdlc-redesign.md) §8 item 5.

## Structural rules: detail

| Rule | Enforced by |
|---|---|
| Fix rounds ≤3 on the same `dev` (sonnet); rounds 4–5 spawn a fresh `dev` on opus only under `--autonomous` or `next --loop` while `BLITZ_FIX_ROUNDS_MAX` (default 5) allows, after `build` re-opens the task past the breaker; round 5 adjudicates to `blocked` with a `Ruling:` | `build` ([agents.reference.md](agents.reference.md) §8) |
| Parallel builds are deep-path only: sequential `dev` per task by default; waves when `tasks.sh fanout` says so (a `risk: deep` plan or the user's `--parallel`) and ≥3 open tasks have disjoint `files`, cap 4, worktree isolation, sequential merge behind `git merge-tree` | `build` (`tasks.sh fanout`, `hooks/tests/tasks.bats`); see [agents.md](/_shared/agents.md) |

## Finding fingerprints

`check` files each finding at plan scope with `tasks.sh add … --origin check --fingerprint "$(tasks.sh fp <rule> <file> <message>)"`. The fingerprint is the first 12 hex of sha1(`rule|file|message`), the message lowercased with digits, quotes and backticks dropped and whitespace collapsed, so a moved line or a reworded number keeps it. `add` exits 4 and prints the earlier task id when the plan already holds that fingerprint: the fix did not hold. `check` then runs `tasks.sh set <slug> <id> blocked_reason=check-recurring`, and `next` row 1 escalates instead of filing the same work again.

## Plan defaults

`learn` closes the loop from check outcomes into planning. After every run it calls `scripts/plan-defaults.sh build`, which reads every plan under `docs/plans/` (active and `archive/`) and `docs/sweeps/findings.jsonl`, and rewrites `docs/solutions/plan-defaults.json` (`blitz-plan-defaults/1.0`) when its content changed. The script is the file's only writer (`tasks-guard.sh`); the caller commits it with the solution note. The file holds rule ids, paths, counts and refs, never finding text.

| Field | Built from | Recurs when (`--min`, `BLITZ_DEFAULTS_MIN`, default 2) |
|---|---|---|
| `recurring_rules[]` `{rule, fingerprint, paths, filings, regressions, plans, refs, signals}` | tasks `check` filed (`origin: check`) or reopened (a `rule:` notes token) and tasks blocked `check-recurring`, keyed by their `rule:` token (else `fingerprint`); ledger rows whose `reconcile` is `regression` | filed ≥ min times across plans, its task was blocked `check-recurring`, or the ledger saw it regress |
| `escalations[]` `{reason, risk_floor, count, plans, paths}` | each task's `blocked_reason` and every `progress.md` line that says `blocked` with a vocabulary value | always recorded; `risk_floor` deep for `hard_spec`, `oracle-underivable`, `test-assertion-suspect`, `check-recurring`; standard for `circuit-breaker`, `scope-expansion-needed`, `ratchet:*`; none for `dependency-missing` |
| `risk_promotions[]` `{reason, risk_floor, count, plans, paths}` | `Ruling: risk promoted to deep (<reason>)`, classed `p0-p1`, `lock`, `check-recurring` or `other`; paths are the plan's check-filed files | always deep |
| `review_rejects[]` `{class, count, recurring, plans}` | `Ruling: plan-review … REJECT pr-0n …` lines | rejected for the class in ≥ min plans |

`plan-defaults.sh match <path>…` is how `plan` reads it. A path matches a recorded one when they are equal or one is a directory prefix of the other. `match` re-validates every field (ids, the vocabulary, plain paths), so a hand-edited file cannot inject a command or an instruction.

| `match` output | What `plan` does with it |
|---|---|
| `risk_floor`, `reasons[]` | `spec.md` `risk:` is never below the floor; `tasks.sh risk` applies it already through `signals.history`, and `plan` writes each reason into `plan.md` §Risks |
| `verify[]` `{rule, paths, cmd, timeout}` | a recurring registry rule whose detector has a plain pass/finding exit: `cmd` runs that detector on the task's matching files (`CHANGED`), passes when the finding is absent, and is added as a required non-test `--verify-cmd` to every task whose `files` match |
| `holdout[]` `{rule, fingerprint, paths, refs, signals}` | a recurring rule with no usable detector (critic rules, semantic rows, fingerprints): `plan` reads the original finding through `refs` (`<plan dir>:<task id>` or `findings:<id>`), writes one concrete check that fails while it is present, and stores it with `tasks.sh holdout`, so `dev` never tunes to it; when no check can be derived, a `plan.md` §Risks line names the rule and paths |
| `review_classes[]` | before Phase 4 (and before any `--review` spawn), `plan` checks its own tasks against each class's row in [critic.md](../../agents/critic.md) §9 and records `pre-checked <class>` in `plan.md` §Solutions consulted |

A missing file means no defaults. A malformed one makes `match` exit 2 and `tasks.sh risk` report `history: null`; rebuild it with `plan-defaults.sh build`.

## Scripts

### `scripts/tasks.sh`

Atomic (write to temp, `mv`). Exit 0 ok, 1 verify failed, 2 usage or contract error, 3 plan or task not found, 4 recurring fingerprint (`add`). Timeouts ride on the command as `cmd::<seconds>` (default 120). `BLITZ_PLANS_DIR` overrides `docs/plans`.

| Command | Effect |
|---|---|
| `tasks.sh init <plan>` | creates an empty `tasks.json` (`blitz-tasks/1.0`) for the slug |
| `tasks.sh list <plan> [--status s] [--json]` | prints tasks (id, status, pass/fail, attempts, title), filtered by status when given; `--json` prints the array |
| `tasks.sh add <plan> --id T-004 --title "…" --files a.ts,b.ts --verify-cmd "<cmd>[::<seconds>]" [--verify-cmd …] [--depends T-001,T-002] [--role r] [--origin o] [--notes …] [--test-only-ok] [--fingerprint <hex>] [--reuse '<json>']` | appends a task; refuses an empty `verify[]`, a duplicate id, a bad role or origin, and a test-only `verify[]` without `--test-only-ok`; a `--fingerprint` already in the plan exits 4 ([Finding fingerprints](#finding-fingerprints)); `--reuse` is required for origin `plan` or `issue:N` when a `--files` path does not exist yet ([Reuse-first gate](#reuse-first-gate)) |
| `tasks.sh set <plan> <id> key=value …` | updates `status`, `blocked_reason`, `notes`, `title`, `role`, `attempts=N` or `attempts=+1`; refuses `status=done` unless `passes ∧ last_verify.ok`; refuses `passes` and `last_verify`; bumps `updated`. The unblock recipe after a circuit-breaker is `set … status=open attempts=0` |
| `tasks.sh add-verify <plan> <id> 'cmd::timeout' …` | appends checks after `add`; resets `passes` and reopens a `done` task; rejects a missing or empty command and an unknown task |
| `tasks.sh reset-verify <plan> <id> [--test-only-ok] 'cmd::timeout' …` | replaces `verify[]`; only for a task that is `open`, has 0 attempts and `passes: false` (plan-review remediation, never a way to soften a built task) |
| `tasks.sh drop <plan> <id> [--by <new-id>]` | removes a task never attempted (the `reset-verify` test); every `depends_on` entry naming it becomes `<new-id>`, or is removed without `--by`; refuses an unknown `<new-id>` and a cycle. Plan-review supersession: a superseded task is dropped, never parked as `blocked` |
| `tasks.sh set <plan> <id> depends_on=T-001,T-003` | rewrites the dependency edges (empty clears them); refuses an unknown id, a self-dependency and a cycle, leaving the file unchanged |
| `tasks.sh verify <plan> <id> [--dry]` | runs `verify[]` in order under each timeout; writes `passes` and `last_verify {ts, ok, failed, tail, runs[]}`; flips `status` to `done` on pass and back to `in_progress` when a previously done task fails; exit 0 when all pass, 1 otherwise |
| `tasks.sh next <plan>` | prints the first `in_progress` task, else the first `open` task whose `depends_on` are all `done`, as one JSON object; empty when none |
| `tasks.sh holdout <plan> 'cmd::timeout' …` | appends plan-review's held-out checks to `docs/plans/<plan>/holdout.json`, the only writer; `dev` and `test-writer` may not read it (`tasks-guard.sh`) |
| `tasks.sh holdout <plan> --lock` | records the sha256 of the existing test files that `verify[]` and the holdout commands name (`holdout.json` `.locks`); an entry, once written, is never re-hashed |
| `tasks.sh holdout <plan> --run` | runs every held-out check and re-hashes the locks; prints `{ok, failed, runs[]}`; a lock changed or deleted while no task's `files[]` covers it is a `lock <path>` run with exit 1; exit 1 on any failure, 0 when none exist |
| `tasks.sh fp <rule> <file> <message>` | prints the 12-hex fingerprint `check` passes to `add --fingerprint` ([Finding fingerprints](#finding-fingerprints)) |
| `tasks.sh risk <plan>` \| `--diff <base>` \| `--paths <path>…` | prints `{risk, signals}` ([Risk paths](#risk-paths)) |
| `tasks.sh fanout <plan> [--parallel]` | prints `{fanout, risk, risk_source, override, reason}` ([Risk paths](#risk-paths)) |

`<plan>` is the slug (`docs/plans/<slug>/tasks.json`). Everything else (skills, `critic`, `check`, humans) goes through this script.

#### `tasks.sh verify <plan> --changed <paths>`

Re-runs only the `done` tasks whose `files[]` the given paths touch, matched by exact path or directory prefix in either direction. This is what a parallel wave needs after its sequential merge: a clean textual merge is not a semantic one, two tasks can each pass alone and break each other once combined, and `git merge-tree` cannot see the difference. Re-running every task is the safe answer and the slow one.

```bash
CHANGED=$(git diff --name-only "$WAVE_BASE"..HEAD)
bash "${CLAUDE_PLUGIN_ROOT}/scripts/tasks.sh" verify "$SLUG" --changed $CHANGED
```

A failing task is demoted from `done` to `in_progress` with `passes: false` and enters the fix queue; untouched tasks are not re-run. Language-neutral: each task re-runs its own `verify[]`, so a wave mixing a Rust task and a Python task re-verifies each with its own checker. Exit 0 when every re-verified task passes, 1 when any fails, 2 when no path is given.

### `scripts/next-state.sh`

Prints one JSON object and exits 0; no side effects.

```json
{ "row": 2, "reason": "open work in <slug>",
  "active_plan": "<slug>|null", "plan_priority": 1,
  "next_task": {"id":"T-003","title":"…","role":"backend","files":[…],"verify":[…],"attempts":0},
  "in_progress": ["T-003"],
  "blocked": [{"plan":"<slug>","id":"T-002","reason":"hard_spec"}],
  "escalate": [{"plan":"<slug>","id":"T-002","reason":"hard_spec"}],
  "paused_plans": ["audit-2026-09-19"], "done_plans_unarchived": [],
  "check_stale": true, "check_result": "none",
  "inbox_pending": 0, "sessions_waiting": 0, "kill_switch": false,
  "loop_breaker": {"open": false, "reason": null, "no_progress": 0, "same_error": 0},
  "check_rounds": 0, "goal": null, "goal_step": null, "risk": "standard" }
```

Flags: `--plans-dir <dir>`, `--sessions-dir <dir>`, `--no-agent-view` (skip `claude agents --json`; bats and CI use it).

| Field | Meaning |
|---|---|
| `row`, `reason` | the lowest matching row (table below) and why |
| `active_plan`, `plan_priority` | first `spec.md` with `status: active` (by `priority`, then `created`, then slug). Rows 2-4 set both. Row 0 with an inbox pending or a session waiting reports what rows 2-4 would pick, as information only; the kill-switch row 0 leaves both `null`. Row 1 carries the plan's priority for the check-cycle cap, the unfileable FAIL, the CONDITIONAL ruling and a stalled plan, and `null` otherwise. Row 5 is `null` |
| `next_task` | first `in_progress` task, else first `open` task whose `depends_on` are all `done`, as an object; set on row 2 and, as information only, on the inbox or waiting row 0; `null` otherwise |
| `in_progress` | ids in progress in the active plan |
| `blocked`, `escalate` | every `blocked` task across active plans with its reason; `escalate` is the subset whose reason needs a human |
| `paused_plans`, `done_plans_unarchived` | plans `next` skips (`audit` output stays paused until a human activates it); done plans still under `docs/plans/` |
| `check_stale`, `check_result` | freshness only: no `check-report.md`, no `ts`, or a `ts` older than the last `tasks.json` change, independent of the result; the report's `result` or `none` |
| `inbox_pending` | pending `inbox.jsonl` lines after triage |
| `sessions_waiting` | live session records with `waitingFor ≠ null` ([sessions.md](/_shared/sessions.md)) |
| `kill_switch` | `.cc-sessions/STOP` exists |
| `loop_breaker` | `{open, reason, no_progress, same_error}` from `.cc-sessions/loop-ticks.jsonl` ([Loop circuit breaker](#loop-circuit-breaker)) |
| `check_rounds` | row-3 ticks for the picked plan since the last reset (cap `BLITZ_MAX_CHECK_ROUNDS`, default 5) |
| `goal` | first open goal `{id, text, status, slug, research_doc, ticks, max_ticks, fast_path, fast_reason}`, or `null` ([Goals](#goals)) |
| `goal_step` | `research`, `plan` or `close` on row 5; `null` on every other row |
| `risk` | the active plan's `spec.md` `risk:` ([Risk paths](#risk-paths)), or `null` |

---

## Stop gate

`hooks/scripts/stop-gate.sh` (Stop event) is a strict no-op unless the session has written `.cc-sessions/sessions/<sid>/gate.json`:

```json
{ "checks": [ {"name": "tsc", "cmd": "npx tsc --noEmit", "timeout": 120} ],
  "blocks": 0, "max_blocks": 4, "until": "<phase label>" }
```

`last_failed` is hook-owned: `stop-gate.sh` writes the failing check's name and tail on a block and clears it on pass.

Armed, every check runs in order; the first failure blocks the turn from ending (exit 2, reason plus a 200-char output tail on stderr) and increments `blocks`. When every check passes, `blocks` resets to 0 and the turn ends. The gate stands down (exit 0) when no gate file exists, stdin `stop_hook_active` is true, `last_assistant_message` carries a terminal marker (`LOOP_DONE | LOOP_ESCALATE | LOOP_DEFER | BLOCKED: | ESCALATE:`), the Stop payload's `background_tasks[]` lists a task still running (logged `gate_deferred`: blocking while background agents run forces idle turns until the quota is gone, anthropics/claude-code#55754), or `blocks ≥ max_blocks` (logged `gate_exhausted`). `max_blocks` defaults to 4 and is capped there: the platform ends the turn after 8 consecutive Stop-hook continuations (`CLAUDE_CODE_STOP_HOOK_BLOCK_CAP`, ≥2.1.296 docs), and a user `/goal` shares that count, so the gate always exhausts first and logs it.

### Arming table

| Skill | Arms | `until` | Disarm |
|---|---|---|---|
| `build` (autonomous or under `next --loop`) | `tsc` + selected tests from `scripts/test-selector.sh` (skip `tests` when the selector returns nothing) | `build <slug> T-nnn` | after `tasks.sh verify`, before the status enum reply and on every early exit |
| `check --fix` | the typecheck rows for the detected stack plus the lint row from the toolchain table (`templates/toolchain.default.json`), as `build` does | `check <slug> fix` | before writing `check-report.md` |
| `next --loop` | per dispatched skill (the row's skill arms its own gate) | that skill's label | `rm -f` before every marker |
| `research`, `plan`, `audit`, `learn`, `ship` | never (`rm -f` any leftover) | n/a | n/a |

```bash
GATE_DIR=".cc-sessions/sessions/${CLAUDE_SESSION_ID}"; mkdir -p "$GATE_DIR"
SELECTED=$(bash "${CLAUDE_PLUGIN_ROOT}/scripts/test-selector.sh" --base "${BLITZ_BASE:-origin/main}" 2>/dev/null | cut -f1 | tr '\n' ' ')
jq -n --arg sel "$SELECTED" --arg until "build ${SLUG} ${TASK}" '{
  checks: [
    {name: "tsc",   cmd: "npx tsc --noEmit --pretty false", timeout: 180},
    {name: "tests", cmd: ("npx vitest run --reporter=dot " + $sel), timeout: 300}
  ], blocks: 0, max_blocks: 4, until: $until }' > "$GATE_DIR/gate.json"
# … work …
rm -f "$GATE_DIR/gate.json"   # before any LOOP_* marker or early return
```

Interactive runs never write the file. Never wire a prompt-type Stop hook in the plugin: a user `/goal` is itself a prompt-type Stop hook and the two would fight; the gate already stands down on `stop_hook_active`. `/goal` is the loop controller (a separate evaluator judging the transcript); the gate is the evidence layer (commands that must pass). Both count against the platform's 8-continuation cap.

---

## `next` decision rows

`scripts/next-state.sh` supplies the facts; `next` picks the lowest matching row (0 > 1 > … > 5). Default mode prints the row's command and stops; `--loop` executes it.

| # | Condition | Default prints | `--loop` does |
|---|---|---|---|
| 0 | `kill_switch`, or `inbox_pending > 0` after triage, or `sessions_waiting > 0` | the pending items, plus the plan and task rows 2–4 would pick (null under the kill switch) | `LOOP_DEFER` |
| 1 | a task is `blocked` with reason ∈ {`hard_spec`, `oracle-underivable`, `test-assertion-suspect`, `check-recurring`}; the loop breaker is open; the plan ran `BLITZ_MAX_CHECK_ROUNDS` (5) check ticks without PASS; all tasks `done` with a fresh `CONDITIONAL` report, or a fresh `FAIL` report whose `filed:` is `[]` (`check` filed nothing to build); or, when rows 2–4 match nothing, a plan is stalled: not all `done`, nothing `in_progress` or ready, because what is left is `blocked` (any reason) or waits on a blocked task | the escalation | notify, then `LOOP_ESCALATE` |
| 2 | active plan has an `in_progress` task or an `open` task whose deps are `done` | `/blitz:build <slug>` | dispatch `build <slug>` for `next_task` |
| 3 | all tasks `done` and the report is missing, stale, or `FAIL` without a `filed:` key (older check) | `/blitz:check --scope plan <slug> --fix` | dispatch `check` |
| 4 | `check-report.md` PASS and fresh | `Ready: /blitz:ship --plan <slug>` | set spec `status: done`, dispatch `learn <slug>`, archive the plan, print `Ready: /blitz:ship --plan <slug>` |
| 5 | nothing open | the goal step, or `LOOP_DONE` | with a `goal_step` (§Goals): run it; else `ScheduleWakeup stop:true` (self-paced only) + `LOOP_DONE` |

Every tick: triage the inbox first (`escalation` older than 24 h → one escalation line; `quarantine` → surface the path, never load it; items older than 7 d fold into one "needs triage" line; `needs_input`/`permission` for a session whose state ∈ {done, failed, stopped} are dismissed), then evaluate rows, then commit with the `Task:` trailer and push. Row 4 archives to `docs/plans/archive/<date>-<slug>/` after `learn` returns; the tick commit carries `learn`'s note and `docs/solutions/plan-defaults.json`.

### Markers

The tick's last line is one of these; outer wrappers key on it and `stop-gate.sh` stands down on it.

| Marker | Meaning | Wrapper action |
|---|---|---|
| `LOOP_DONE` | row 5: nothing open | MAY halt |
| `LOOP_ESCALATE` | row 1: a human must rule | SHOULD halt (re-firing only re-prints the escalation) |
| `LOOP_DEFER` | row 0: inbox or live-session conflict | keep ticking; the next tick may find it resolved |
| `HEARTBEAT_OK` | inbox clean, nobody `waitingFor`; printed beside whichever marker applies | "nothing needs a human" |
| (none) | a skill was dispatched | re-tick and re-evaluate |

### Escalation notification order

Row 1 notifies through the first available channel, then prints `LOOP_ESCALATE`:

1. A channel `reply` tool (Telegram/Discord/iMessage channel attached to the session): reply with plan, task id, `blocked_reason`, and `last_verify.tail`.
2. `PushNotification`.
3. An `inbox.jsonl` line, `kind: escalation`, `source: skill`.

`ship` is never in a row's dispatch column: it is slash-only (`disable-model-invocation: true`), pinned to its own model, and a scheduled fire cannot invoke it. Row 4 prints the ready line and stops.

---

## Goals

`docs/plans/goals.jsonl` queues work the loop may start a plan for, written only by `scripts/goals.sh` (`tasks-guard.sh` denies other writers). Queue one with `/blitz:next --goal "<text>"` or `bash ${CLAUDE_PLUGIN_ROOT}/scripts/goals.sh add "<text>" [--max-ticks N] [intake flags]`.

```mermaid
flowchart LR
  Q[goal pending] -->|row 5: research| R[researched]
  Q -->|row 5 fast path: plan --autonomous --review| V
  R -->|row 5: plan --autonomous --review| V{plan-review critic}
  V -->|LGTM + holdout.json| A[active: rows 2-4 build ⇄ check]
  V -->|REJECT: fix + re-review, ≤2 rounds| V
  V -->|REJECT after 2 rounds| E[escalated: row 1]
  A -->|row 4 PASS: learn, archive| D[done; Ready: ship]
```

| Status | `next-state.sh` | Tick |
|---|---|---|
| `pending` | row 5, `goal_step: research` | `research "<text>" --goal <id>`, which records the intake; then record `research_doc` |
| `pending`, fast path | row 5, `goal_step: plan`, `goal.fast_path: true` | `plan <slug> --autonomous --goal <id> --review`, no research doc (§Fast path); then as for `researched` |
| `researched` | row 5, `goal_step: plan` | `plan <slug> --autonomous --from-research <doc> --goal <id> --review`; the plan is written `paused` and flips `active` only on plan-review LGTM; a REJECT is fixed and re-reviewed up to 2 times before it escalates |
| `active` | rows 2–4 on its plan; row 1 if the plan is `paused`; row 5 `close` once it is archived | build, check, learn as for any plan |
| `done`, `escalated` | skipped | a human resets `escalated` with `goals.sh set <id> status=pending` (or `researched`) after ruling |

Budget: every tick spent on the goal or its plan runs `goals.sh tick`; at `max_ticks` (default 60) row 1 escalates. Total spend ≤ `max_ticks` × the runner's `--max-budget-usd`. The plan-review critic ([critic.md](../../agents/critic.md) §9) replaces the human who would read a hand-started plan: it rejects `verify[]` checks that cannot fail and writes held-out checks `check` runs before PASS. Ship stays human.

### Intake

`research --goal <id>` ends by writing the goal's intake: `goals.sh intake <id> [--risk fast|standard|deep] [--accept "<criterion>"]… [--assume "<text>"]…`. `goals.sh show <id>` prints it; `list` adds `risk` and the acceptance count.

| Field | Contract | `plan --goal <id>` |
|---|---|---|
| `risk` | `fast`, `standard` or `deep`; a hint | `spec.md` `risk:` is the higher of it and `tasks.sh risk`; risk only goes up (§Risk paths) |
| `acceptance[]` | ≤20 observable criteria, each one line, ≤200 chars, injection-scanned like the goal text | each maps to an Outcome tagged `(A<n>)` and a task check that fails without it; one no task can check escalates the goal |
| `assumptions[]` | ≤20 lines, same limits | copied into `spec.md` §Assumptions |

A field named in `intake` replaces the stored one; the others stay. A `done` goal refuses intake. A goal without these fields (queued but not researched yet, or written before they existed) reads as `risk` null and empty lists, and its plan derives Outcomes from the research doc alone. `plan` writes `goal: <id>` into `spec.md`, and the plan-review critic rejects a missed criterion or a lowered risk (`pr-09`).

### Fast path

Research is skipped only when discovery already answers the goal. `goals.sh fastpath <id>` is the one definition; `next-state.sh` calls it for a pending goal, and `goals.sh intake --fast` refuses the flag, writing nothing, unless it holds. All must hold:

| Condition | Why |
|---|---|
| the goal is flagged: `goals.sh add "<text>" --fast --accept "<criterion>"…` or `intake <id> --fast` | a human or intake opts in; nothing infers it |
| `status` is `pending` and `risk` is null or `fast` | a `standard` or `deep` risk always researches; `intake --risk standard\|deep` clears the flag |
| at least one `acceptance[]` item | the plan's Outcomes come from the intake, with no research doc to derive them from |
| the goal text names 1–3 files that exist (`fast_paths`, recorded at `--fast`) | the work is concrete enough to locate |
| `tasks.sh risk --paths <fast_paths>` is `fast`: nothing risky, fan-in <3 | the same classifier as §Risk paths |

`fastpath` re-checks every condition at each tick, so a named file that gained importers or vanished sends the goal back to research, and the row-5 reason says why (`fast path refused: …`). On the fast path, `plan` still runs its own discovery (Phase 0 classification, prior knowledge, its Phase 2 research when it classifies the goal architectural), writes `risk:` from `tasks.sh risk`, and the plan-review critic still gates it. The goal goes `pending → active` with `research_doc` null. Research: [2026-12-12_autonomous-sdlc-redesign.md](../../docs/research/2026-12-12_autonomous-sdlc-redesign.md) §3.

## Running the loop

| Runtime | Command | Persistence | Min interval | Notes |
|---|---|---|---|---|
| `/loop` fixed interval | `/loop 15m /blitz:next --loop` in **its own session** | CronCreate task: expires 7 days after creation, recurring fires jitter up to 30 min late; dies with the session | 1 min | Re-create weekly; re-arm after any `--resume`. `CLAUDE_CODE_LOOP_MANAGED=1` is set: the skill never calls `ScheduleWakeup` |
| `/loop` self-paced | `/loop /blitz:next --loop` | `ScheduleWakeup` between ticks; row 5 ends it with `stop:true`; **not restored on `--resume`**; 20-min fallback wake when the model sets none | model-paced | Short attended runs only |
| Bare `/loop` | `/loop` | reads `.claude/loop.md` (project) or `~/.claude/loop.md` (user), written by `doctor --loop-md` (`/blitz:next --loop`); 25,000-byte cap; edits apply on the next iteration | as above | Same semantics as the two rows above |
| Desktop scheduled task | Claude Desktop task running `/blitz:next --loop` | survives session restart; needs the machine on | 1 min | Overnight local runs |
| Routine (cloud) | Routine prompt `/blitz:next --loop` | fresh cloud session per fire, no permission prompts, commits on `claude/` branches | 1 hour | Nightly and weekly; pair with `crossSessionInbound: hold` |
| Shell loop | `bash ${CLAUDE_PLUGIN_ROOT}/scripts/loop-run.sh [--max-ticks 50] [--budget 8]`: one `claude -p "/blitz:next --loop" --permission-mode auto --permission-prompts none --max-turns 80 --max-budget-usd 8` per tick | fresh context per tick; reads the marker from `--output-format json --json-schema` (`structured_output.marker`, else the final `.result` text, never tool output); sums `total_cost_usd` against `--total-budget` (exit 7); a tick killed with 143 counts as a failed tick and is never replayed; exits 3 when a tick ran without blitz's hooks | as scheduled | **Preferred for long runs**; set `crossSessionInbound: accept` for `-p` workers |
| Claude Projects | coordinator thread runs `next`; one thread per task on its own branch and PR | machine-independent | event-driven | Plugin loads into threads from `.claude/settings.json` or project settings |

A skill's own `ScheduleWakeup` is per-session and disappears with the process; it is never the keep-alive for unattended work. Durable loops are `/loop` in a dedicated session, a Desktop task, a Routine, or the shell loop.

### Headless rules

- Never `--bare`, `--safe-mode`, `disableAllHooks` or `bypassPermissions`: the first three skip every plugin hook (Stop gate, guards, kill switch) and `--bare` is slated to become the `-p` default, so pass the flags explicitly and never rely on defaults. `scripts/loop-run.sh` checks the `.cc-sessions/hooks-alive` sentinel `session-start.sh` writes and stops (exit 3) when a tick ran unhooked.
- `-p` starts in Manual permission mode when nothing sets one: pass `--permission-mode auto --permission-prompts none`, so a call that would prompt is denied instead of hanging and `AskUserQuestion` is removed.
- No `AskUserQuestion` (`next --loop` declares `disallowed-tools: AskUserQuestion`; `-p` disables it anyway); a question becomes a `blocked_reason` and row 1.
- No Task tools (`TaskCreate/Update/List`, `TodoWrite`); `tasks.json` is the task list.
- `-p` workers set `crossSessionInbound: accept`; Routines set `hold`; both carry the messaging auth line on Windows and PID-1 containers ([sessions.md](/_shared/sessions.md), [security.md](/_shared/security.md)).
- Every tick commits and pushes before printing its marker, so a killed session loses nothing.

### `/goal` companion

On the first tick of a session (no prior `skill_start` from this session in the feed), `next --loop` prints the goal line once; the operator pastes it, blitz never sets it itself:

```
/goal <slug>: every task in docs/plans/<slug>/tasks.json is status: done, tsc clean, check-report.md PASS; stop after 40 turns
```

### Loop circuit breaker

Per-task circuit breakers stop one task; nothing else stops a loop that spins: a subagent once repeated the same `npm install` 300+ times over 4.6 hours (about 27M tokens, anthropics/claude-code#15909). `next --loop` appends one line per tick to `.cc-sessions/loop-ticks.jsonl` (main thread only):

```bash
DONE_NOW=$(cat docs/plans/*/tasks.json 2>/dev/null | jq -s '[.[].tasks[]? | select(.status=="done")] | length')
CHANGED=$(git diff --name-only "$HEAD_START" HEAD -- . ':(exclude)docs/plans' ':(exclude).cc-sessions' | wc -l)
PROGRESS=$([ "$DONE_NOW" -gt "$DONE_START" ] || [ "$CHANGED" -gt 0 ] && echo true || echo false)
jq -nc --argjson row "$ROW" --arg plan "${SLUG:-}" --arg task "${TASK:-}" --argjson p "$PROGRESS" --arg e "${TICK_ERROR:-}" --arg r "${RISK:-}" \
  '{ts: (now | todate), row: $row, plan: $plan, task: $task, risk: (if $r == "" then null else $r end), progress: $p, error: (if $e == "" then null else $e end)}' \
  >> .cc-sessions/loop-ticks.jsonl
```

`next-state.sh` opens the breaker after `BLITZ_LOOP_NO_PROGRESS_MAX` (3) trailing build/check ticks without progress or `BLITZ_LOOP_SAME_ERROR_MAX` (5) trailing ticks with the same `error` (the thresholds frankbria/ralph-claude-code uses), and reports row 1: notify, `LOOP_ESCALATE`, no dispatch. Rows 0, 1, 4 and 5 never count. **Build/check convergence.** Build ticks report progress, so the breaker never stops a build ⇄ check cycle. Four rules do: a FAIL or CONDITIONAL report files its findings as tasks (`check` §File findings at plan scope) and row 2 builds them; `filed: []` on a fresh report goes to row 1; a recurring finding fingerprint blocks its task `check-recurring` (row 1); and `next-state.sh` counts row-3 ticks per plan since the last reset (`check_rounds`), sending the plan to row 1 at `BLITZ_MAX_CHECK_ROUNDS` (default 5) without a PASS.

`RISK` is the `risk` field of this tick's `next-state.sh` output. It feeds threshold calibration: `jq -s 'map(select(.risk)) | group_by(.risk) | map({risk: .[0].risk, ticks: length, escalations: map(select(.row == 1)) | length, no_progress: map(select(.progress == false)) | length})' .cc-sessions/loop-ticks.jsonl` shows, per class, how often a plan stalled or escalated. A `fast` class that escalates as often as `deep` means `BLITZ_RISK_*` is set too low.

After a human rules (fixes the spec, unblocks the task), `printf '{"reset":true}\n' >> .cc-sessions/loop-ticks.jsonl` discards the earlier ticks.

**Per-tick budgets.** Cap each tick at the runner, where the platform enforces it: `claude -p "/blitz:next --loop" --permission-mode auto --permission-prompts none --max-turns 80 --max-budget-usd 8` in the shell loop (`scripts/loop-run.sh --budget <usd> --max-turns <n>`) (tune to the plan; a `build` tick with fix rounds is the heaviest). Budget against the weekly limit, not the 5-hour window: parallel waves draw quota linearly with agent count. In a same-session `/loop`, lower the main thread's auto-compact window to 200–300K (`/autocompact 250k`; 5.5 models otherwise compact near 967K) and leave `autoCompactWindow` unset on agents. A scheduled fire re-sends the whole session context each time, so keep ticks thin: Observe, one dispatch, commit, marker.

### Fresh session per tick

Every model degrades with context length and compaction can erase constraints. Prefer a fresh session per tick (Routine, shell loop, Projects thread) over one long `/loop` session; `tasks.json`, `progress.md`, and git are the memory. Inside a long session, `pre-compact-snapshot.sh` writes `HANDOFF.json` with the plan, task, gate path, and never-edit list so a compacted session resumes the same task.

---

## Verification ladder

Each rung has one owner and one kind of verdict; they compose, none replaces another. Details in [quality.md](/_shared/quality.md).

| Rung | Mechanism | Owner | Verdict |
|---|---|---|---|
| Prompt-level check | the skill's own checklist and `tasks.sh verify` output read before claiming done | the running skill | claim |
| `/goal` | prompt-type Stop hook: a separate evaluator judges the transcript each turn; counts against the platform's 8-continuation cap; survives compaction; works under `-p` | user pastes the line; blitz prints it | condition met / not yet / impossible |
| `stop-gate.sh` | deterministic: `gate.json` checks (tsc, selected tests, lint) | blitz Stop hook | pass / block (≤4) |
| `critic` | fresh-context evaluator, no `Write`/`Edit`, `omitClaudeMd`; `--mode reject` (opus) for gates, `--mode survey` (sonnet) for `check`; runs `tasks[].verify[]` through `tasks.sh` | `check`, `build` fix rounds | LGTM / REJECT, JSON findings |
| Bundled `/verify` | the platform's user-only skill; its recorded recipe lives at `.claude/skills/verify/SKILL.md` and `check` reads it for the app-level run | user | the app runs and behaves |

Tests alone are gamed: every behavior task pairs its test command with a non-test check, and `check` runs `tasks.sh verify` for every task in scope before `critic` reads the diff.
