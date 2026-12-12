# Plan: references

Companion to [SKILL.md](../SKILL.md). Two sections: the research-agent prompts that Phase 2 spawns, and the verify-command template table that Phase 3 draws from. Canonical spawn boilerplate (preamble, budget block, write-as-you-go) is in [/_shared/agents.reference.md](/_shared/agents.reference.md) §3; the blocks below inline it so a prompt can be pasted whole.

Variables the main thread substitutes before spawning: `${SLUG}`, `${GOAL}` (the design summary from Phase 1, ≤15 lines), `${OUTCOMES}` (the numbered outcome list), `${STACK_PROFILE}` (the `detect-stack.sh` output), `${CODEBASE_INVENTORY}` (`git ls-files | head -200` or the `onboard` map), `${OUT_DIR}` (`.cc-sessions/sessions/${CLAUDE_SESSION_ID}/plan-${SLUG}`, created with `mkdir -p` first). Resolve every variable with Bash before spawning; never hand an agent a literal placeholder path.

---

## Research-agent prompts

| Agent | Spawn when | Output |
|---|---|---|
| domain | the goal touches an external API, protocol, or standard | `${OUT_DIR}/research-domain.md` |
| library | new packages or version changes are likely | `${OUT_DIR}/research-library.md` |
| codebase | always (architectural) | `${OUT_DIR}/research-codebase.md` |
| infra | Firestore rules, Cloud Functions, CI, env vars, or deploy config change | `${OUT_DIR}/research-infra.md` |

**Workload class for every plan researcher: Medium** ([agents.reference.md](/_shared/agents.reference.md) §3.3). Every prompt below opens with this block:

```
You are a general-purpose agent with Write access. Your task is INCOMPLETE
if ${OUT_DIR}/research-<name>.md does not exist and is non-empty when you finish.
Resolve any ${VAR} in the path with Bash before your first write; never
write to a literal placeholder path.

BUDGET (Medium; skills/_shared/agents.reference.md §3.3):
- Max file reads: 15
- Max web searches: 8 (0 for the codebase analyst)
- Max tool calls: 25 (at 20, finish the current step and reply)
- Max output: 250 lines
- Wall-clock: 5 minutes

WRITE-AS-YOU-GO (MANDATORY):
1. Before your first tool call, stub the output file with `# IN PROGRESS`.
2. After each outcome analyzed, append findings to the file immediately.
3. Never accumulate in memory and write once at the end.

OUTPUT STYLE: terse-technical. No fillers, pleasantries, hedging. Preserve
verbatim: code fences, inline code, URLs, file paths, commands, grep patterns,
YAML/JSON, headings, table rows, error codes, dates, version numbers. No
preamble. No trailing summary. Fragments OK.

CONFIRMATION: emit one line "<name>: <N items written>". Do not echo findings.
```

Spawn each with `Agent` (`subagent_type: general-purpose`). `Explore` cannot write files and fails silently; never use it here.

### Domain researcher

```
You are the domain-researcher for plan ${SLUG}.

[Workload block above.]

RESEARCH FOCUS: External APIs, domain standards, protocols, and patterns relevant to the goal.

GOAL:
${GOAL}

OUTCOMES:
${OUTCOMES}

INSTRUCTIONS:
1. For each outcome, identify external APIs, services, or protocols involved.
2. Research current best practices, authentication patterns, rate limits, and error handling.
3. Look for official documentation, migration guides, and known gotchas.
4. Write findings to: ${OUT_DIR}/research-domain.md (stub the file first, then append as you go).

OUTPUT FORMAT:
## Outcome <n>: <outcome text>
### External Dependencies
- <API/service name>: <key findings>
### Patterns & Best Practices
- <pattern>: <recommendation>
### Risks & Gotchas
- <issue>: <mitigation>
```

### Library researcher

```
You are the library-researcher for plan ${SLUG}.

[Workload block above.]

RESEARCH FOCUS: Package ecosystem, library versions, compatibility, migration paths, and implementation examples.

GOAL:
${GOAL}

OUTCOMES:
${OUTCOMES}

DETECTED STACK:
${STACK_PROFILE}

INSTRUCTIONS:
1. For each outcome, identify required packages and their current stable versions.
2. Check compatibility with the detected stack (especially framework version).
3. Find implementation examples, especially for complex integrations.
4. Note any required peer dependencies or breaking changes.
5. Write findings to: ${OUT_DIR}/research-library.md

OUTPUT FORMAT:
## Outcome <n>: <outcome text>
### Required Packages
| Package | Version | Purpose | Compat Notes |
|---------|---------|---------|--------------|
### Implementation Examples
- <pattern>: <code reference or link>
### Migration / Breaking Changes
- <package>: <notes>
```

### Codebase analyst

```
You are the codebase-analyst for plan ${SLUG}.

[Workload block above; web searches: 0.]

RESEARCH FOCUS: Existing code patterns, reusable modules, integration points, and potential conflicts.

GOAL:
${GOAL}

OUTCOMES:
${OUTCOMES}

PROJECT STRUCTURE:
${CODEBASE_INVENTORY}

INSTRUCTIONS:
1. For each outcome, search the codebase for related existing code.
2. Identify reusable patterns (composables, utilities, components, schemas).
3. Map integration points where new code must connect to existing code.
4. Flag potential conflicts (naming collisions, import cycles, shared state).
5. Write findings to: ${OUT_DIR}/research-codebase.md

OUTPUT FORMAT:
## Outcome <n>: <outcome text>
### Existing Patterns to Reuse
- <file path>: <what it provides>
### Integration Points
- <file path>: <how new code connects>
### Potential Conflicts
- <issue>: <description and suggestion>
### Suggested File Locations
- <new file path>: <rationale based on existing conventions>
```

### Infrastructure analyst (optional)

```
You are the infra-analyst for plan ${SLUG}.

[Workload block above.]

RESEARCH FOCUS: Cloud configuration, security rules, deployment pipeline, environment variables, and infrastructure requirements.

GOAL:
${GOAL}

OUTCOMES:
${OUTCOMES}

INSTRUCTIONS:
1. Review existing infrastructure config (firebase.json, cloud functions, CI/CD).
2. Identify infrastructure changes needed for the outcomes.
3. Check security rules for required updates.
4. Note any environment variables or secrets that must be configured.
5. Write findings to: ${OUT_DIR}/research-infra.md

OUTPUT FORMAT:
## Outcome <n>: <outcome text>
### Infrastructure Changes Required
- <resource>: <change description>
### Security Rules Updates
- <rule>: <current state> -> <required state>
### Environment Configuration
- <variable>: <purpose and where to set it>
### Deployment Considerations
- <consideration>: <details>
```

### Reading the outputs

- Spot-check every file path and package version an agent reports before it enters `plan.md` (TB-3: agent output is not higher-trust than what it read).
- A missing or `# IN PROGRESS`-only file after one retry is a gap; record it under `plan.md` §Risks and pin the assumption with a `grep_present` verify on the task that depends on it.
- The `Suggested File Locations` section of the codebase analyst is the primary input to `--files` in Phase 3.

---

## Verify templates

Every `--verify-cmd` takes the form `"<cmd>::<timeout-seconds>"`. Substitute real paths; a `<placeholder>` in `tasks.json` is a planning defect. Behavior tasks pair a test row with at least one row from the non-test half (`tasks.sh add` enforces it).

| Kind | Template | Timeout | Use when |
|---|---|---|---|
| vitest file | `npx vitest run <file.test.ts> --reporter=dot` | 300 | the task adds or changes a unit/integration test (test runner; needs a partner below) |
| tsc | `npx tsc --noEmit --pretty false` | 180 | any TypeScript change; cheap, deterministic, non-test |
| grep_present | `grep -qE '<pattern>' <file>` | 10 | the task introduces a symbol: `export (const\|function\|class) <name>`, a route string `'/api/<path>'`, an env key `<KEY>=` in `.env.example`, a rules `match /<collection>/` |
| grep_absent | `! grep -nE 'TODO\|return \{\}' <file>` | 10 | every task that writes production code (anti-mock rules, [quality.reference.md](/_shared/quality.reference.md) §Definition of Done); extend the alternation with `Not implemented\|PLACEHOLDER` when the file is new |
| Firestore rules | `firebase emulators:exec --only firestore "npx vitest run <rules.test.ts>"` | 600 | `firestore.rules` changes; the test uses `@firebase/rules-unit-testing` and asserts both allow and deny |
| Cloud Functions | `firebase emulators:exec --only functions,firestore "npx vitest run <file.test.ts>"` | 600 | a callable/trigger changes; the test invokes it against the emulator, not a `vi.mock` of `firebase-admin` |
| Playwright | `npx playwright test <spec.ts>` | 600 | a user-visible flow changes; counts as non-test e2e evidence |
| route existence | `grep -qE "(get\|post\|put\|delete\|route)\(['\"]/<path>['\"]" <router-file>` | 10 | an HTTP route is added; pair with the handler's unit test |
| export existence | `node -e "const m=require('./<built-file>'); if(typeof m.<name>!=='function') process.exit(1)"` | 30 | a compiled entry point must expose `<name>`; for ESM/TS sources prefer the `grep_present` row |
| lint on files | `npx eslint <file1> <file2> --max-warnings 0` | 120 | any JS/TS change; use the project's lint command from `package.json` when it differs |
| bulk batch count | `[ "$(grep -rlE '<new-pattern>' <dir> \| wc -l)" -ge <n> ]` | 30 | a SPIDR split batch: proves the migration reached ≥ `<n>` files in `<dir>` |
| doc exists (spike) | `test -s docs/research/<date>_<slug>.md` | 5 | the only task of a spike plan; `--test-only-ok` is not needed (`test -s` is not a test runner) |
| shell script | `bash scripts/<check>.sh` | 120 | a bespoke check that exercises the change end to end (CLI output, generated file shape); the script lives in the repo, not in the command string |

### Composition rules

- Minimum for a backend task: test row + `tsc` + `grep_absent`.
- Minimum for a frontend task: test row (or Playwright) + `grep_present` on the component export + `grep_absent`.
- Minimum for an infra task: the emulator row that covers the change + `grep_present` on the rule/config key.
- Minimum for a `role: test` task: the test row alone with `--test-only-ok`, plus `--notes "test-only: <why no non-test check applies>"`.
- Order rows cheapest first (`grep` → `tsc` → unit test → emulator → Playwright); `tasks.sh verify` stops at the first failure and the 200-char tail is what `build` reads.
- Quote patterns for the shell that `tasks.sh verify` runs (`bash -c`). The `\|` in the table above is markdown escaping for the table cell only: in the real command keep `|` bare (in ERE `\|` is a literal pipe and the alternation never matches) and backslash only `{` and `}`: `! grep -nE 'TODO|return \{\}' src/x.ts`, `grep -qE 'export (const|function) x' src/x.ts`.

---

## Reuse assessment

Run before every `tasks.sh add` that names a path not yet in the tree. The gate is mechanical (`add` refuses without `--reuse`); the assessment is the planner's job and the plan-review critic re-checks it (pr-07, pr-08).

1. List what the task must provide: the exported symbols, routes, schemas, components or helpers.
2. Search for each: `rg -n '<name>|<synonym>' <src dirs>` on names and nouns, `rg -l '<import path fragment>'` for modules, and LSP `references`/`workspaceSymbol` where `.lsp.json` covers the language. Read the top hits, not just their names.
3. For each candidate, write one `verdict` (≤200 chars): what it already does, and why it is or is not the home for this work.
4. Pick the first decision that fits: `reuse` (call it unchanged), `extend` (add to it), `generalize` (lift shared behavior out of two or more call sites), `consolidate` (merge overlapping implementations into one), `compose` (combine existing pieces), `create` (none of these). `extend`, `generalize` and `consolidate` keep the candidate's existing callers working; when a consolidation moves callers, list them in `--files`.
5. Never consolidate code that only looks alike; same syntax with different reasons to change stays separate. Never create a shared helper for a single caller.

`create` with an empty `candidates[]` is allowed only when `searched` shows a real search for the concept (not just the new file's name). Duplication found that this plan does not need to touch goes under `plan.md` §Risks as debt, not into a task.

## Moved from SKILL.md (body size)

### Interview

Phase 1a, architectural plans. Unless `--autonomous`, run the interview with `AskUserQuestion`, **one question per message**, in this order, skipping any the goal already answers:

1. **Purpose**: who needs this and what changes for them when it ships.
2. **Constraints**: stack, compatibility, deadlines, files or APIs that must not change.
3. **Success criteria**: 2–5 observable outcomes ("a user can…", "`GET /x` returns…"). These become `spec.md` §Outcomes and the Phase 2.5 rows.
4. **Edge cases**: failure modes, empty states, auth boundaries, concurrency.
5. **Tradeoffs**: present 2–3 approaches with one-line cost/benefit each; ask which to take.

Then print a ≤15-line design summary (approach, outcomes, out of scope) and ask: "Write the spec and tasks from this?" **Hard gate:** do not write `spec.md` or call `tasks.sh add` until the answer is yes. A "no" or a change loops back to the affected question.

With `--autonomous`: no questions. Pick the approach with the fewest new files that meets every stated outcome, write every inferred answer as one bullet in `spec.md` §Assumptions, and continue. `-p` workers and sessions with `BLITZ_AUTONOMOUS=1` always run this path, as does a queued goal's plan step.

### spec.md template

```markdown
---
status: active
priority: P1
created: <YYYY-MM-DD>
ship: manual
risk: <fast|standard|deep>   # tasks.sh risk <slug>, raised to the goal's hint; check may raise it, never lower
goal: <G-nnn>                # only with --goal: the queued goal this plan delivers
---
# <Title>

## Goal
<one paragraph: what and why>

## Outcomes
- <observable outcome 1>  → T-00n
...

## Out of scope
- ...

## Assumptions
- <every inferred answer; "none" when the interview answered everything>

## Verification
- `bash ${CLAUDE_PLUGIN_ROOT}/scripts/tasks.sh verify <slug> <id>` per task; `/blitz:check --scope plan <slug>` before ship
- <manual or e2e step that no verify[] captures, if any>
```

Detail moved out of the skill body so it stays under the compaction re-attach cap (the platform keeps only the first 5,000 tokens of a re-attached skill). Behaviour is unchanged; the body links each block at its original position.

### 3.1.1 Bulk-task guard (SPIDR check)

After drafting each task but **before** accepting it, run the bulk-task guard (catches the "migrate 130 files via glob" anti-pattern).

**Reject or split** any task matching either criterion:

1. **File-count heuristic** (two-band):
   - `task.files.length > 5` AND the plan class is not `spike`: **mandatory split**.
   - `task.files.length` in `{4, 5}`: **soft warn**. Append a `decision` line to the activity feed; allow only if no other task shares a parent directory with it.
   - `task.files.length` in `{1, 2, 3}`: **green**.

2. **Horizontal-scope language** (title or notes matches, case-insensitive):
   - `/all \w+ (files|components|modals|routes|tests|pages)/`
   - `/(via|using) (pattern|glob|regex)/`
   - `/across the codebase/`
   - `/every (file|component|store|route|test)/`
   - `/bulk (migrate|refactor|update|rename)/`

**Handling a match:**
- **Interactive:** pause. Offer a SPIDR Data-axis split (one task per parent directory) or downgrade the plan class to `spike`.
- **`--autonomous`:** auto-split by nearest parent directory; recursively split while a batch still has > 8 files. Each batch gets a `grep -c` verify that counts the migrated pattern in that directory, e.g. `[ "$(grep -rlE '<new-pattern>' src/<dir> | wc -l)" -ge <n> ]::30`. If there is no concrete file list, downgrade to spike. Append one `decision` feed line per split.
- **Never auto-accept a bulk task.** List every split in `plan.md` §Risks.

## Plan review

`--review` is how an unattended plan replaces the human who would otherwise read it before `build`: `next --loop` passes it for every queued goal. The plan the agent wrote also holds the `verify[]` commands that will judge its own work, the point where coding agents game their checks most (METR 2025; EvilGenie 2025), so a fresh critic reviews the checks before any code exists.

1. Phase 4 writes `spec.md` with `status: paused`; `next-state.sh` never dispatches a paused plan.
2. Spawn the critic (`risk: fast` → `model: "sonnet", effort: "medium"`; otherwise as shown; [loop.reference.md](/_shared/loop.reference.md) §Risk paths):
   ```
   Agent({ subagent_type: "blitz:critic", description: "plan review", model: "opus", effort: "high",
           prompt: "MODE: plan-review\nPLAN: <slug>\nRESEARCH: <doc or none>\n" })
   ```
   Parse the reply as JSON ([critic.md](../../../agents/critic.md) §7); MALFORMED or MISSING → one re-spawn, then treat as REJECT.
3. Derive the verdict: `jq '[.findings[] | select(.authority=="reject" and .confirmed==true)] | length'` non-zero → REJECT.
4. **LGTM** with a non-empty `holdout[]`:
   ```bash
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/tasks.sh" holdout <slug> '<cmd>::<timeout>' …   # one arg per holdout[] entry
   bash "${CLAUDE_PLUGIN_ROOT}/scripts/tasks.sh" holdout <slug> --lock                  # adds test files the holdout commands name
   ```
   then `Edit` `docs/plans/<slug>/spec.md`: `status: paused` → `status: active`.
   `progress.md`: `Ruling: plan-review LGTM; <n> held-out checks`. Never print the held-out commands into `plan.md`, `spec.md` or the reply: `dev` reads those.
5. **REJECT, remediation rounds** (at most 2; the counter is `review_round` in `spec.md` frontmatter, absent = 0). Self-critique loops without an external check make plans worse (Kambhampati et al., ICLR 2025), so each round fixes only what a confirmed `reject` finding names and the critic is always a fresh spawn:
   - fix each finding at its source: `tasks.sh reset-verify <slug> <id> '<cmd>::<t>' …` for a check that cannot fail or proves nothing (pr-01, pr-02, pr-06; refused once a task was attempted), `tasks.sh set <slug> <id> depends_on=…` (pr-05), `tasks.sh add` for an uncovered Outcome (pr-03), `Edit` of `plan.md`/`spec.md` §Assumptions (pr-04), a new `--reuse` or a changed approach (pr-07, pr-08; `reset-verify` cannot change `reuse`, so a task whose reuse decision changes is replaced: add a new id, then `tasks.sh drop <slug> <old> --by T-0nn`, which removes the old task and points every `depends_on` naming it at the new id; it refuses a task already attempted, and a superseded task is never parked as `blocked`, which would stall the plan);
   - `Edit` `spec.md`: `review_round: <n+1>`; `progress.md`: `Ruling: plan-review round <n+1> REJECT <pr-ids>; fixed <ids>` (a dropped task as `<old> superseded by T-0nn`);
   - re-spawn the critic (step 2) with `PRIOR:` listing the previous round's findings (≤200 chars each) so it confirms each is fixed, then go to step 3.
6. **Escalate** when a REJECT arrives at `review_round: 2`, on MALFORMED twice, or on LGTM with an empty `holdout[]`: keep `paused`; append `## Review` to `spec.md` with one line per finding (`pr-0n: <what>`, ≤200 chars); `progress.md`: `Ruling: plan-review REJECT <pr-ids> after <n> rounds`; last reply line `ESCALATE: plan-review <pr-ids>`.

### Coverage matrix

Phase 2.5 writes outcomes × artifacts into `plan.md` §Coverage; every ✗ is a gap and becomes a task.

```markdown
| Outcome  | Schema  | API     | Store   | Page    | Rules   | Test    |
|----------|---------|---------|---------|---------|---------|---------|
| Login    | ✓ T-001 | ✓ T-002 | ✓ T-003 | ✓ T-005 | ✓ T-004 | ✓ T-006 |
| Redirect | n/a     | n/a     | ✓ T-003 | n/a     | ✓ T-004 | ✗ GAP   |
```

### GitHub issues

Off by default. When set and `gh` is available and signed in: one issue per task, title `[<slug>] T-00n <title>`, body = files, verify commands, depends_on; then `tasks.sh set <slug> T-00n notes="issue:#<n>"`. If `gh` is missing, print one line and continue; the plan is valid without issues.

## Goal intake

`plan <slug> --autonomous --from-research <doc> --goal <id> --review` is the loop's plan step for a queued goal ([loop.reference.md](/_shared/loop.reference.md) §Goals). `research --goal <id>` recorded the intake with `goals.sh intake`; read it with `bash ${CLAUDE_PLUGIN_ROOT}/scripts/goals.sh get <id>` (`risk`, `acceptance[]`, `assumptions[]`; a goal queued before intake existed has none of them, and the plan derives Outcomes from the research doc as usual).

| Intake field | Lands in | Rule |
|---|---|---|
| `acceptance[n]` | `spec.md` §Outcomes as `- <outcome> (A<n>) → T-00k` | Every item maps to at least one Outcome, and that Outcome's task carries a `verify[]` check that fails when the criterion is not met (an outcome check, never `test -f`). One Outcome may cover several items. |
| `assumptions[]` | `spec.md` §Assumptions | Copied verbatim, then the plan's own inferences. |
| `risk` | `spec.md` `risk:` | The higher of the goal's hint and `tasks.sh risk <slug>`: fast < standard < deep. Risk only goes up ([loop.reference.md](/_shared/loop.reference.md) §Risk paths). Log `Ruling: risk <r> (goal hint <h>, tasks.sh <t>)`. |

```bash
G=$(bash "${CLAUDE_PLUGIN_ROOT}/scripts/goals.sh" get "$GOAL_ID")
HINT=$(printf '%s' "$G" | jq -r '.risk // "fast"')
COMPUTED=$(bash "${CLAUDE_PLUGIN_ROOT}/scripts/tasks.sh" risk "$SLUG" | jq -r .risk)
RISK=$(jq -rn --arg a "$HINT" --arg b "$COMPUTED" '["fast","standard","deep"] as $o | if ($o | index($a)) > ($o | index($b)) then $a else $b end')
```

Write `goal: <id>` into the `spec.md` frontmatter so the plan-review critic reads the same intake: its `pr-09` rejects an acceptance item with no `(A<n>)` Outcome, an Outcome whose task's checks cannot fail on it, and a `risk:` below the goal's hint ([critic.md](../../../agents/critic.md) §9).

**Fast path** (no `--from-research`; [loop.reference.md](/_shared/loop.reference.md) §Fast path): `next` sends a pending goal straight here when `goals.sh fastpath <id>` holds. There is no research doc. The inputs are the goal text, its `acceptance[]` and the files in `fast_paths`: read those files in Phase 1.0 before the design. Phase 0 classifies as usual, and an architectural class still runs Phase 2 research. The Phase 0 stop rule does not apply under `--goal`: the loop tracks a goal through its plan, so write one. `plan.md` §Research reads `none: goal fast path (<fast_paths>)`. `risk:` is still the higher of the hint and `tasks.sh risk <slug>`, so a plan that grows past the named files is not fast.

An acceptance item no task can check (it needs a human, or production data) is not dropped and not reviewed: list it under `plan.md` §Risks with the reason, leave `status: paused`, and end with `ESCALATE: plan-review acceptance <A-ids>`. `next` records the goal `escalated` as for any plan-review escalation.
