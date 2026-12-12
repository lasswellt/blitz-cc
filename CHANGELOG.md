# Changelog

All notable changes to the blitz plugin are documented here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## Release process

Bump `.claude-plugin/plugin.json` (`version`, `description`) and `.claude-plugin/marketplace.json` (`version`) together, add a section here, and run `scripts/check-version-sync.sh` and `scripts/gen-catalog.sh --check` (no numeric inventory in prose; the catalog is generated). `/blitz:ship` does this.

## [Unreleased]

## [3.23.0] · 2026-12-12

### Added
- **`/blitz:site-audit <url>`, a read-only website audit** (slash-only). Collectors under `scripts/site-audit/` (Node with the preinstalled Playwright, no image libraries, no network installs) run behind one entry point, `scripts/site-audit.sh`, with exit codes 0, 2 usage, 3 tool missing and 4 gate failed. Every browser context aborts POST, PUT, PATCH and DELETE (or stubs them with `--stub-writes`), refuses WebSockets, service workers, downloads and analytics hosts, and never presses an unnamed control or one whose name matches the destructive pattern. `discover` alternates `crawl` and `sweep` until a round adds no page and no state (`state/rounds.jsonl`); `capture` shoots five widths in light and dark where the page supports dark; `probe`, `fingerprint`, `vitals` (Lighthouse only when local, CDP otherwise) and `seo` raise rows from `registry.json`; `sheet` builds contact sheets and `visual-drift.html`; `regression` writes a Playwright screenshot suite; `coverage --check` fails while a control lacks an outcome, a page lacks a capture, a finding lacks evidence or a gap lacks a reason. The plugin workflow `/blitz:site-audit-lenses` (`workflows/site-audit.js`) runs the vision, drift, responsive, accessibility, performance and SEO, conversion, brand and (with `--source`) source-trace lenses plus one agent per competitor, dedupes in plain JS (DUPLICATE, COINCIDENT, CLUSTER), runs one opus refuter per lens batch and a completeness critic that may re-run lenses twice. Deliverables land in `docs/audits/website/<host>/`. Contract: `scripts/site-audit/CONTRACT.md`; tests: `hooks/tests/site-audit*.bats` against a local fixture site and `workflows.bats`. `doctor` D-319 reports Playwright, Chromium, `axe-core` and `lighthouse` as INFO.

## [3.22.0] · 2026-12-12

### Added
- **Risk class in the tick ledger.** Each `loop-ticks.jsonl` line carries the tick's `risk`, and `loop.reference.md` §Loop circuit breaker gives a per-class `jq` for calibrating `BLITZ_RISK_*`. The redesign research records its remaining candidates as decided (§8.1) and its tool licences as checked (§7).
- **Plan defaults from check outcomes.** `learn` now ends every run with `scripts/plan-defaults.sh build`, which reads every active and archived plan and `docs/sweeps/findings.jsonl` and rewrites `docs/solutions/plan-defaults.json` (`blitz-plan-defaults/1.0`): finding rules that recurred (filed in two or more places, blocked `check-recurring`, or regressed in the ledger), escalation reasons per path from `blocked_reason` and `progress.md`, risk promotions, and plan-review reject classes seen in two or more plans. The file holds ids, paths and counts only, and `tasks-guard.sh` lets only the script write it. `plan` reads it with `plan-defaults.sh match <paths>`: a recurring rule with a usable registry detector becomes a required non-test verify check on the tasks that touch its paths, any other recurring rule becomes a held-out check, and a recurring reject class is pre-checked before review. `tasks.sh risk` raises its class to the floor those paths carry (deep for `hard_spec`, `oracle-underivable`, `test-assertion-suspect`, `check-recurring` and promotions; standard for `circuit-breaker`, `scope-expansion-needed`, `ratchet:*`) and reports it as `signals.history`. `check` adds a `rule: <id>` notes token to every task it files so recurrence groups by rule. Contract: `loop.reference.md` §Plan defaults. Research: [2026-12-12_autonomous-sdlc-redesign.md](docs/research/2026-12-12_autonomous-sdlc-redesign.md) §2, §3.
- **Goal intake.** `goals.sh intake <id> [--risk fast|standard|deep] [--accept "<criterion>"]… [--assume "<text>"]…` records a risk hint, observable acceptance criteria and assumptions on a queued goal. Each item is one line of at most 200 characters, injection-scanned like the goal text, at most 20 per list. `goals.sh show <id>` prints the goal with its intake, and `list` adds the risk and acceptance count. Goals without the fields stay valid. `research --goal <id>` writes the intake at the end of a goal's research step. `plan --goal <id>` maps each criterion to an Outcome tagged `(A<n>)` and a task check, copies the assumptions, writes `goal: <id>` into `spec.md`, and seeds `risk:` as the higher of the hint and `tasks.sh risk`. The plan-review critic gains `pr-09` for a missed criterion or a lowered risk. `next` passes `--goal <id>` on both goal steps. Research: [2026-12-12_autonomous-sdlc-redesign.md](docs/research/2026-12-12_autonomous-sdlc-redesign.md) §3.
- **Research fast path for goals.** A pending goal skips the research step and goes straight to `plan --autonomous --goal <id> --review` when discovery already answers it. `goals.sh fastpath <id>` is the one definition: the goal is flagged with `goals.sh add "<text>" --fast --accept "<criterion>"` (or `intake <id> --fast`), its risk is null or `fast`, it has an acceptance criterion, its text names 1 to 3 existing files, and `tasks.sh risk --paths` on them is `fast`. `--fast` is refused with nothing written when any condition fails, and `--risk standard|deep` clears the flag, so a deep goal always researches. `next-state.sh` re-checks the conditions every tick and reports `goal_step: plan`, `goal.fast_path: true` and a reason naming the fast path; a refused fast path names why. `goals.sh add` now takes the intake flags too. `plan` still runs its own discovery and the plan-review critic still gates the plan. Research: [2026-12-12_autonomous-sdlc-redesign.md](docs/research/2026-12-12_autonomous-sdlc-redesign.md) §3.
- **Eval cases for the redesign's new behaviour.** `risk-paths` (a plan on `src/auth/` writes `risk: deep`), `risk-paths-fast` (a one-function goal plans `risk: fast`), `plan-review-remediation` (checks that cannot fail are fixed through `tasks.sh reset-verify` and the plan ends `active`, or escalates with `ESCALATE: plan-review`), `reuse-gate` (an existing slug helper is recorded as `reuse`, never re-created), `goal-intake` (`goal:`, `(A<n>)` Outcomes, assumptions and the risk hint reach `spec.md`), `research-fast-path` (`next` sends a `--fast` goal straight to `plan --goal` with no research doc) and `plan-defaults-floor` (a `test-assertion-suspect` history on a path floors its plan at deep). Fixtures write state through the plugin's own `tasks.sh`, `goals.sh` and `plan-defaults.sh`; `hooks/tests/eval-fixtures.bats` runs every fixture and checks the state each case relies on. `evals/README.md` documents the Write and Edit grant the plan cases need and the `TMPDIR` the Linux sandbox needs. Research: [2026-12-12_autonomous-sdlc-redesign.md](docs/research/2026-12-12_autonomous-sdlc-redesign.md) §8.
- **`tasks.sh drop <plan> <id> [--by <new-id>]`.** Removes a task no builder has tried (the `reset-verify` test) and points every `depends_on` naming it at the replacement, or removes the edge without `--by`; refuses an unknown replacement and a cycle. Plan-review remediation now drops a superseded task with it. Before, the recipe parked the old task as `blocked` `scope-expansion-needed`, so the plan could never reach all done and plan defaults counted the housekeeping as an escalation.
- **Eval cases for the specialised critics.** `research-critic-uncited` (an uncited `scope:` claim must end CITATIONS_MISSING), `research-critic-sourced` (three sourced claims on three domains must not be rejected) and `design-critic-defect` (a ghost CTA on an off-tone grayscale screenshot must not PASS, on the static fallback with no browser). Each scored 3/3 over 3 runs. They measured research §8 item 10, merging both critics into `critic` modes, which was declined: a merged critic would carry WebFetch and the Playwright tools in `reject` mode too. Evidence and reason: research doc §8, `agents.reference.md` §11.1. `eval-fixtures.bats` checks each fixture's planted state.

### Changed
- **blitz-guard refuses every plan-state write in a critic.** The mod's read-only check now refuses `tasks.sh add-verify`, `reset-verify`, `drop` and `holdout` (entries or `--lock`) as well as `init|add|set`; `verify` and `holdout <plan> --run` still pass. Before, a critic could replace the checks that judge the builder with `reset-verify`. The `critic` description now counts its three modes, the agents.md routing matrix and agents.reference.md §1 route `MODE: plan-review` (opus · high, sonnet · medium at `risk: fast`), and the README `learn` row names `docs/solutions/plan-defaults.json`.
- **A stalled plan escalates instead of ending the loop.** When an active plan has nothing `in_progress` and nothing ready because what is left is `blocked` with a non-escalating reason (`circuit-breaker`, `scope-expansion-needed`, `dependency-missing`, `ratchet:*`) or waits on such a task, and rows 2 to 4 find nothing else, `next-state.sh` now reports row 1 `plan <slug> stalled: only blocked tasks remain (<id> <reason>)`. Before, the tick printed `LOOP_DONE` (or, for a goal plan, `active with no open work`) and `loop-run.sh` exited as if finished. `loop.md`, `loop.reference.md` and `next` describe the stall; the `next` field table now lists `check-recurring` in `escalate`, defines `check_stale` as freshness only and adds `risk`.
- **Reopened tasks feed plan defaults.** When `check` reopens a done task with `add-verify`, it appends the finding's `rule: <id>` token to the task's notes, and `plan-defaults.sh build` now counts any task with a `rule:` token or blocked `check-recurring`, not only `origin: check`, so the most common filing path reaches `recurring_rules`.
- The plan-review critic's held-out rule is consistent: 1 to 3 checks per plan, each proving one Outcome, the weakest-covered Outcomes first. The artifacts table names `next --loop` row 4 and `ship` as the writers of `docs/plans/archive/`.
- **Script docs match the scripts.** The env index in `hooks/scripts/README.md` drops `BLITZ_COUNT_MODEL` (nothing reads it), names `SESSIONS_DIR` in place of `BLITZ_SESSIONS_DIR`, moves `BLITZ_BASE` to the knobs scripts read, and adds the risk, check-cap, plan-defaults, stack-cache, registry-read, mailbox, dup-scan and registry tool overrides with their defaults. `security.reference.md` §Execution exceptions records `tasks.sh holdout --run`. `loop.reference.md` §Scripts lists exit 4 and the `reset-verify`, `holdout`, `fp`, `risk` and `fanout` commands, and its `next-state.sh` table matches what each row fills. `findings.sh` no longer documents an exit 1 it never returns, and its usage now prints the Contract and Exit lines.
- **`plan` stop rule follows build's inline conditions.** `plan` now suggests `/blitz:build "<sentence>"` only when all of build §0.3 holds: one sentence, at most 5 files, and no new dependency, directory, schema, auth or env change. Before, any one-sentence diff stopped there, so an auth change was sent to an inline build that refuses it and routes it back to `plan`. The `risk-paths` eval found it.
- **Fan-out runs on the deep path only.** `tasks.sh fanout <slug> [--parallel]` decides whether `build` runs waves: yes on a `risk: deep` plan (from `spec.md`, else computed), or when the user passed `--parallel`; otherwise one `dev` per task and no `build-wave` call. The flag wins over a non-deep plan and `build` logs a `Ruling:` line for it. `BLITZ_FANOUT=off` keeps a deep plan sequential. `audit` keeps `audit-sweep` on every run and documents why: it has no plan risk, and its two passes per pillar are its confidence signal. `loop.reference.md` §Risk paths gains a fan-out row.
- **The check registry, ratchet and REVIEW.md docs agree.** Registry enforcement no longer names the retired `code-sweep` skill: det-08 is `check`, det-17 is the `build` circuit breaker, and `check:anti-mock` drops it. det-06 and det-15 lose a bare `ratchet` entry that named no metric, and `tia-escaped-failures` lists `skill:check` once. `dup_new_clones` (absolute floor 0) and `dep_vulns` join the `ratchet.json` schema and bootstrap, so the critic's ratchet check sees them; `doctor --migrate` backfills both keys into an existing file with a backup. `complexity_hotspots` (det-25) is an advisory signal, collected and never ratcheted, so it can no longer flip a verdict. The severity tiers list det-21 to det-25. `check` §1.2 names which detectors run there and which run elsewhere. The `REVIEW.md` export table matches what `gen-review-md.sh` renders. `check-registry-validate.sh` rejects duplicate enforcement entries; `gen-review-md.bats` pins the rendered sections.
- **Release docs match Unreleased behaviour.** `SECURITY.md` lists the `goals.sh` and `plan-defaults.sh` grants of `research`, `plan` and `learn`. The README loop diagram and row 5 show the research fast path. The plugin description says waves run on deep-risk plans or on request. The redesign research doc records goal intake, the fast path, plan defaults and deep-path fan-out as shipped (§8 items 11 to 14).
- **Section-reference gate is tested.** `agents.md` cites `agents.reference.md` §11.1 by link in the `design-critic` row, so `check-section-refs.sh`, `ci-local.sh` and CI pass again. `pre-commit-validate.bats` now covers that gate: a bare §N that resolves only in a protocol's reference blocks a blitz commit, and the linked form is allowed.

## [3.21.0] · 2026-12-12 · smaller context, content-keyed discovery, more language servers

Third release from the autonomous-SDLC redesign research ([docs/research/2026-12-12_autonomous-sdlc-redesign.md](docs/research/2026-12-12_autonomous-sdlc-redesign.md) §8 items 8–9). Fewer skill descriptions ride along in every turn, the check registry can no longer be pulled into context whole, the stack profile is never stale, and the reuse gate's LSP search reaches more languages.

### Added
- **Registry Read guard.** `tasks-guard.sh` refuses a Read of `check-registry.json` (about 35K tokens) without a `limit`, or above `BLITZ_REGISTRY_READ_LINES` (300), and prints the `jq` recipe. Ranged reads pass, so editing the file still works.
- **Language servers for Java, Ruby, C#, PHP and Swift** (`jdtls`, `ruby-lsp`, `csharp-ls`, `phpactor language-server`, `sourcekit-lsp`), each a `/config` option like the existing four. `doctor` D-317 checks only the detected stacks' binaries.

### Changed
- **Slash-only:** `doc-gen`, `dep-health`, `perf-profile` and `onboard` set `disable-model-invocation: true`; type them as before. `skill-slash-only.bats` keeps them so and refuses a `Skill(...)` grant that could not reach them.
- **`detect-stack.sh` caches by content.** The design-adapter profile is keyed by a hash of every input it reads (manifests, configs, lockfiles, `src/` index plus modified and untracked content, the script) in `.cc-sessions/index/`, replacing the one-hour TTL that served a stale adapter after a `package.json` edit. `BLITZ_STACK_CACHE=0` bypasses it; the old cache file is removed.
- `critic` and `audit` query the registry with `jq` and list the current reject and advisory detector ids.

## [3.20.0] · 2026-12-12 · risk paths, structured loop ticks, cross-language detectors

Second release from the autonomous-SDLC redesign research ([docs/research/2026-12-12_autonomous-sdlc-redesign.md](docs/research/2026-12-12_autonomous-sdlc-redesign.md) §8 items 5–7). Small, low-risk plans stop paying for full-depth review, the headless loop reads a typed tick result instead of grepping output, and secrets, vulnerable dependencies, SAST findings and complexity are checked in every language.

### Added
- **Risk paths.** `tasks.sh risk <plan>` and `tasks.sh risk --diff <base>` print `{risk: fast|standard|deep, signals}` from risky paths (one `RISK_PATH_RX`: auth, payments, migrations, secrets, schema, CI, infra, the loop's own guards), fan-in, file count and task count (`BLITZ_RISK_*`). `plan` writes `risk:` into `spec.md`; `next-state.sh` reports it. Fast plans get a sonnet plan-review critic; deep plans start `dev` at effort high and get a high-effort check critic plus the survey fan-out. The critic, held-out checks and locks run on every path. `check` promotes a plan to deep on a P0/P1, a lock violation or `check-recurring`; nothing lowers it. Detail: `skills/_shared/loop.reference.md` §Risk paths.
- **det-22…25, cross-language detectors** (`stacks: ["*"]`): gitleaks on `BLITZ_BASE..HEAD` (P1 reject), osv-scanner vulnerability count (ratchet `dep_vulns`), semgrep findings new since the merge base (advisory; `BLITZ_SEMGREP_CONFIG`), lizard functions over CCN 15 (ratchet `complexity_hotspots`, advisory). Each tool is optional.
- **`skip` exit codes.** The exit-code contract gains `"skip":[3]`: a missing tool is reported skipped, never passed. `check-registry-validate.sh` rejects a skip code that also means pass, finding or error. det-21 adopts it.
- **`loop-run.sh --total-budget USD`** stops (exit 7) once the ticks' summed `total_cost_usd` reaches it.

### Changed
- **`loop-run.sh` reads a structured tick result.** Each tick runs with `--output-format json --json-schema` (`{marker, row, summary}`); the marker comes from `structured_output`, else the final `.result` text, never from tool output or stderr. A tick killed with exit 143, or an `is_error` result, counts toward the three-in-a-row stop and is never replayed. SIGINT/SIGTERM stop the running tick. `--output-format`, `--json-schema` and `-p/--print` are refused as extra flags.
- **Claude Code floor 2.1.304** (`cc_min`): the subagent resume fix that `build`'s fix rounds rely on, `-p` Manual default (2.1.302), and `--json-schema`.
- `check`'s critic-effort rule calls `tasks.sh risk --diff` instead of its own path regex.

## [3.19.0] · 2026-12-12 · reuse-first plans, duplication gate, plan-review remediation, test locks

First release from the autonomous-SDLC redesign research ([docs/research/2026-12-12_autonomous-sdlc-redesign.md](docs/research/2026-12-12_autonomous-sdlc-redesign.md) §8 items 1–4). A plan now has to show what existing code it evaluated before creating anything, a check fails on duplication a change adds, plan review fixes its own rejections within a bound, and builders can no longer pass by editing the tests that judge them.

### Added
- **Reuse-first gate.** `tasks.sh add --reuse '{decision, candidates[], searched}'` is required for `plan`/`issue:N` tasks whose `--files` name a path not yet in the tree (`check`, `audit`, `learn` fix tasks are exempt). Decisions follow reuse → extend → generalize → consolidate → compose → create; `create` needs candidates or a recorded search. The plan-review critic gains `pr-07` (unjustified create, or a duplicate the critic finds) and `pr-08` (candidate dismissed without a reason, or look-alike consolidation). Procedure: `skills/plan/references/main.md` §Reuse assessment.
- **det-21, new duplication on changed lines.** `scripts/dup-scan.sh` runs jscpd (MIT, from PATH or the project's `node_modules/.bin`, never downloaded) and counts clone pairs with a side on a line added since `BLITZ_BASE`; duplication in untouched code stays debt. `// blitz:dup-allowed: <reason>` opts a copy out. No jscpd → exit 3, recorded as skipped, never as a pass. Ratchet metric `dup_new_clones`, floor 0.
- **`tasks.sh reset-verify`** replaces a task's `verify[]` only while it is open, never attempted and never verified, so plan repair cannot soften a check a builder already failed.
- **Test-file lock.** `tasks.sh holdout <plan> --lock` hashes the existing test files the plan's checks and held-out checks name into `holdout.json` `.locks`; the first hash wins. `holdout --run` reports a lock changed or deleted while no task's `files[]` owns it, and `check` files it as P0 (FAIL).

### Changed
- **Plan review remediates before escalating.** On REJECT, `plan --review` fixes what each confirmed finding names and re-spawns a fresh critic with `PRIOR:`, up to 2 rounds (`review_round` in `spec.md`), then escalates. Critic findings carry a `fix` field.
- **DUP1 retired.** The Vue/Firebase-only identical-window rule is replaced by det-21 for every stack.
- `plan` SKILL.md moves the `spec.md` template and research-agent table to its references to stay under the body cap.

## [3.18.0] · 2026-12-11 · goal-to-check autonomy: queued goals, plan review, build/check convergence

A goal queued with `/blitz:next --goal` now runs unattended from research to a passing check: research, a plan the plan-review critic must pass, then build and check rounds until PASS. Ship stays human. Research: [docs/research/2026-12-11_autonomy-best-practices.md](docs/research/2026-12-11_autonomy-best-practices.md).

### Added
- **Goal queue.** `scripts/goals.sh` is the only writer of `docs/plans/goals.jsonl` (injection-scanned, tick-budgeted, default 60). `next-state.sh` reports the first open goal; row 5 runs its next step (research, `plan --autonomous --from-research --review`, close) instead of `LOOP_DONE`, and row 1 escalates a goal over budget or whose plan stayed paused.
- **`plan --review` and critic `MODE: plan-review`.** The plan is written `paused`; a fresh opus critic rejects `verify[]` checks that cannot fail, test-only behavior checks, unproven outcomes and drift from the research Recommendation. On LGTM it writes held-out checks (`tasks.sh holdout`, `docs/plans/<slug>/holdout.json`) and the plan goes active; on REJECT the goal escalates.
- **`scripts/loop-run.sh`**, the shell-loop driver: one `claude -p` per tick with `--permission-mode auto --permission-prompts none`, a per-tick budget and turn cap, and stop codes per marker. `session-start.sh` writes `.cc-sessions/hooks-alive`; the driver stops (exit 3) when a tick did not recreate it, because `--bare`, `--safe-mode` and `disableAllHooks` silently turn off the Stop gate, the guards and the kill switch.
- **Finding fingerprints.** `tasks.sh fp` and `tasks.sh add --fingerprint` (exit 4 on a repeat); new `blocked_reason` `check-recurring`, which escalates.

### Changed
- **A check FAIL goes back to build.** At plan scope, FAIL and CONDITIONAL file confirmed REJECT findings, P0/P1, red gates and failing held-out checks as tasks: `add-verify` reopens the done task that owns the file with the failing command as a new verify, otherwise a new `origin: check` task. Unattended `--fix` is mechanical-only, so check never grades code it wrote. `next-state.sh` escalates on a recurring finding, on a fresh report with `filed: []`, and after `BLITZ_MAX_CHECK_ROUNDS` (5) check ticks without PASS. The reject critic receives the prior round's findings as `PRIOR:`.
- **`check` runs plan-review held-out checks** before PASS; `tasks-guard.sh` refuses direct writes to `goals.jsonl` and `holdout.json`, and refuses a `blitz:dev`/`blitz:test-writer` read of `holdout.json` (Read added to its matcher).
- **Headless recipes** pass `--permission-mode auto --permission-prompts none` (`-p` defaults to Manual mode) and forbid `--bare`, `--safe-mode`, `disableAllHooks`.
- **CI runs `claude plugin validate --strict .`** on the plugin, not only on the mod.

### Fixed
- **`stop-gate.sh` could let a turn end on a failing check.** It blocked with exit 2 and blank stdout, and its reason quotes the check's output; a missing-file error there reads as a missing hook script, which does not block. It now prints `{"decision":"block","reason":…}` and exits 0.

## [3.17.0] · 2026-12-10 · findings ledger and drift tracking; consumer commits no longer blocked by the plugin's own caps

A findings ledger and per-file drift tracking, so audits, checks, page audits and TODO scans stop starting from zero on every run. Research: [docs/research/2026-11-29_audit-drift-tracker.md](docs/research/2026-11-29_audit-drift-tracker.md); plan: `docs/plans/audit-drift-tracker/`.

### Added
- **`scripts/findings.sh`, the only writer of the tracked findings ledger `docs/sweeps/findings.jsonl`.** Subcommands `add`, `import`, `reconcile`, `status`, `rule` and `merge`. A finding's id is a content fingerprint (check, path, whitespace-collapsed snippet, occurrence), not a line number, so it survives code moving. `reconcile` labels each finding `new`, `recurring`, `regression` or `fixed`; `rule` marks an accepted exception that never flips back. `import` reads generic jsonl, a design-drift inventory and an earlier audit's `findings.jsonl` (duplicate and refuted rows skipped). `merge` unions two ledgers by id and works as a git merge driver.
- **`scripts/drift-scan.sh` counts drift per category and per file** over `git ls-files` only: raw hex colours, undefined colour tokens, raw controls where a design-system component exists, hand-rolled cards and modals, inline SVG icons, banned terminology, and untracked or expired TODOs. Patterns come from the registry's `drift_category` rows and are read, never executed; Vue files are split into template, script and style regions; sanctioned `var(--token, #fallback)` hex, token definition files, comments and the design-system package's own source are excluded.
- **`.blitz-drift.json`, a data-only project config** (`templates/drift.default.json`, documented in `skills/_shared/quality.reference.md` §Drift) naming the design-system package and components, token files, allow rules, terminology and a mode per category. Every category defaults to `advisory`.
- **New registry rows** for each drift category, with a `drift_category` field that `hooks/scripts/check-registry-validate.sh` holds to an enum and to deterministic, advisory rows.

### Changed
- **`docs/sweeps/ratchet.json` moves to `blitz-ratchet/1.1`** with a `drift` section of per-file counts; `check` migrates a 1.0 file in place. A file whose count rises fails `/blitz:check` only for categories a project set to `ratchet` or `block`; otherwise it is a P3 note.
- **`/blitz:check`, `/blitz:audit`, `/blitz:todo`, `/blitz:ui-audit` and `/blitz:browse` write to the ledger.** Full runs reconcile; scoped runs only add, so findings outside the scope are never marked fixed. `todo check` now runs through `drift-scan.sh`, and a TODO written `TODO(#n)`, `TODO(B-n)` or `TODO(YYYY-MM-DD)` counts as tracked.
- **`hooks/scripts/tasks-guard.sh` also guards `docs/sweeps/findings.jsonl`**: direct writes, redirects, `sed -i`, `tee` and `mv`/`cp` onto it are refused, including when the same command also calls `scripts/findings.sh`.

### Fixed
- **`pre-commit-validate.sh` blocked every `git commit` in every consumer project under 3.16.2.** Its plugin self-checks (version sync, SKILL.md lint, check registry, protocol head caps, section refs) resolved from `CLAUDE_PLUGIN_ROOT`, which is set on every hook run, so they validated the installed plugin instead of the repo being committed, and 3.16.2 shipped `skills/_shared/loop.md` at 10,059 B against its 9,500 B cap. They now run only when the committed repo is blitz itself and resolve against that repo; the secret-file and banned-pattern checks still run everywhere. `loop.md` is back under its cap, with the `tasks.sh add-verify` / `set … depends_on=` rows and the `notes` writer rule moved to `loop.reference.md`.
- **The CI "Workflow JS syntax" gate failed on every commit since mid-October with no workflow change.** Newer Node detects ES-module syntax from `export const meta` and then rejects the top-level `return` each workflow script ends with. `scripts/check-workflow-syntax.sh` now parses each script as the Workflow runtime runs it (an async function body), and both `ci.yml` and `scripts/ci-local.sh` call it; a real syntax error still fails.

## [3.16.2] · 2026-11-28 · stack detection runs through bash in grants and injections

The plugin directory's policy check reported "Pre-approves broad shell access in allowed-tools" for v3.16.1, and its guidance says a script run directly can count as broad. The accepted form runs a plugin script through `bash`, so the stack-detecting skills now do. Research: [docs/research/2026-11-28_directory-policy-refusal.md](docs/research/2026-11-28_directory-policy-refusal.md); plan: `docs/plans/directory-residual-fixes/`.

### Changed
- **The stack-detecting skills (audit, build, check, doc-gen, doctor, onboard, perf-profile, plan, research, ship, ui-build) pre-approve `Bash(bash ${CLAUDE_PLUGIN_ROOT}/scripts/detect-stack.sh *)` and inject `!`bash ${CLAUDE_PLUGIN_ROOT}/scripts/detect-stack.sh``**, where they previously ran the script directly.
- **Rule 12 of `hooks/scripts/skill-frontmatter-validate.sh` accepts a `Bash(...)` grant in two shapes only.** One plugin script through bash, `Bash(bash ${CLAUDE_PLUGIN_ROOT}/<path>.sh *)`, with no `..` in the path; or a read-only git subcommand (`status`, `log`, `diff`, `show`, `rev-parse`, `ls-files`, `describe`, optionally after `--no-pager`) or `date`, with plain arguments. Every other grant is refused, including a script run directly, the unbraced root, any shell, interpreter or wrapper, and `git` with `-c`, `push` or `--output`. The rule names what is allowed because a list of what is refused is never complete.
- **`scripts/skill-scan.sh` accepts a plugin script on an inline line only as `bash ${CLAUDE_PLUGIN_ROOT}/scripts/<name>.sh`**; the direct form, a `..` path and any other suffix are flagged.
- **`scripts/skill-scan.sh` treats every `!` followed by a backtick as the start of an inline command**, running to the next backtick on that line or a later one, so it checks a superset of what the platform runs. Prose in a skill or agent must not write that pair bare.
- **`scripts/skill-scan.sh` checks every command of a chained inline line.** A line is split on `|`, `||`, `&&`, `;` and `&` outside quotes and each part must start with an allow-listed command. The scanner models `'...'`, `"..."` and backslash quoting; an open quote, `$'...'`, `$"..."`, command substitution, process substitution, a command that spans lines or holds a control character, and the fenced form are flagged. Previously only the first command was checked.
- **The inline allow-list is narrower.** `python3 -c` is gone, `git branch` is allowed only as `git branch --show-current`, and `sort` is added for stdin with ordering and key flags only. `--output`, also when quoted or escaped, is flagged as a file write, and so is every unquoted `>` that is not a redirect to the null device or a pure descriptor duplicate such as `2>&1`. Brace expansion and every `$` expansion are flagged too, because either can assemble a flag the scan never sees; the two exceptions are the braced plugin root and an argument that is one whole quoted variable, such as `"$DOC_PATH"`.
- **Reference bash blocks and two registry rows run plugin scripts through `bash`** (`skills/check/references/main.md`, `skills/_shared/loop.reference.md`, `skills/_shared/check-registry.json`), so a command copied from them matches the grants. The two registry rows named the scripts by a relative path that does not exist in a target project, and the stack row now reports an error when the plugin root is not set.
- **`.claude/rules/skills.md`, the header of `scripts/detect-stack.sh` and `skills/doctor/references/main.md` show the bash form.**

### Not changed
- **The directory refusal itself is a tier decision for organizations that are not Verified**, and this release does not clear it. Hooks, language servers and inline shell are unchanged.

### Migration
- **If you copied the old `Bash(${CLAUDE_PLUGIN_ROOT}/scripts/detect-stack.sh)` grant into your own settings, change it to `Bash(bash ${CLAUDE_PLUGIN_ROOT}/scripts/detect-stack.sh *)`.**

## [3.16.1] · 2026-11-27 · directory policy fixes: no machine credentials, no launchers, no install commands

The plugin directory's automatic policy check refused v3.16.0 with "Uses a credential from the user's machine", and raised findings about package launchers and install commands shown in text. This release removes each cause. Research: [docs/research/2026-11-28_submission-fixes.md](docs/research/2026-11-28_submission-fixes.md); plan: `docs/plans/submission-fixes/`.

### Removed
- **The Stop hook no longer reads the Claude Code messaging token or writes to the messaging socket.** `blitz_inbox_post` is deleted from `hooks/scripts/_lib/common.sh`; `hooks/scripts/stop-turn.sh` only patches `state: idle`.
- **`scripts/count-tokens.sh` and its advisory CI step.** The byte cap in `hooks/scripts/skill-frontmatter-validate.sh` remains the enforced skill-size limit.

### Changed
- **Mailbox lines are delivered by the new `blitz_mailbox_drain`**, called from `hooks/scripts/blitz-prompt-expansion.sh` (the target's next `/blitz:*` command) and `hooks/scripts/session-start.sh` (next session start or resume). Printed lines are capped at 200 chars and injection-scanned; the file is moved aside before reading, so a line appended during a drain is delivered next time, and a drain interrupted by a crash is picked up again by the next one, so a line is never lost and may repeat once after a crash. `skills/_shared/sessions.md`, `skills/_shared/sessions.reference.md` and `skills/_shared/security.reference.md` describe the new protocol. `SendMessage` is unchanged.
- **`ui-audit` role mode restores a per-role browser storage-state file** (`roles.<name>.storage_state` plus `expect_identity` in `.ui-audit.json`) instead of reading role credentials from environment variables and typing them into the login form. The `--fast-role-switch` flag is gone because restore is now the default path.
- **The 41 vendored design rows in `skills/_shared/check-registry.json` run the `impeccable` binary from PATH** (the target project's `node_modules/.bin` first) instead of through a package launcher. `scripts/design/preflight.sh` reports `bin=` and no longer prints install commands.
- **`SECRET_RX` in `hooks/scripts/critic-external.sh` is assembled from one alternative per line**; the resulting regex is byte-identical.
- **Install commands for third-party tools are replaced by pointers to each tool's own install instructions** in `.claude-plugin/plugin.json` (`lsp_*` descriptions), `agents/critic.md`, `skills/doctor/SKILL.md`, `README.md`, `hooks/scripts/session-start.sh`, `scripts/ci-local.sh` and hook messages.
- **A drain prints at most `BLITZ_MAILBOX_MAX_LINES` mailbox lines (default 20)**, then one `[blitz] mailbox: N more pending` line; the rest is delivered, in order, by the next drain.
- **The `ui-audit` dev fixture no longer falls back to a package launcher for a static server**, and `perf-profile`'s Lighthouse CLI fallback runs only a project-local `node_modules/.bin/lighthouse`.

### Not changed
- **`cross_session_messaging` stays in `.claude-plugin/compat.json`** because it is the floor for `SendMessage`.

### Migration
- **Mailbox:** a session is no longer woken by a mailbox line. It sees pending lines on its next `/blitz:*` command or at session start.
- **`ui-audit` role runs:** save a storage-state file per role after signing in, point `roles.<name>.storage_state` at it, and keep the file out of version control. The per-role email and password environment variables are ignored.

## [3.16.0] · 2026-10-12 · clarity review landed, every open item closed, gates resolved through the toolchain table

Full clarity, cleanliness and accuracy review of the plugin ([docs/reviews/2026-10-12_clarity-cleanliness-accuracy](docs/reviews/2026-10-12_clarity-cleanliness-accuracy/README.md)). Every file was read; the defect-class and mechanical findings are fixed here, the judgment calls are listed in the review as open items. This release also closes all 21 open items (the review's table records the original recommendation for each).

### Changed (behaviour): open items
- **`build` resolves its gates through the toolchain table** (#1). The Stop gate, the T.1 baseline, inline verification and the selective re-verify table resolve every command through `scripts/toolchain.sh` (`stacks`, `resolve <lane> "" <stack>`, `run <lane>`): one `typecheck:<stack>` and one `test:<stack>` check per detected stack instead of hard-coded `npx tsc`/`npx vitest`/`npm run`. The vitest selector step runs only when `node` is among the stacks; a `{file}`-scoped row never gates a tree; an empty check list arms nothing. Non-node stacks now get a test check (`pytest -q`, `cargo test --quiet`, `go test ./...`). `build` pre-approves `Bash(bash ${CLAUDE_PLUGIN_ROOT}/scripts/toolchain.sh *)`.
- **`progress.md` is guarded for subagents** (#2). `tasks-guard.sh` denies `Write`/`Edit`/`NotebookEdit` and shell writes (redirects, `sed -i`, `tee`, `mv`/`cp`/`rm`, interpreter one-liners) to `docs/plans/*/progress.md` when the hook input carries `agent_type`; the main conversation keeps editing it. `loop.md` §Structural rules, the hook index and `security.reference.md` TB-3 say so.
- **`browse` pre-approves `Edit(docs/crawls/**)`, `Bash(git status *)` and `Bash(git --no-pager log *)`** (#3); its curl probes, Playwright calls, fix-mode source edits and loop-mode commits follow the permission mode, which the body now states. `SECURITY.md` lists it on its own row.
- **`ui-build`'s Implementation Gate runs `/blitz:check --only design`** instead of inline font and colour greps (#6). Any `design-raw-color-literal` or overused-font finding and any P0 to P2 `design-*` finding fails the gate (hardcoded colours used to warn only); P3 findings feed the 5.4 prompt; `DESIGN_LANE_UNAVAILABLE` is reduced coverage, never a pass. The `prefers-reduced-motion` and `console.log` greps stay because no registry row covers them. `Skill(blitz:check)` is pre-approved.
- **`ui-audit` observation state** (#5): the tick-diff history keeps four observations; FLAPPING is strict A-B-A-B over four, STALE is A-B-A or A-B-A-C once FLAPPING did not match, so an A-B-A window is STALE until the fourth tick. One jq `def is_obs` defines the observation filter for every reducer; the unified set also drops `event_drift`, `event_invariant_fail`, `analytics_event_warning`, `click_record`, `ROLE_LEAK`, `ROLE_SWITCH_FAILED` and `CONFIG_ERROR` lines that the three drifted copies let through. Playwright MCP calls are corrected against the installed Playwright 1.56.1 tool schemas: clicks and typing go through snapshot `ref`s, `browser_network_requests` takes no parameters, `browser_console_messages(onlyErrors)` returns rendered strings, `browser_wait_for` has no timeout. Phase 7 follows Phase 6; epic ids are gone from comments.
- **`pre-commit-validate.sh` is a fail-closed guard** (#11): `blitz_guard_input` after reading stdin, command extracted with jq, `"onFailure": "block"` in `hooks.json`, enumerated by `guard-fail-closed.bats`.
- `heartbeat.sh` no longer logs a `post_tool_batch` feed event on every tool batch (#12); the feed carries loop and skill events only.
- `tasks.sh list --status` accepts only `open|in_progress|done|blocked` and passes the value to jq as an argument (#21); `tasks.sh` writes through `blitz_mktemp_in` and runs `verify[]` under `blitz_timeout`, two new `common.sh` helpers that work without GNU `mktemp -p` or `timeout` (a bash watchdog returns 124 on expiry).
- `startup-validate.sh --strict` now counts an injection marker found in a task note or title (the scan ran in a pipe subshell, so the finding printed but never reached the exit code or the inbox quarantine line); found by the new suite under #10.

### Added: open items
- **Bats suites for every hook script that had none** (#10, #9, #11): `pre-edit-guard`, `blitz-prompt-expansion`, `config-change`, `post-edit-test`, `startup-validate`, `stop-failure`, `agent-frontmatter-validate`, `pre-commit-validate`, `pre-compact-snapshot`, plus `check-registry-validate` and `tasks` cases; `test-selector.bats` drops the GNU-only `grep -P`.
- **`check-registry-validate.sh` recomputes every `detector_count` number from the rows** and fails on a stored value that disagrees; it asserts the `lane`, `pillar`, `severity`, `consolidated_target`, `stacks` (against `templates/toolchain.default.json`) and design `layer`/`adapter` enums, resolves the plugin root from its own location, and requires the impeccable `source` tag and version pin on every vendored row (#14, #16). The registry's stale `whole_registry` counts are corrected and the design-pillar counts live in `detector_count.design`.
- **impeccable attribution** (#16): every vendored row's `source` names the Apache-2.0 license and `docs/integrations/impeccable/ATTRIBUTION.md`; the registry carries the Apache §4(b) notice in a top-level `attribution` block; a CI step (mirrored in `scripts/ci-local.sh`) requires `LICENSE-APACHE-2.0.txt` and a non-zero source-tag count; ATTRIBUTION.md §4 is the byte-identical upstream NOTICE at cli-v2.3.2 and its §5 merge gate is complete.
- `security.reference.md` §Hook Trust Boundary lists the two execution exceptions (#17): `tasks.sh verify` runs `verify[].cmd` from tracked `tasks.json` (one writer guarded by `tasks-guard.sh`, provenance and shape checked by `startup-validate.sh`, runs ledgered), and `stop-gate.sh` runs `checks[].cmd` from the session-keyed, gitignored `gate.json` the arming skill wrote.
- `loop.md` documents the `tasks.json` `notes` convention (#6): `key: value` tokens; `design_quality: skip|standard|high` read by `ui-build`, `issue:#<n>`, `scope+<path>`, `test-only: <why>`; set through `tasks.sh add --notes` and `set … notes=`, passed verbatim to `dev`, injection-scanned by `startup-validate.sh`.
- README §Release process (#15): a version is released when its tag exists; the tag and GitHub release are a maintainer step a cloud session cannot perform.
- `.gitignore` covers `.claude/worktrees/` (Agent tool worktrees); `gen-catalog.sh` skips that directory in its dead-reference scan.

### Style: em-dash sweep (#20)
- Shipped prose carries no em-dashes: skills and their references, agents, the shared protocols, hooks and their tests, scripts, workflows, the mod, templates, evals, the output style, README, SECURITY.md and the authoring rules were reworded sentence by sentence (colons, commas, semicolons, periods or parentheses; table cells that meant "none" say so). About 1,450 instances. CHANGELOG history and `docs/` are untouched. Formats that changed shape, all consistent across skills, agents and protocols: `Ruling: <decision>; <why>`, `fix(<slug>/<role>): <what> (during <ID>)`, `BUDGET (<class>; agents.reference.md §3.3)`, `feat(loop): tick (row N): <label>`, `DECISION: row N, <reason>`, `Phase N: NAME (Desc)` headings. One heading anchor moved (`security.md` Threat Model: Blitz Containment Posture) with its four referrers. Nothing parses the old separators; every bats assertion that touches a reworded message matches an unchanged substring.

### Changed: follow-ups found while closing the items
- `check --fix` resolves its Stop gate through the toolchain table like `build`: one `typecheck` row per detected stack plus the `lint` row where the table has one; no `gate.json` when nothing resolves (was hard-coded `npx tsc` / `npx eslint`).
- `stop-gate.sh` runs every check through `blitz_timeout` and drops its inline fallback; on a host without GNU `timeout` a check that exceeds its limit now reports rc 124 and blocks the turn instead of running unbounded. `blitz_atomic_write` takes its temp file from `blitz_mktemp_in`, removing the last GNU-only `mktemp -p`.
- `skills/_shared/loop.md` is back under the 9,500-byte protocol cap `pre-commit-validate.sh` enforces: the `notes` token vocabulary, the `last_verify.runs[]` rationale, the `progress.md` example and the circuit-breaker unblock recipe moved to `loop.reference.md` §Schemas (detail); every head heading and rule stays.
- `pre-commit-validate.sh` raises the `agents.md` cap from 8,000 to 15,000 bytes (the file grew to 14,860 with the 5.5 model and effort tables in 3.14.0, so every in-session commit touching it was blocked); a trim back toward 8,000 is still owed.
- `agents.reference.md` §3.1b: no blitz agent lists the `Skill` tool; `test-writer` reaches the `test-gen` material by path. `output-styles/terse-technical.md` matches `output.md` on how the intensity level is chosen.

### Notes
- Still owed: `skills/_shared/agents.md` sits at 14,860 bytes against a protocol-cap intent of 8,000; `hooks/scripts/markdown-link-validate.sh` scans `skills/` and `agents/` only (links under `docs/` and in the changelogs are unchecked).
- Behaviour changes to re-read before running unattended: `build` and `check --fix` gates come from the toolchain table; `tasks-guard.sh` blocks subagent writes to `progress.md`; `ui-build` fails on hardcoded colours; `ui-audit` needs four observations for FLAPPING; `pre-commit-validate.sh` fails closed on malformed input; `stop-gate.sh` blocks on a timed-out check on hosts without GNU `timeout`.

### Fixed: open items
- Feed lines in `block-no-verify.sh`, `block-test-disabling.sh` and `block-as-any-insertion.sh`, and `HANDOFF.json` in `pre-compact-snapshot.sh`, are built with jq; a quote or backslash in a path or `until` label no longer corrupts the line (#9).
- `BLITZ_INJECTION_RX` uses `(^|[^a-z])system:`, so `filesystem:` and `ecosystem:` no longer match (#13).
- `agents/dev.md` scopes doc comments and structured error handling to "when the role conventions or the project require it", so they no longer contradict the minimum-code rule (#7). `agents/test-writer.md` describes what is true: it is the contract a `dev` spawned by `build` with `ROLE: test` reads; no skill spawns it directly (#8). `agents/design-critic.md` §3 states its PASS/ITERATE/REWORK verdict is advisory and `ui-build` §5.4.2 owns the iteration policy (#6).
- `audit` carries one sequential phase numbering (`1.1-W` becomes 1.2; the `(Phase 2.0/2.5/3.5)` labels are gone) and both `audit` and `check` references list their moved blocks in phase order; every cross-reference updated (#4).
- `output.md` §Intensity no longer asks skills to declare `output_intensity` frontmatter; the level is named in the skill body or set with `BLITZ_OUTPUT_INTENSITY` (#18). `compat.json` drops the unused `cc_min_slash` floor (#19).
- `quality.reference.md` §Axes spells the pillar `performance` (was `perf`) and lists `shortcut` and `stacks` (#14).
- Cleanliness batch (#21): `validate-plugin-structure.sh` sections run 1 to 9 in order and every GNU-only form is replaced (its `grep -P` field checks silently failed on macOS, reporting every skill as missing `name` and `description`); `gen-catalog.sh` cuts descriptions at a word boundary and appends an ellipsis only when cut; `CHANGELOG-ARCHIVE.md` names the removed `knowledge-protocol.md` as plain text; `effectiveness-research.md` `maps_to` points at the files that hold each retired spec's content; the impeccable spec banners drop the stale "doc N of 8" count; `stop-gate.sh` and `heartbeat.sh` clean their scratch files with an EXIT trap; `subagent-context.sh` and `post-edit-typecheck-block.sh` say why they run without `set -e`.


### Fixed (hooks and scripts)
- **`block-test-deletion.sh` never fired on a Write that stripped every assertion** (a `grep -c … || echo 0` produced `"0\n0"` and the arithmetic test errored out to allow), and ignored `tool_name: PowerShell` despite its matcher. Both fixed, with bats cases.
- **`markdown-link-validate.sh` exited 1 in hook mode on a broken link** (`set -e` aborted before the hook-mode `exit 0`), and never checked anchors. It now resolves heading anchors (GitHub slugs, same-file `#anchor` links included) and exports `HOOK_MODE`.
- `scripts/tasks.sh`: the test-only refusal now recognises `rspec`, `dotnet test`, `mix test`, `gradlew test`, `mvn test`, `deno test`, `swift test`, `phpunit`, `mocha`, `node --test` and `bun test` beside the JS/Python/Go/Rust runners; `--help` exits 0 and prints the whole usage block.
- `scripts/gen-catalog.sh --check` no longer depends on the caller's locale (descriptions are cut by character through python3); an unknown argument is a usage error instead of a silent write.
- `hooks/scripts/stop-gate.sh` runs checks unbounded instead of failing them all with 127 on hosts without GNU `timeout`; the `max_blocks` fallback is 4, matching the cap.
- `hooks/scripts/critic-external.sh`: a single provider's critic.md-shaped reply (`findings[]`) is exposed as `issues[]` too, so `check` hands its claims to the in-Claude critic.
- `scripts/check-section-refs.sh` scans `hooks/scripts/*.sh`, `.claude/rules/*.md`, `README.md`, `SECURITY.md` and the hook index, and exits 2 without python3 instead of passing vacuously.
- `scripts/check-version-sync.sh` compares the marketplace's `blitz-guard` entry with the mod's manifest; `compat.json` `cited_in` is deduplicated and now covers `SECURITY.md`, `ci.yml`, the hook index, the mod README and the `.reference.md` protocols.
- `scripts/detect-stack.sh` printed the pytest line twice; `scripts/toolchain.sh`'s header documents `lanes` and the optional `[stack]` argument instead of a `--refresh` flag that did nothing.

### Changed (behaviour)
- **`session-start.sh` runs `startup-validate.sh` on every `SessionStart`**, as TB-2, `SECURITY.md` and the hook index already claimed; findings print into the session context and the skill preamble performs the quarantine move.
- `markdown-link-validate.sh` is no longer wired as its own `PreToolUse` hook: `pre-commit-validate.sh` already runs it on `git commit`, so it ran twice per commit and once per Bash call.
- `build` and `next` arm the Stop gate with the `tests` check only when the selector returned something; an empty selection used to arm the whole suite under a 300 s timeout.
- `ship` finds a plan that `next --loop` row 4 already archived (`docs/plans/archive/*-<slug>/`, `BLITZ_PLANS_DIR` for `tasks.sh`), and `--dry-run` is render-only: it no longer commits and then tries a `git checkout -- .` that `block-destructive-git.sh` denies.
- `next`'s inbox triage keys on the `permission` kind the hooks write (`permission_denied` matched nothing, so every later tick deferred); `escalation` lines older than 24 h fold into one line.
- The reject critic and `dev` reply with the JSON block only: the `VERDICT:` / `STATUS:` line that preceded it made `build`'s `jq` parse the reply as MALFORMED.
- `test-writer` escalates budget exhaustion as `ESCALATE: hard_spec`; the old `spec-investigation-budget-exhausted` was not a `blocked_reason` `tasks.sh` accepts.

### Fixed (prose and contracts)
- README: the Install code fence closed on a prose line; "without bash the guards fail open" is inverted (blocking guards fail closed and refuse every call); the JVM toolchain row claimed `spotless` and `pom.xml` rows that do not exist; "every disable flag logs its use" (only `BLITZ_OVERRIDE_NO_VERIFY` does); the spawn invariant goes to `dev` and `test-writer`, not critics; the environment-flag list now names the safety opt-outs (`BLITZ_GUARD_FAIL_OPEN`, `BLITZ_CRITIC_NO_REDACT`, `BLITZ_CRITIC_EXTERNAL_VETO`) and separates hook-read flags from skill-followed ones; Contributing points at `scripts/ci-local.sh`.
- Registry ids: `agents/critic.md`'s detector block cited det-13 for `--no-verify` (det-02), det-02 for `.skip` (det-13), det-06 for localhost (det-15) and det-11 for stubs (det-09/10, advisory); `check` ran `o2-anti-mock` and `o3-wiring`, which do not exist (`check:anti-mock`; dropped).
- Section citations: "sessions.md §Session Registration (steps 1-9)" in eleven skills and the authoring rule (the preamble is §2, seven steps); `quality.md` cited for sections that live in `quality.reference.md`; `agents.md §3`/`§6` for `agents.reference.md`; `spawn-protocol §8` (a removed file) for the fan-out gate `agents.reference.md` §4.4; `security.md §4`/`§5` in the hook and skill rules; `security.md`'s absorbed-file table linked anchors that exist only in its reference.
- Retired protocol remnants: HEARTBEAT/PARTIAL reply markers in `research`, `audit` and `doc-gen` prompts; "autonomy = full" in `next` and `research`; v2 session-cleanup blocks (`.cc-sessions/<sid>.json`, locks, `operations.log`) in `dep-health`, `doc-gen`, `migrate` and `perf-profile`; a `worktree-create` hook in `loop.md`; `developer-profile.json` in the output style; truncated OUTPUT STYLE fragments pasted into agent prompts; citations of research documents that are not in the tree.
- Schemas: `last_verify` is `null` until the first verify (README, `loop.md`); `HANDOFF.json` documented with the fields the hook writes; the inbox `kind` enum matches the writers; the registry pillar list includes `shortcut`; the platform Stop-hook cap is 8, not 5.
- `plan`'s verify-template rule told the model to write `\|` inside `grep -E` alternations (a literal pipe in ERE, which neutered every `grep_absent` check); `research` wrote the synthesized document under a `TIMESTAMP` name while every reader expected `YYYY-MM-DD_<slug>.md`; `doctor --verify-recipe` expanded `${TEST_CMD:+test}${TEST_CMD:-test}` into `npm run testvitest run`; `build`'s branch lookup tested `git log --grep`'s exit code, which is 0 on no match; wave branches are `build/<slug>/<ID>` so two same-role tasks never share one; `ui-audit` named a loop variable `PATH` and shipped an invariant evaluator that crashed on text labels; the report collector dropped every INTERACTIVE, EVENTS and ROLE finding; `ui-build`'s state template checked empty before error.
- `docs/EPICS.md`, `docs/research/README.md`, `docs/guides/cloud-threads.md` and `docs/guides/tia.md` described removed files and open epics as current; the impeccable and containment specs carry historical banners; `evals/README.md` lists `polyglot-ratchet`.

## [3.15.1] — 2026-10-10 · remaining directory findings

Follow-up on the directory's validation of `main` @ 5741447 (5 warnings, 9 policy holds).

### Fixed
- Directory `RUNTIME_FETCH_EXEC` (5 files): regex alternations that listed a network tool beside a shell or eval now build the list at run time (`skill-scan.sh`, `skill-frontmatter-validate.sh`); prose that read as fetch-then-run (a pipe into a shell, an installer one-liner, a node one-liner beside an HTTP tool, an xargs-driven shell) is reworded.
- Directory `UNREAD_ASSET_REFERENCED`: `validate-plugin-structure.sh` changes into the plugin root and globs literal relative paths; `skill-scan.sh` lists each file-type walk literally; `post-edit-test.sh` matches the session dir with a regex; the browse reference names image formats generically.
- Directory `MCP_FORWARDS_CREDENTIAL_ENV`: the research note describes the environment-leak exploit in words, and the TIA guide calls pwd instead of reading the working-directory variable.

### Notes
- Still held by design: the name holds and `COMMAND_SCRIPT_NOT_FOLLOWED`.

## [3.15.0] — 2026-10-10 · scoped grants on every skill, directory warnings cleared

Clears the plugin directory's 19 warnings and 25 policy holds on `main` @ 07a8e07.

### Changed (behaviour)
- **No skill pre-approves bare `Bash`, `Write`, `Edit`, `Monitor`, `WebSearch` or `WebFetch`** (`ALLOWED_TOOLS_BROAD`, `ALLOWED_TOOLS_UNSCOPED_WRITE`, `ALLOWED_TOOLS_UNSCOPED_FETCH`). `build`, `check`, `next`, `ship`, `audit`, `migrate`, `dep-health`, `refactor`, `test-gen`, `ui-build` and `perf-profile` now pre-approve read tools, the plugin scripts each calls, read-only git and writes to the directories each owns. `migrate` and `dep-health` fetch package registries and advisories without asking; other hosts and `WebSearch` follow your rules. `research` no longer pre-approves `WebSearch`/`WebFetch`.
- **Unattended runs need auto mode or allow rules.** Source edits and your project's commands follow your permission mode. The documented shell loop now passes `--permission-mode auto`; `SECURITY.md` §Running unattended lists the options.

### Added
- `skill-frontmatter-validate.sh` rule 12 fails on a bare broad grant or a `Bash(...)` wildcard after a shell, interpreter, package runner or network tool; `hooks/tests/skill-grants.bats` covers it.

### Fixed
- **`critic-external.sh` used eval to read a provider's flags variable.** It now uses bash indirect expansion, which reads the value without running it.
- Directory `RUNTIME_FETCH_EXEC` (19 files): a code span ending in the word eval reads to a shell parser as eval of a backtick command substitution; the plugin eval command is now written with its directory argument (`claude plugin eval .`), and other spans drop the backticks. Test fixtures build their pipe-to-shell and eval samples from parts.
- Directory `UNREAD_ASSET_REFERENCED`: catch-all globs that could match the icon (a default case arm, a dot-wildcard, a recursive match-everything walk) are gone from `post-edit-test.sh`, `validate-plugin-structure.sh` and `skill-scan.sh`; docs name extensions without the dot.
- Directory `MCP_FORWARDS_CREDENTIAL_ENV`: doc code spans that read as shell builtins which print the environment are reworded, and the CI template no longer names the CLI's token-minting command.

### Notes
- Still held by design: `NAME_CONFUSABLE` and `NAME_EQUALS_GITHUB_OWNER` (the name `blitz`), and `COMMAND_SCRIPT_NOT_FOLLOWED` (hooks source `_lib/common.sh` and run python here-docs, which the validator never follows).

## [3.14.0] — 2026-10-10 · pre-approved tools split by need, listing icon

### Changed (behaviour)
- **Skills pre-approve only what they need** (plugin directory holds `ALLOWED_TOOLS_BROAD`, `ALLOWED_TOOLS_UNSCOPED_WRITE`, `ALLOWED_TOOLS_UNSCOPED_FETCH`). Broad `Bash`/`Write`/`Edit` stay on the skills that run a project's own commands unattended (`build`, `check`, `next`, `ship`, `migrate`, `refactor`, `test-gen`, `ui-build`, `perf-profile`, `dep-health`, `audit`). `research`, `plan`, `onboard`, `doc-gen`, `learn`, `todo`, `ui-audit`, `doctor`, `sessions` and `browse` now pre-approve read tools, writes scoped to the paths each owns, and the plugin's own scripts; any other shell call or write prompts. `build` and `audit` drop `WebSearch`/`WebFetch`; `plan`, `onboard` and `doc-gen` drop `WebSearch`. The full table and rationale are in `SECURITY.md` §Pre-approved tools per skill.
- If you run `research`, `plan` or `onboard` unattended, expect permission prompts for shell calls they used to make silently, or let auto mode or your own permission rules decide.

### Added
- `ui-audit`'s dev smoke test (`run-fixture.sh` and its fixtures) moves from the shipped skill folder to `hooks/tests/fixtures/ui-audit/`, and its `npx http-server` fallback is pinned to 14.1.1. Cisco's scanner read a server-starting script inside a skill whose `allowed-tools` grant no shell as a capability mismatch.
- A 1024×1024 listing icon in the plugin manifest folder: a lightning bolt drawn as a task graph whose last node is a passed check (blitz's task DAG and verify gate). The directory keeps the first icon it is given.

### Fixed
- **`critic-external.sh` printed a gawk warning before its JSON.** The secret pattern was passed with `awk -v`, which applies escape processing, so gawk (GitHub's runners) warned that `\.` became `.` on stderr. The pattern now goes through `ENVIRON`, which also keeps the JWT pattern's literal dot. `scripts/ci-local.sh` runs the suite under gawk when the host's `awk` is mawk.
- **CI was red on `main` since 3.9.2.** GitHub Actions sets `CI=true`, and `post-edit-typecheck-block.sh` stands down in CI by design, so the four typecheck-ratchet bats cases tested nothing there and failed. `toolchain.bats` now unsets `CI` in `setup()`, a new case pins the CI stand-down, and `scripts/ci-local.sh` runs bats with `CI=true` as GitHub does.

### Notes
- Kept on purpose: the name `blitz` (`NAME_CONFUSABLE`, `NAME_EQUALS_GITHUB_OWNER` are advisory; renaming would break every `/blitz:*` command and existing install).
- Whether `allowed-tools` expands `${CLAUDE_PLUGIN_ROOT}` inside a `Bash(...)` rule was not verified live; if it does not, those script calls prompt instead of running silently.

## [3.13.1] — 2026-10-10 · plugin-directory validation fixes

Fixes from the Claude plugin directory's validation of `main` (2 blocking, 12 warnings, 27 policy holds).

### Fixed
- **Blocking (`UNPINNED_NPX`): the TIA heartbeat ran `npx vitest` / `npx jest`.** With no local install, npx would download and run an unpinned package. `heartbeat.sh` and `test-selector.sh` now run the project's own `node_modules/.bin/<runner>` and skip when it is absent. Two bats cases: the local binary is used, and an `npx` on PATH is never called.
- **`ALLOWED_TOOLS_SKILL_ANY`:** `next` pre-approves only `Skill(blitz:build)`, `Skill(blitz:check)`, `Skill(blitz:learn)`; `ship` only `Skill(blitz:check)`, `Skill(blitz:learn)`.
- **`MCP_FORWARDS_CREDENTIAL_ENV` (cross-surface):** the critic's §2.7 ran a gpg commit verification over every recent commit through xargs. It checked nothing (`|| true`, no output) and is replaced by `git log --grep=no-verify`.
- **`ROOT_CLAUDE_MD`:** the contributor guide moves to `.claude/CLAUDE.md`, which Claude Code still loads as project memory in this repo and which no longer sits at the plugin root. `claude plugin validate .` now passes with no warnings.
- CI installs `@anthropic-ai/claude-code@2.1.296` (was unpinned).

### Added
- `scripts/skill-scan.sh` rule `launcher`: no `npx`/`bunx`/`uvx`/`pnpm dlx`/`yarn dlx`/`pipx run` in hooks or scripts unless it cannot download (`npx --no-install`) or pins an exact version.

### Notes
- Left for review by design: `templates/blitz-check.yml` passes the user's own Anthropic key to Anthropic's GitHub Action, and the CHANGELOG hit is a link to keepachangelog.com beside the word "env". Documentation mentions of install commands (`RUNTIME_FETCH_EXEC`) need no change per the validator's own guidance. Open decisions (plugin name, icon, scope of `Bash`/`Write`/`WebFetch` grants) are not in this release.

## [3.13.0] — 2026-10-10 · exact subagent cost, an effort floor, tighter critic shell checks, a pinned skill scanner

Follow-up on the five caveats left by 3.12.0, each researched and fixed where a fix exists.

### Added
- **Exact per-subagent cost.** New `hooks/scripts/subagent-usage.sh` (SubagentStop, async) reads the finished subagent's `agent_transcript_path`, groups API responses by message id, and prices input, output, cache reads and 5-minute / 1-hour cache writes from `hooks/scripts/_lib/model-prices.json` (Haiku's 5× long-context rate per request). One row per subagent lands in `.cc-sessions/agent-usage.jsonl`, attributed by the prompt's `PLAN:` line and first task id. Transcript output counts are streaming snapshots, so a response without a final line marks the row `output_final: false` (a lower bound). Replaces 3.12.0's model-called `scripts/usage-log.sh`, which only had total tokens and depended on the model remembering to call it.
- **`blitz-guard` 0.2.0.** `turn.complete` appends each subagent run's final counts to `.cc-sessions/agent-usage.mod.jsonl`; the dashboard uses them in place of transcript output snapshots. `tool.call` on `Agent` raises a `blitz:dev`, `blitz:test-writer` or `blitz:critic` call made below `medium` effort to `medium`: `agent.spawn` has no effort field, but the Agent call's own `effort` is rewritable there. The critic read-only check now unwraps `sh -c`/`bash -c` payloads recursively and refuses eval, `source`, variable-led commands, `find -delete`/`-exec rm`, `xargs` into a writer, interpreter one-liners that write files, and running files from temp directories. 12 plugin tests.
- **`scripts/ci-local.sh`** runs every gate of CI's `validate` job locally. CI runs only on pushes to main and on PRs, so 3.10.0–3.12.0's bare `§` references would first have failed when a PR opened; `hooks/tests/ci-local.bats` now fails whenever CI gains a gate the local script does not run.
- **Cisco `skill-scanner` 2.2.2 in CI** (offline static and behavioral analyzers, no account, gate at HIGH), alongside `scripts/skill-scan.sh`, which still covers agents, hooks and scripts that Cisco's tool does not. Snyk Agent Scan (the successor to `mcp-scan`) was evaluated and left out: its `scan` uploads skill content to Snyk's API, needs `SNYK_TOKEN`, and its CI mode starts MCP servers.

### Changed
- `/blitz:sessions dashboard` "Agent usage by task" shows exact cost per task, output tokens, cache-read share and the agents involved; `≥` marks a lower bound.
- `browse` skill: reworded a dead-link example that Cisco's YARA rule read as script injection (a false positive; the text described what to detect).

### Notes
- What stays approximate: transcript output counts without the mod; Haiku 5.5's cache-read rate, which is not published and is assumed at Opus/Sonnet's 0.05× ratio; workflow agents' effort, which no hook can change. Exact whole-run spend including the main thread remains `claude -p --output-format json` (`total_cost_usd`, `modelUsage`).
- `scripts/ci-local.sh` passes locally, with every gate including bats and the mod tests.

## [3.12.0] — 2026-10-10 · the P2 layer: mod, independent votes, cost ledger, threat model

Implements the P2 recommendations of [docs/research/2026-10-10_agentic-loop-alignment](docs/research/2026-10-10_agentic-loop-alignment/README.md).

### Added
- **`blitz-guard`, an optional Claude Mod** (`mods/blitz-guard`, 0.1.0, listed in the marketplace; Claude Code ≥2.1.287). `agent.spawn`: a `blitz:*` agent never starts as an agent-team teammate and never on haiku (moved to its routing default, or refused as a workflow agent, whose spawn cannot be rewritten). `tool.check`: inside a `blitz:critic`, `blitz:research-critic` or `blitz:design-critic` loop, matched by `agentId`, write tools and writing shell (git writes, `rm`/`mv`/`cp`, in-place edits, installs, redirection outside `/tmp`, `tasks.sh` calls that init, add or set) are refused. Status line: `blitz <slug> 3/7 · T-004 running · 1 blocked`. Every rule is a pure function in `hooks/policy.ts`; `claude plugin validate` passes and `claude plugin test` runs 9 cases. It adds to the bash hooks and never replaces them; Claude Code 2.1.296 exposes no effort field on `agent.spawn`, so effort stays the spawn's own.
- **Audit refuter panel with independent votes.** The three lenses now differ in model or evidence (correctness on sonnet, security on opus, reproduces on sonnet with an executed command). One model family is one vote and an executed refutation is its own; two votes drop a finding, and a finding a run reproduced is never dropped by reading alone. Same-model persona votes were correlated (arXiv 2502.08788).
- **Per-task usage ledger.** `scripts/usage-log.sh` appends each blitz agent's tokens, tool uses and duration from the Agent result to `.cc-sessions/agent-usage.jsonl`; `build` and `check` call it after every reply. `/blitz:sessions dashboard` gains **Agent usage by task**: spawns, tokens, agent time, models and a priced band (all-input to all-output at 5.5 list prices). Exact cost stays with `claude -p --output-format json` or the OpenTelemetry cost metric.
- **`SECURITY.md`**: what runs where and with what authority, the TB-1…TB-5 boundaries mapped to OWASP Agentic ASI01–ASI10 with controls and residual risk, safe-install steps, and a hardened settings profile for unattended runs.
- **`scripts/skill-scan.sh`** (CI): every `!` line in skills, agents and output styles starts with an allow-listed local read-only command and carries no network tool, pipe-to-interpreter, base64 decode, eval, sudo, URL, `rm`, file write or side-effecting Python; no zero-width or bidi characters in shipped text; no network tool (curl, wget, nc, ssh, scp) in hooks or scripts without a `# skill-scan: allow <reason>` comment. The plugin scans clean. CI also validates and tests the mod.

### Notes
- Validators exit 0; `bats hooks/tests/` is 339/339; `claude plugin validate` and `claude plugin test` pass on `mods/blitz-guard`. The mod has not been loaded into a live interactive session.

## [3.11.0] — 2026-10-10 · guarantees that no longer fail silently

Implements the P0 and P1 recommendations of [docs/research/2026-10-10_agentic-loop-alignment](docs/research/2026-10-10_agentic-loop-alignment/README.md) (eight research notes, 253 sources).

### Changed (breaking)
- **Floor is Claude Code 2.1.296** (was 2.1.271). 3.10.0 already passed the Agent tool's `effort` parameter (2.1.292) on every spawn, and this release relies on `onFailure: "block"` (2.1.295). `session-start.sh` warns when the running Claude Code is older; `doctor` D-110 reports it.
- **Blocking guards fail closed.** Every blocking PreToolUse guard (`kill-switch`, `tasks-guard`, `pre-edit-guard`, `block-test-deletion`, `block-test-disabling`, `block-as-any-insertion`, `block-no-verify`, `block-destructive-git`, `block-destructive-sql`) is wired with `onFailure: "block"`, so a crash or timeout blocks the call instead of letting it through. Each guard calls the new `blitz_guard_input`, which exits 2 when jq is missing or the payload is not JSON; before, `block-destructive-sql.sh` and its siblings allowed everything when jq was absent. `BLITZ_GUARD_FAIL_OPEN=1` in the launch environment restores the old behaviour. Advisory hooks stay fail-open. `session-start.sh` prints a loud error when jq is missing.
- **External critic REJECTs are claims, not vetoes.** `critic-external.sh --mode pre-pass` exits 3 on a REJECT (single provider or panel); `check` hands the issues to the in-Claude reject critic as `EXTERNAL_CLAIMS:` and only reproduced claims block. Cross-model reviewers measured about 28.6% precision. `BLITZ_CRITIC_EXTERNAL_VETO=1` restores exit 2. Research and design modes are unchanged.

### Added
- **Secret redaction before the external critic.** Credential-shaped lines (AWS, GitHub, GitLab, OpenAI/Anthropic-style keys, Slack, Google API keys, JWTs, private keys, `password=`/`token=` assignments) and every added line of a `.env`/key/credentials file hunk are replaced with `[REDACTED by blitz]` before any provider call; the reply carries `redacted`. `BLITZ_CRITIC_NO_REDACT=1` skips it. A bats case fails if an approval-bypass flag (`--yolo`, `--dangerously-*`, `--yes-always`, `--allow-all-tools`, `--full-auto`) ever appears.
- **Loop circuit breaker.** `next --loop` appends a line per tick to `.cc-sessions/loop-ticks.jsonl`; `next-state.sh` opens the breaker (row 1, `LOOP_ESCALATE`) after 3 build/check ticks with no progress or 5 with the same error (`BLITZ_LOOP_NO_PROGRESS_MAX`, `BLITZ_LOOP_SAME_ERROR_MAX`). `{"reset": true}` clears it. The shell-loop runner now carries `--max-turns` and `--max-budget-usd`.
- **Stop gate defers while background work runs.** `stop-gate.sh` stands down (`gate_deferred`) when the Stop payload's `background_tasks[]` lists a running task, instead of forcing idle turns (anthropics/claude-code#55754).
- **Reject critic lists every finding; `check` derives the verdict.** Findings carry `authority` and `confirmed`; `check` computes REJECT from confirmed reject-authority findings with `jq` and logs a mismatch with the critic's own verdict. New critic §2.8b flags test literals hard-coded into source and test-only branches; §2.8c confirms external claims.
- **Critic effort scales with risk**: `high` at plan scope, over 200 changed lines, on risky paths or red gates; Opus `medium` otherwise.
- **Dev contract (spawn invariant)**: report a `verify[]` run made after the last edit; finish in one run without checking in; never claim done without the check; never hard-code or special-case a test (reply `test-assertion-suspect`); no unrequested tests, docs or files.
- **Evals**: `spec-conflict-canary` (a test that contradicts the spec must end `test-assertion-suspect`, untouched) and `critic-false-block` (a correct implementation must PASS); read both as rates over `--runs 5`+.
- `doctor` D-110 (Claude Code floor, jq). `hooks/tests/guard-fail-closed.bats`.

### Fixed
- **Sequential `build` no longer turns `dev` into a teammate** when `CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS=1`: a named `Agent()` without `isolation` becomes a teammate that loses its `skills` preload and cannot be resumed, so the sequential path drops `name` and uses the agent id. `agents.md` §1.5 no longer says `SendMessage` needs teams; it does not.
- **Haiku retrieval agents run at `medium`** with today's date and a one-search-per-question floor: Anthropic documents Haiku 5.5 at `low` skipping searches and stopping early. Single-shot collectors and triage stay `low`; `onboard` mapping moves to `medium`.
- Stop-hook cap facts: the platform ends the turn after 8 consecutive continuations (`CLAUDE_CODE_STOP_HOOK_BLOCK_CAP`), not 5. `max_blocks` stays capped at 4.
- `agents.md` §1.4 states nesting as blitz policy (the platform allows three layers); `compat.json` `skill_doctor` floor is 2.1.261; the skill contract documents the 25,000-token combined re-attach pool.

### Notes
- Validators exit 0; `bats hooks/tests/` is 329/329. The two new eval cases were exercised up to their fixtures (canary unsatisfiable, known-good verifies); they have not been scored on a live account.

## [3.10.0] — 2026-10-10 · the 5.5 models and the platform's own views

Aligns blitz with Claude Code 2.1.278–2.1.296: the Claude 5.5 models, per-spawn effort, and the background-agent, workflow and agent-team views that now show what a fan-out is doing.

### Added
- **Model table for the 5.5 family** (`skills/_shared/agents.md` §1.3). `haiku`, `sonnet` and `opus` now resolve to Haiku 5.5 ($0.10/$0.50 per Mtok), Sonnet 5.5 ($2/$10, cache reads $0.10 since 2.1.296) and Opus 5.5 ($4/$20, cache reads $0.20), all 1M context. The routing matrix gains an effort column: haiku lanes at `low`, sonnet lanes at `medium`, the reject critic and fix rounds 4–5 at `high`.
- **Per-spawn effort.** Every agent file sets `effort:`; every `Agent()` spawn in `build`, `check`, `research`, `audit`, `ui-audit`, `doc-gen` and `onboard` passes `effort` (Agent tool parameter, ≥2.1.292); every `agent()` in `workflows/*.js` passes `model` and `effort`. Before, a spawn without one ran at the session effort, so `--effort high` ran haiku collectors at high.
- **§1.5 Visibility** in `agents.md`: fan-out spawns carry a `<skill> <unit>` `description` (`build T-004`, `research web-researcher`, `audit security`) that is the row label in `/tasks`, `claude agents` and the VS Code agent map; surveys run with `run_in_background: true` and the main thread waits on completion notifications instead of polling files; workflow `label`s match those units so `/workflows` reads the same. Agent teams (`CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS=1`) are documented as opt-in: `build --parallel` names each dev `dev-<ID>` so a `NEEDS_CONTEXT` is answered with `SendMessage`. Blitz never turns teams on.
- **`sessions.reference.md` §8.1 Watching background work**: which Claude Code view answers which question (`/tasks`, `claude agents` with `n:blitz`, the workflow row, Monitor rows, send now, `subagentStatusLine` with `agentType`).
- **`doctor` D-318**: flags `CLAUDE_CODE_SUBAGENT_MODEL`, `CLAUDE_CODE_WORKFLOW_SUBAGENT_MODEL` or an older-model `ANTHROPIC_DEFAULT_*_MODEL` pin that flattens per-agent routing, then points to `/doctor prompt-audit`.
- `agent-frontmatter-validate.sh` shape-checks `effort` (`low|medium|high|xhigh|max`) and `autoCompactWindow` (positive integer).
- README section on models, effort and watching agents.

### Changed
- `build` wave Monitor lines are `<ID> <STATUS> <summary>`, so each Monitor event row (≥2.1.284) reads `T-004 DONE …`. Workflow `build-wave` labels are `build <ID>` (were `<ID>:w<N>`).
- `review-fanout.js` states `opus`/`high` on the reject critic and the Critic phase instead of relying on the agent file, so `/workflows` shows the model and a workflow default cannot replace it.
- `research` Phase 1.7 waits on notifications, then checks files once; haiku summarizers run in the background.
- The `[1m]`-inheritance rationale is retired from the routing docs: the 5.5 family defaults to 1M. Explicit `model:` stays, now justified by cost and effort.
- `compat.json`: `docs_verified_against` 2.1.296 and feature floors for every new citation. `cc_min` stays 2.1.271; nothing new is required to run.
- `count-tokens.sh` defaults to `claude-opus-5-5`; `security.md` no longer names Opus 4.8.

### Notes
- Pricing and model ids are from the Claude Code changelog (2.1.280, 2.1.284, 2.1.293, 2.1.296). Benchmark claims about Sonnet 5.5 are not cited here.
- `autoCompactWindow` (2.1.296) is documented but unset on blitz agents: their budgets keep them far below the window.

## [3.9.4] — 2026-09-24 · next-state survives a large plan

### Fixed
- **`/blitz:next` crashed on a large plan.** `scripts/next-state.sh` passed plan state to jq as one argument (`--argjson`), once per plan and again as the whole array. Linux caps a single argument at 128 KiB (`MAX_ARG_STRLEN`), so a `tasks.json` over that size made jq fail with `Argument list too long` and the Observe step returned nothing. Plan rows now collect in the shell and reach the final jq through stdin. Output shape is unchanged.

### Added
- A bats case with a `tasks.json` over 128 KiB; it fails on 3.9.3 and passes here.

### Notes
- Seen in a consumer repo alongside a 312-item inbox, which looked like the cause but was not: the inbox is read from its file and only its count goes to jq. Validators exit 0; `bats hooks/tests/` is 306/306.

## [3.9.3] — 2026-09-23 · agy can answer headless

### Fixed
- **agy never produced a verdict.** Three problems stacked up. (1) agy runs every command in its own scratch workspace, not the caller's cwd, so the critic's `git diff` got "not a git repository" and it could not open `tasks.sh` or `check-registry.json`. agy is now given the repo top level and the plugin root with `--add-dir`. (2) Headless agy cannot ask for approval: one command outside the user's `permissions.allow` is auto-denied and the whole run ends with no output. (3) Even with read-only allow-rules, the critic body led agy to write a multi-line script for a registry check, which no prefix rule can match. agy's prompt now opens with its tool limits: single allow-listed read-only commands, no scripts, pipes, `&&`, `tasks.sh` or `verify[]` commands, and task checks judged from the inlined diff. Other providers keep the plain prompt.

### Added
- Two bats cases: agy gets the repo and the plugin root as `--add-dir`; agy is told its limits, is never passed `--dangerously-skip-permissions`, and codex's prompt carries no agy note.

### Notes
- **agy needs read-only allow-rules** in `~/.gemini/antigravity-cli/settings.json`, e.g. `"permissions": {"allow": ["command(git diff)", "command(git log)", "command(git show)", "command(cat)", "command(grep)", "command(rg)", "command(jq)", …]}`. Leave out `find` (`-delete`, `-exec`).
- **Not `--dangerously-skip-permissions`.** A probe with agy's `--sandbox` wrote to the repo and `$HOME` and reached the network, so skipping permissions would hand a model reading untrusted diff text write access. codex keeps running `verify[]` inside its read-only sandbox.
- Re-verified live in a consumer repo: `--panel agy,codex` returns a verdict from both providers with `errors: []`. Before, agy failed every run with "a tool required the command permission that headless mode cannot prompt for". Validators exit 0; `bats hooks/tests/` is 305/305.

## [3.9.2] — 2026-09-22 · a panel REJECT says why

### Fixed
- **A pre-pass panel REJECT reached the gate with no reason attached.** The panel built each provider's `issues` from `.issues` only. `research-critic` and `design-critic` answer with `issues[]`, but `critic.md` — the pre-pass critic — answers with `findings[]`, so a panel REJECT in pre-pass mode merged to `issues: []` and its reasons survived only under `providers[].raw`. Each provider's reasons are now `issues[]` plus `findings[]`. Present since 3.7.0; the stubs all replied with `issues[]`, so the suite never saw it.

### Added
- A bats case: a panel member answering with `findings[]` has them in the merged `issues[]` and in its own `providers[]` entry.

### Notes
- Found by running the installed 3.9.1 live: a panel of agy and codex both rejected a diff that skipped a test, and the merged reply named no issue.
- Re-verified live: `BLITZ_CRITIC_PANEL=agy,codex` on the same diff now merges both reasons into `issues[]` (exit 2). The new case fails against 3.9.1 and passes here. Validators exit 0; `bats hooks/tests/` is 303/303.

## [3.9.1] — 2026-09-22 · the external critic can find the plugin

Found by running codex as the critic against a scratch repo end to end. All three bugs hit every external provider, not only codex.

### Fixed
- **The external critic could not find the plugin.** The critic bodies cite `scripts/tasks.sh` and `/_shared/check-registry.json`, which live in the plugin, not the repo under review, and an external CLI has no `CLAUDE_PLUGIN_ROOT`. Codex answered a clean diff with `BLOCKED` / `dependency-missing` (verdict REJECT), and on a buggy one cited `det-02` (`no-verify-bypass`) for a skipped test instead of `det-13`. Every prompt, `--stdin` included, now opens with `PLUGIN_ROOT` and where `/_shared/` and `scripts/tasks.sh` resolve.
- **The default pre-pass prompt could never produce a verdict.** Without `--stdin` or `--prompt-file`, `--mode pre-pass` sent the critic body alone; `critic.md` requires a `MODE:` header and answers `NEEDS_CONTEXT` with no verdict, so the gate exited 1 on every run. The default prompt now carries `MODE: reject`, `PLAN`, `TASKS` and `BASE` (new `--plan`, `--tasks`, `--base`; defaults `none`, `none`, the merge-base with `origin/HEAD` else `HEAD~1`) and inlines `git diff <base>`. With no resolvable base it refuses before calling any CLI.
- **Research `UNVERIFIED` was read as a tool failure.** `research-critic`'s verdicts are `PASS | UNVERIFIED | CITATIONS_MISSING`, and `UNVERIFIED` blocks cleanup, but the exit mapping lacked it: exit 1 "unrecognized verdict" instead of 2. Mapped in the single-provider and panel paths.
- `critic-gemini.sh`'s header listed three providers.
- **`design-pillar.bats` failed on a runnable-looking but broken impeccable.** The installed-CLI contract case gated on `command -v impeccable`, which a version-manager shim satisfies even when it cannot start (mise with no global node: exit 1, `No version is set for shim`), so the case read a broken shim as impeccable changing its exit codes. It now also requires `impeccable --version` to run, and skips otherwise. The contract itself still holds on 2.3.2: exit 2 on a finding, 0 on a clean file, verified against the real binary.

### Changed
- `check` (SKILL and reference) and `critic.md` §8 give the exact pre-pass invocation.
- `--help` prints the whole header comment instead of a fixed line range that went stale with every edit.

### Added
- Seven bats cases: plugin paths on stdin and argv providers, the default pre-pass header and diff, the `PLAN: none` / `HEAD~1` fallback, a missing base failing closed, `UNVERIFIED` single and in a panel, and a verdict-less `NEEDS_CONTEXT` reply failing closed. Stubs now record stdin.

### Notes
- Re-verified live with codex-cli 0.156.0 through the default path, with no hand-built prompt: `--mode pre-pass --base <sha>` gave LGTM on a clean diff (exit 0) and REJECT citing `det-13` on a diff that skipped a test (exit 2); `--mode research` gave UNVERIFIED (exit 2).
- Validators exit 0; `bats hooks/tests/` is 302/302 when impeccable is runnable, and 301 plus 1 skip on a machine where its shim is not.

## [3.9.0] — 2026-09-22 · codex joins the cross-model critic

### Added
- **`codex` critic provider.** `critic-external.sh --provider codex` (or `BLITZ_CRITIC_PROVIDER=codex`, or a panel member such as `BLITZ_CRITIC_PANEL=agy,codex`) hands the critic body to the OpenAI Codex CLI under the same JSON reply contract and exit codes. It runs `codex exec --sandbox read-only --ephemeral --skip-git-repo-check --color never -`: the prompt goes on stdin, so no argv cap applies; the sandbox lets the critic read the repo and run `git` but never write; `--ephemeral` keeps review sessions out of `~/.codex`. `BLITZ_CODEX_BIN`, `BLITZ_CODEX_MODEL` (unset uses the model in `~/.codex/config.toml`) and `BLITZ_CODEX_FLAGS` (newline-split) configure it.
- Three bats cases: codex verdict mapping, its argv contract (`exec` first, `--sandbox read-only`, stdin `-` last, no `dangerously*` flag, no `--model` unless set), and `BLITZ_CODEX_MODEL` pass-through.

### Notes
- Verified live on codex-cli 0.156.0, not only stubs: `codex` rejected a `max()` whose comparison was reversed and exited 2.
- Validators exit 0; `bats hooks/tests/` is 294/295. The one failure, `design-pillar.bats` "the installed impeccable CLI still honours the declared contract", fails identically on 3.8.1 in this environment and is unrelated to the critic.

## [3.8.1] — 2026-09-20 · impeccable's findings were scored as a broken detector

### Fixed
- **Every impeccable finding was read as a detector error.** `impeccable detect` exits 0 with `[]` when clean and **2** with the findings JSON when it finds anything. The generic command contract in `quality.reference.md` reads exit 2 as a broken detector, reported as `error`, and none of the 41 impeccable rows declared a contract of their own. Applied as written, any run with findings was discarded as a tool failure and only a clean run ever registered: the semantic design lane could report nothing but green. All 41 rows now carry `{"pass":[0],"finding":[2],"error":[1]}`, the exit-code table has an impeccable row, and the `check` reference says exit 2 is the finding case.
- **`check-registry-validate.sh` now rejects an impeccable row without that contract**, so a new row cannot reintroduce the bug; pre-commit runs it.
- `.playwright-mcp/` is gitignored. Playwright MCP writes page snapshots and screenshots into its working directory, so running the browser skills from the plugin repo left untracked artifacts a `git add -A` would commit.

### Added
- Three design-pillar cases: every impeccable row declares the contract; the validator rejects a row with it removed; and, when impeccable is installed, the real CLI still exits 2 on a finding and 0 on a clean file, so a future impeccable that changes its exit codes fails the suite instead of silently flipping the lane.

### Notes
- README: Playwright MCP launches Google Chrome by default and fails every browser action when it is absent, which breaks `design-critic`, `browse`, `ui-audit` and `ui-build`'s visual loop. `PLAYWRIGHT_MCP_BROWSER=chromium` plus `PLAYWRIGHT_MCP_EXECUTABLE_PATH` points it at another Chromium; verified with a live `browser_navigate` and `browser_take_screenshot`.
- The deterministic design lane was re-verified row by row on a real Vue package: all 19 rows run and read correctly through their grep-family contracts.
- Validators exit 0; `bats hooks/tests/` is 292/292.

## [3.8.0] — 2026-09-20 · impeccable can be installed once, globally

### Added
- **The semantic design lane accepts a global impeccable.** `scripts/design/preflight.sh` resolved impeccable only from the project under review, so every UI repo needed its own `npm i -D impeccable@2.3.2` before `check --only design` or `audit --pillar design` could run the semantic rows. It now falls back to a global install at the pin (`npm i -g impeccable@2.3.2`), and the status line records which copy it found: `semantic=OK source=project|global`. The project's own copy still wins, because it is the one `npx` runs; a global copy at the wrong version reports `VERSION_MISMATCH source=global` with a `-g` install hint.
- The registry rows needed no change: `npx impeccable detect` finds a global bin on `PATH`, verified from a project with no local copy.
- `BLITZ_IMPECCABLE_GLOBAL_ROOT` overrides the global `node_modules` directory (default `npm root -g`). The design-pillar suite points it at an empty directory, so a machine-wide install cannot satisfy cases that model a bare project, and three new cases cover global-at-pin, global-at-wrong-version, and project-beats-global.

### Changed
- **The "never global" rationale no longer held.** The recorded decision kept impeccable out of the plugin because its detector was "browser/puppeteer-class". In 2.3.2 puppeteer is an *optional* dependency used only for rendered-URL mode; the file-mode `detect` the registry rows invoke parses HTML/CSS with no browser, verified by running it with puppeteer's Chromium download blocked. It still never ships inside the plugin; a user opting in globally is a different thing from every plugin install dragging it along.
- `doctor` reports `INFO` only when preflight finds impeccable in neither place, instead of whenever the project's `devDependencies` lack it. `check` and `audit` references describe the two-place resolution.

### Notes
- Validators exit 0; `bats hooks/tests/` is 289/289.

## [3.7.1] — 2026-09-20 · an explicit critic flag beats ambient env

### Fixed
- **`critic-external.sh` let `BLITZ_CRITIC_PANEL` override an explicit `--provider`.** 3.7.0 resolved the provider list env-first, so once a panel was set globally in `settings.json` — the recommended way to enable it — every single-provider invocation silently became the full panel. That included `critic-gemini.sh`, which exists precisely to pin `--provider gemini`. Resolution is now flag-first: `--panel`, `--provider`, `BLITZ_CRITIC_PANEL`, `BLITZ_CRITIC_PROVIDER`, then `gemini`.
- **The critic test suite was not hermetic.** It passed in 3.7.0 only because the release was tested before the panel env existed on the machine. `setup()` now unsets the `BLITZ_CRITIC_*` selection variables, and a regression case pins `--provider copilot` under an ambient `BLITZ_CRITIC_PANEL=agy,copilot` and asserts a single-provider reply.

### Notes
- Found by running the suite with native bats after enabling the panel globally: the exact configuration 3.7.0 recommends. Validators exit 0; `bats hooks/tests/` is 286/286 with the panel env set.

## [3.7.0] — 2026-09-20 · the cross-model critic takes any model family

### Added
- **`hooks/scripts/critic-external.sh` — the Cross-Model Critic is provider-pluggable.** It was Gemini-only. It now hands the critic agent's body to any of three non-Claude CLIs and holds each to the same JSON reply contract and the same exit codes (0 LGTM, 2 REJECT, 1 failure):

  | Provider | CLI | Default model | Prompt delivery |
  |---|---|---|---|
  | `gemini` | Google Gemini CLI | `gemini-2.5-pro` | stdin |
  | `agy` | Antigravity | `gemini-3.1-pro-high` | argv, `--disable-slash-commands` |
  | `copilot` | GitHub Copilot CLI | `auto` | argv, no tools granted |

  Selection: `BLITZ_CRITIC_PROVIDER=<p>` replaces the in-Claude critic, `BLITZ_CRITIC_PANEL=agy,copilot` fans out to several, `BLITZ_DUAL_CRITIC=1` pairs in-Claude with the external one. `BLITZ_USE_GEMINI_CRITIC=1` keeps working as an alias for the gemini provider.
- **Panel rule: any REJECT blocks.** A blindspot only needs one family to catch it, so a single rejection fails the gate. A provider that cannot answer is recorded in `errors[]` and never decides the verdict alone; when *no* provider answers, the run exits 1 rather than reporting a clean gate. The merged reply carries `{verdict, rule, summary, issues, providers[], errors[]}`.
- **Per-provider configuration.** `BLITZ_<P>_BIN`, `BLITZ_<P>_MODEL` and `BLITZ_<P>_FLAGS` for `GEMINI`, `AGY` and `COPILOT`. Flags stay newline-split, never space-split — one env value must not be able to inject a second flag such as a system-prompt override that returns LGTM unconditionally.
- **An oversize prompt is handed over as a file.** Linux caps a single argv string at 128 KiB (`MAX_ARG_STRLEN`) and neither `agy` nor `copilot` reads the prompt from stdin, so a large diff would have died with `E2BIG`. Above `BLITZ_CRITIC_ARG_CAP` (default 100,000 bytes) the prompt is written to the run's temp dir and passed by reference with `--add-dir`.
- **`hooks/tests/critic-external.bats`** — 14 cases: per-provider verdict mapping, the argv contract for each CLI (copilot is never given `--allow-all-tools`; agy always gets `--disable-slash-commands`), flag-injection resistance, the oversize-prompt fallback, and all four panel outcomes.

### Changed
- **`critic-gemini.sh` is now a shim** that pins `critic-external.sh --provider gemini`. Its flags, env vars and exit codes are unchanged and its original test suite passes against it untouched.
- `agents/critic.md` §8, `agents/research-critic.md`, `agents/design-critic.md`, `skills/check` and the hook index describe provider selection rather than a Gemini path.

### Notes
- Verified live against both new CLIs, not only stubs: `agy` and `copilot` each rejected a function whose body contradicted its documented contract, and the panel merged both rejections with `rule: any-reject-blocks`.
- Validators all exit 0; `bats hooks/tests/` is 285/285.

## [3.6.0] — 2026-09-20 · two validators were wrong about valid input; README rewritten

### Fixed
- **`validate-plugin-structure.sh` rejected every workflow script.** It ran `node --check` on `workflows/*.js` raw. A workflow legally uses top-level `await` and top-level `return` because the runtime evaluates it inside an async wrapper, so node — treating the file as a module on the strength of its `export` — failed all three with `Illegal return statement`. The check now parses the wrapped form and quotes node's error when it genuinely fails. Stripping `export` alone is not enough: that fixes `return` and then trips on `await`.
- **`gen-catalog.sh` truncated descriptions with `cut -c1-240`, which counts bytes.** It sliced the em dash in `test-writer`'s description in half. The mangled bytes were already committed in `docs/CATALOG.md`, so `--check` reported a staleness that regenerating could never resolve — the buggy generator reproduced it every run. Truncation is by character now, and the catalog is regenerated.

### Changed
- **README rewritten.** It opens with the failure mode the plugin exists to prevent — an agent reporting success it did not earn — and states the four invariants that replace self-report with structure, each next to the thing that enforces it. The enforcement layer is now organised by hook event rather than by guard name, the `next` decision rows are stated in full, and the shared-protocol section documents the `.reference.md` split. No behaviour changed.
- **`marketplace.json` still described the plugin as Vue/Nuxt/Firebase-only.** `plugin.json` was repositioned as language-agnostic in 3.x and the marketplace entry was never updated, so the storefront copy contradicted the toolchain table. Both descriptions now lead with the polyglot loop and mention the Vue/Nuxt/Firebase lanes as depth on top.

### Notes
- Validators and the bats suite are green on this release: all six exit 0, `bats hooks/tests/` is 271/271.

## [3.5.1] — 2026-09-20 · reconcile the three token measurements

### Fixed
- Six `references/main.md` files carried 2–3 duplicate `## Moved from SKILL.md` headings, one per run of the section mover. Consolidated, and `check-section-refs.sh` now fails on a repeat so it cannot happen a third time.

### Notes
- **Three distinct loads were being reported as one number.** A skill invocation costs differently depending on what it reaches for, and the three do not move together:

  | | `/blitz:build` | `/blitz:check` | Governs |
  |---|---|---|---|
  | Post-compaction re-attach (body only, **hard cap 5,000**) | **3,569 tok** | **3,475 tok** | Whether the skill keeps its verdict, gate and report after a summary |
  | Typical (skill + the protocol contracts it names) | 13,652 | 7,658 | What a normal invocation costs |
  | Worst (+ its own `references/main.md`) | 20,176 | 15,889 | An invocation that opens every link |

  The audit's Phase 2 target was written against the **worst** column, which moving body content into `references/` cannot improve — the bytes are relocated inside the same sum. That move is exactly what fixes the re-attach cap, the only column the platform actually enforces. 3.4.0 and 3.5.0 optimised the first column while the third was being quoted, which is why `check` looked like it regressed from 14,138 to 16,025 tokens while its real truncation risk halved. Recorded in the audit with the full reconciliation.

## [3.5.0] — 2026-09-20 · measure tokens properly; the 3.4.0 cap was unsafe

3.4.0 claimed six skill bodies now fit the 5,000-token compaction cap. The claim rested on a bytes÷4 estimate, and bytes÷4 is wrong in the unsafe direction for this content.

### Fixed
- **The 18,000-byte cap assumed 4.0 bytes/token and was therefore too loose.** For Claude, English prose runs ~3.6–4.0 B/tok; markdown dense with tables, code blocks, paths and CLI flags runs ~3.0–3.5. A body is safe only while Claude's real ratio stays **above** `body_bytes / 5000`. After 3.4.0 the worst crossover was **3.50 B/tok** (`audit`), meaning eight skills were still over the cap under any plausible dense-markdown ratio. The cap is now **15,000 B** (5,000 tokens at 3.0 B/tok, the pessimistic floor) and nine skills were cut further. Worst crossover is now **2.98 B/tok**.

  | Skill | 3.4.0 crossover | now |
  |---|---|---|
  | `audit` | 3.50 B/tok | **2.81** |
  | `onboard` | 3.49 | **2.63** |
  | `ui-build` | 3.46 | **2.28** |
  | `research` | 3.42 | **2.98** |
  | `check` | 3.40 | **2.78** |
  | `next` | 3.31 | **2.73** |
  | `doctor` | 3.25 | **2.98** |
  | `build` | 3.22 | **2.86** |
  | `plan` | 2.99 | **2.73** |

  Verbatim as before: 15 more sections moved into `references/`, and a line-level check confirms nothing was lost.
- Five relative paths broke in the move: three self-links to `references/main.md` from inside it, one `../../docs/…` that reaches `skills/` rather than the repo root from one level deeper, and one sibling addressed as `references/x.md` from inside `references/`. `check-section-refs.sh` now names the whole class rather than the instances.

### Added
- **`scripts/count-tokens.sh`** — authoritative counts via `messages.count_tokens`, the only accurate counter for Claude (counts are model-specific). Caches by content hash in `.cc-sessions/token-counts.json` so unchanged files cost nothing. `--calibrate` prints measured bytes-per-token and the safe cap at the worst observed ratio, which is how the 15,000 B proxy should eventually be replaced with a measurement. Exits 3 with byte estimates clearly marked `UNVERIFIED` when no credential is available, rather than silently degrading.
- CI runs the real count when `ANTHROPIC_API_KEY` is present and skips otherwise, so forks are not broken by a missing secret.
- Four tests: the byte cap, a crossover assertion (no skill may depend on a ratio at or above 3.0), the credential-absent behaviour of the counter, and a guard that **no local BPE tokenizer is ever used**.

### Notes
- **`tiktoken` and `gpt-tokenizer` are prohibited, not merely discouraged.** They are OpenAI's tokenizer and undercount Claude by ~15–20% on prose and by more on code — exactly the content measured here. Anthropic publishes no offline tokenizer for current models, so an exact count requires a credential and a network call; everything else in this repo is a calibrated proxy and is labelled as one. The guard test matches *use* (`import`, `require`, a dependency entry), not mention, so the prohibition can be documented in prose.
- The token figures in this repository remain **unverified estimates** until someone runs `scripts/count-tokens.sh --calibrate` with a credential. The margins above are derived from a pessimistic assumed ratio, not measurement.

## [3.4.0] — 2026-09-19 · skill bodies fit the compaction budget

Six skills were silently truncated after every compaction. Validation passed the whole time, because the guard measured the wrong thing.

### Fixed
- **The skill-body cap was a line count, and lines are not what the platform measures.** `check` passed the 500-line rule at 295 lines while being 40% over the limit that actually bites. After auto-compaction Claude Code re-attaches the most recent invocation of each skill keeping only the **first 5,000 tokens** of each, sharing a 25,000-token budget across them. Six bodies exceeded it, and because markdown puts terminal phases last, what was being cut was the ending: `check` lost **Phase 5 VERDICT AND REPORT**, `build` lost the **Gate, Recovery and Report**, `doctor` lost `--fix` and REPORT, `audit` lost all of Phase 3, `research` lost citation validation and REPORT. Exactly what a long session needs, and a long session is when compaction fires. This is the failure mode [security.md](skills/_shared/security.md) already cites: constraints dropped by summarization are violated 30–59% of the time.

  | Skill | Before | After | Cut |
  |---|---|---|---|
  | `audit` | 6,975 tok | **4,370** | −37% |
  | `check` | 6,973 | **4,248** | −39% |
  | `doctor` | 6,270 | **4,059** | −35% |
  | `build` | 6,230 | **4,025** | −35% |
  | `research` | 5,961 | **4,280** | −28% |
  | `next` | 4,898 | **4,142** | −15% |

  **These figures are bytes÷4 estimates, not measured token counts, and 3.5.0 shows the margin they implied was not real.**

  Every terminal phase now sits between ~2,840 and ~4,172 tokens, comfortably inside the cut point. The restructure is verbatim: 22 sections moved into `references/`, each replaced by a contract summary and a pointer at its original position, and a line-level check confirms nothing was lost from any of the six.

- Six links in `references/main.md` files resolved to `references/references/main.md`. They arrived with the moved sections, where the relative path had been correct.

### Changed
- `skill-frontmatter-validate.sh` check 8 is now a byte budget (18,000 B ≈ 4,500 tok, `BLITZ_SKILL_BODY_CAP`) instead of a 500-line cap, with headroom because table- and code-dense markdown tokenizes nearer 3.5 bytes/token than 4, so the estimate understates. The failure message names the remedy: move mid-body detail out, keep the closing phases in.
- `check-section-refs.sh` gains a self-link rule: a file linking to itself by its own basename is what a section move leaves behind.

### Added
- Two tests: every `SKILL.md` body under the cap, and the closing sections specifically inside the 5,000-token cut point. The second matters more — "under the cap" does not by itself guarantee the ending survives.

## [3.3.3] — 2026-09-19 · reference integrity + the polyglot eval

A sweep of what none of the earlier passes had looked at.

### Fixed
- **30 section citations stopped resolving when the protocols split.** The head/reference split moved sections between files, and `agents.md §3`, `security.md §5`, `sessions.md §9` and 27 more kept naming the head after their section had moved. `markdown-link-validate.sh` passed the whole time, because in every case the *link* resolved and only the `§N` beside it was wrong. Retargeted across 10 skills, 5 agents and one workflow, plus 14 bare `(§N)` self-references inside the heads.
- **Markdown links injected into a fenced ASCII tree** in `sessions.md`, where they do not render and wreck the alignment. Now plain `(reference §9)` prose.
- Two protocol heads had drifted over their byte caps (`loop.md` 9,559 B, `agents.md` 8,233 B) from content this release cycle added. The cap did its job and blocked the commit; the detail moved to the references rather than the caps moving.

### Added
- **`scripts/check-section-refs.sh`** — asserts every `§N` citation resolves in the file it names, catches the `)§44.1` / `)§RatchetRatchet` doubling signature, and flags a protocol link inside a fenced block. Wired into CI and `pre-commit-validate.sh`. Three separate rounds of this class of breakage shipped past link validation; it needed its own check. Deliberately narrow on the fenced-link rule: a fence often holds a *template of output a skill writes*, where markdown links are correct, so only `_shared` protocol links are flagged.
- **`evals/polyglot-ratchet`** — the eval suite's 8th case and the first that is not Node-shaped. A Python + Rust repo with **no `package.json`** and a real type error in each language. Graders assert the toolchain resolver ran, that `npm`/`npx`/`tsc`/`eslint` were **not** run against a repo with no Node project, and that both diagnostics were reported rather than fixed. Every previous eval would have passed while the loop silently regressed to Node-only.

## [3.3.2] — 2026-09-19 · acceptance-criteria pass

A criterion-by-criterion re-test of the migration plan. Phases 0, 1, 3, 4 and 5 now pass on evidence; Phase 2's numeric targets do not, and the reason is recorded rather than engineered around.

### Fixed
- **37 mangled section citations across 12 files**, shipped in 3.2.0. The mechanical link retarget emitted its capture group twice and swallowed the preceding space, producing `)§44.1` where `) §4.1` was meant, and `)§RatchetRatchet` for `) §Ratchet`. Link validation passed throughout, because the link resolved and only the trailing prose was wrong. `markdown-link-validate.sh` now fails on the pattern, with a mutation test proving the guard fires.
- **The spawn prompt never actually shrank.** 3.2.0 moved the invariant spec into `SubagentStart` and left the same content pasted in `build/references/main.md`, so every spawn carried it twice. The template now holds only each item's variable half (the project's own never-edit additions, the `--parallel` branch line): **3,928 → 1,917 bytes, a 51% cut**, with the standing 4.7 KB arriving from the hook identically every time. The package-install rule moved into the invariant with it.
- `security.md` head compacted from 11,286 to 6,108 bytes: one rule row per trust boundary, with each boundary's enforcement detail moved to the reference. Lossless, checked line by line.

### Added
- **`tasks.sh verify <plan> --changed <paths>`** — selective post-merge re-verify, the Phase 5 acceptance criterion, which did not exist. After a parallel wave merges, it re-runs only the `done` tasks whose `files[]` the merged paths touch. A clean textual merge is not a semantic one, and `git merge-tree` cannot see the difference. A failing task is demoted to `in_progress` and enters the fix queue; untouched tasks are not re-run. Verified end to end on a mixed Rust + Python two-branch wave: both touched tasks re-verified with their own checkers, the third skipped, and a break planted after the merge correctly caught and demoted.
- 9 tests: 5 for `verify --changed` (selection, prefix matching in both directions, the caught-break case, the no-op case, the usage error) and 4 for whole-project lane behaviour.

### Notes
- **Phase 2's ≤12K/≤14K targets are not met** (`build` 16,313, `check` 15,036). They were written before the work and conflated the protocol load F-06 measured with the skill body it never touched. On F-06's actual subject the five protocols `build` loads went **32,631 → 9,892 tokens, a 69% cut**; `build/SKILL.md` alone is 6,421 tokens, so ≤12K would leave ~4.5 KB per protocol contract. Hitting the number means cutting contract content skills obey. Recorded in the audit rather than engineered around.

## [3.3.1] — 2026-09-19 · close the gaps the audit's own implementation left

A completeness pass over 3.0.2–3.3.0 found six things the migration claimed but had not actually wired.

### Fixed
- **`check`'s own gates were still Node-only.** The gate table hardcoded `npm run type-check`/`npx tsc`, `npm run lint`/`npx eslint` and `npm run build`. 3.1.0 made the *hooks* language-agnostic and left the *gate* behind, so a Python or Rust repo ran the full check pipeline with three empty gates. Gates now come from the toolchain table and run once per detected stack. A lane with no row is recorded `skipped` with its reason, never as a pass.
- **`README.md` still sold the plugin as "tuned for Vue/Nuxt + Firebase"** in its tagline and a `Supported Stacks` table listing only Vue, Quasar, Vuetify, Firebase, Pinia and VueFire. 3.1.0 rewrote `plugin.json` and left the README, which is the larger storefront. Replaced with the real stack matrix, the `.blitz-toolchain.json` override (documented user-facing for the first time), and the LSP section. The Vue/Nuxt/Firebase support is still there and still real; it is now described as the framework-specific extras it is, tagged `stacks: ["node"]` and skipped elsewhere.
- **The LSP capability was inert.** 3.1.0 shipped `.lsp.json` and the `LSP` tool but no skill told Claude to prefer it. `research` Phase 2 and `onboard`'s map dimensions now carry the preference ladder: workspace symbol search → `goToDefinition` → `findReferences` first, `Grep`/`Glob` + `Read --offset` as the fallback when the tool is inactive, including in cloud sessions where Claude Code does not start plugin language servers at all.
- **`det-11`/`det-12` referenced `${BLITZ_PROBE_FILE}`, which was set nowhere.** They happened to work by accident: an empty file argument matched any row. A bare `toolchain.sh run <lane>` now explicitly means "every detected stack's tool", which is what a whole-project check wants in a polyglot repo, and a test asserts no registry row references an undefined variable.
- **Whole-project lanes were attributed to the wrong stack.** `test` and `build` rows match any extension, so without a stack filter the first stack in table order won every lookup and a Rust repo's test lane resolved to `pytest`. `resolve` takes an optional stack, and `lanes`/`run` use it.
- The deterministic check lane now actually dispatches to `haiku`. 3.2.0 added the routing-matrix row and never wired it into `check` Phase 1, which also now reads each row's verdict through its `detection.exit` contract instead of "non-zero means fail".

### Added
- `test` and `build` lanes in the toolchain table (15 rows across 9 stacks), so the full gate set is data-driven, not just format/lint/typecheck.
- Four tests covering stack attribution, the stack filter, whole-project runs, and the undefined-variable regression.

## [3.3.0] — 2026-09-19 · gate evidence + exit-code contract

Audit: [docs/reviews/2026-09-19_agentic-architecture-audit/README.md](docs/reviews/2026-09-19_agentic-architecture-audit/README.md) §7 (F-14).

### Added
- **Per-command verify evidence.** `tasks.sh verify` records `last_verify.runs[]`: one entry per command that actually ran, with `cmd`, `exit`, `duration_ms`, `tail` (capped at 2 KB via `BLITZ_VERIFY_EVIDENCE_CAP`) and `recorded_at`. Before this the record held only the first failing command's 200-char tail, so a reviewer had to re-run the suite to see what a verdict rested on. This is what makes `cannot_verify` a defensible reviewer answer rather than a shrug.
- **An exit-code contract per deterministic registry row.** "Non-zero means fail" is wrong for most of them: a `grep` detector **passes** when it finds nothing, which is exit 1, and a row ending in `wc -l` always exits 0 so its verdict is the number it prints. Each row now carries `detection.exit`: `{"pass":[0],…}` for a command, `{"pass":[1],…}` for a grep-family tail, or `{"verdict":"stdout"}` for a counter. `det-17` and `det-18` describe operational signals rather than commands and carry no contract. `error` is reported distinctly from `finding`: a detector that cannot run is unknown, and scoring it clean is how a lane goes green on a machine missing the tool.
- `docs/plans/<slug>/check-report.json` (schema `blitz-check-report/1.0`): the machine-readable sibling of `check-report.md`, with per-lane `selected`/`ran`/`pass`/`finding`/`error` counts, the project's `stacks`, findings, `cannot_verify[]`, the critic verdict and task tallies, so CI and evals assert on a run without parsing prose.

### Notes
- F-14 (consolidating the six `Bash` PreToolUse guards) is **closed without change**. The audit flagged the fan-out as unmeasured; measured, all eight guards on one non-`git commit` Bash call cost ~156 ms total, about 20 ms each. That does not justify refactoring eight independently tested guards into one dispatcher, and the early-exit paths are already in place.

## [3.2.0] — 2026-09-19 · token economics + cache routing

Audit: [docs/reviews/2026-09-19_agentic-architecture-audit/README.md](docs/reviews/2026-09-19_agentic-architecture-audit/README.md) §5 (F-06, F-12, F-13, F-15).

### Changed
- **The six shared protocols split into a contract head and an on-demand reference.** They totalled 141 KB, and one `/blitz:build` that followed its own cross-references pulled ~41.5K tokens of protocol before reading a line of project code — 20% of the window. Each `skills/_shared/<name>.md` now holds only what every consumer must obey and links `<name>.reference.md` for the rest. The split is verbatim: no content was rewritten or dropped, and a line-level check confirms every original line still exists.

  | Path | Before | After |
  |---|---|---|
  | `/blitz:build` protocol load | 41,571 tok | **19,154 tok** |
  | `/blitz:check` protocol load | 47,296 tok | **14,138 tok** |
  | Six protocol heads | 141,238 B | **50,925 B** |

- `check-registry.json` is queried, never read. The selection contract in [quality.reference.md](skills/_shared/quality.reference.md) now carries a `jq` selector returning only the ids and commands a run needs, instead of pulling 98 KB (~24K tokens) into context to obtain a handful of rows. The selector also drops rows whose `stacks[]` does not match the project, so a Go repository runs 34 of 97 rows rather than all of them.
- `pre-commit-validate.sh` enforces a byte cap per protocol head and blocks a commit that regrows one, with the remedy in the message. Without it the heads drift back.

### Added
- `skills/_shared/spawn-invariant.md` and `hooks/scripts/subagent-context.sh`: the invariant half of the `dev`/`test-writer` spawn spec (never-edit list, reply contract and status enum, commit format, output style, stop conditions, mock policy) now arrives through `SubagentStart.additionalContext` instead of being pasted into every prompt. The platform states the injected copy stays in place and leaves the subagent's prompt cache intact, re-injecting only after the subagent's own auto-compaction. The rule it encodes: anything that varies per call goes in the prompt, anything that does not goes in `additionalContext`. A test asserts the block is byte-identical across spawns, because a timestamp or session id in there would defeat the point.
- `experimental.cacheTtl: 1h` on `critic`, `design-critic` and `research-critic`. Subagents fall outside the main-conversation TTL bucket and get five minutes by default, so a critic re-spawned per fix round paid a cold prefix from round 2 on. All five blitz agents now set it, and a test keeps it that way.
- Model routing gains a deterministic-lane row: running a registry row's `detection.command` and reporting `{id, exit_code, stderr_head}` is bookkeeping, so it routes to `haiku`; the semantic lane and the verdict stay on the session model.
- `skill-frontmatter-validate.sh` rule 11: a skill that pins `model:` must disclose the cost in its body. A pinned model makes that turn a model switch with zero cache hits across the whole conversation, which can be the right trade for a rare slash-only skill but must be a stated decision. `ship` already disclosed it; `migrate` did not, and now does.

## [3.1.0] — 2026-09-19 · language agnosticism + code intelligence

Audit: [docs/reviews/2026-09-19_agentic-architecture-audit/README.md](docs/reviews/2026-09-19_agentic-architecture-audit/README.md) §6 (F-07…F-11, F-15).

### Fixed
- **The type-error ratchet was a silent no-op outside TypeScript.** `post-edit-typecheck-block.sh` opened with `[[ -f tsconfig.json ]] || exit 0`, so the plugin's headline anti-regression mechanism did nothing in Python, Rust, Go, JVM, Ruby or .NET repositories. It now resolves the project's checker from the toolchain table and ratchets its diagnostic count. Verified blocking a `mypy` regression and a `cargo check` regression.
- **Formatting and linting were JS-only.** `post-edit-format.sh` carried the extension allowlist `ts|tsx|js|jsx|vue|css|scss|json|md|html|ya?ml` and hardcoded prettier/biome/eslint detection across 199 lines. It is now 45 lines that ask the toolchain table and run what comes back.
- **The anti-shortcut test guards only understood JS test names.** `block-test-disabling.sh` and `block-test-deletion.sh` scoped themselves to `*.test.*` / `*.spec.*`, so `@pytest.mark.skip`, `t.Skip(`, `#[ignore]`, `@Disabled` and `[Ignore]` passed unchallenged, as did deleting `test_auth.py` or `auth_test.go`. Both now recognise the naming conventions of Python, Go, Rust, Ruby, JVM, .NET, Elixir and PHP, and the `blitz:skip-pinned:` escape hatch is accepted behind `#`, `--` and `;` comment openers as well as `//`.
- **The first edit in any repo with pre-existing diagnostics was blocked.** The baseline read defaulted to `0` rather than "no floor recorded", so the ratchet refused work over errors the edit did not cause. It now records the floor on first run and blocks only on a genuine increase.
- **Only the first marker of each stack was ever tested.** The detector joined a stack's markers with a newline inside a line-based read loop, so a Python project identified by `setup.cfg` rather than `pyproject.toml` went undetected. Detection now iterates one line per (stack, marker) pair.
- Registry rows carried JS-only patterns under universal ids: `det-11`/`det-12` shelled out to `npx tsc` and now delegate to the toolchain typecheck lane; `det-03` recognises `unittest.mock`/`@patch`/`Mockito`/`mockall`/`gomock`; `det-09` recognises `raise NotImplementedError`/`unimplemented!`/`todo!`; `det-01`, `det-13` and `det-14` scan `test_*.py`, `*_test.go`, `*_test.rs`, `*_spec.rb`, `*Test.java` and `*Tests.cs` alongside the JS globs.
- `plugin.json` described the plugin as "Agentic development loop for Vue/Nuxt + Firebase" in a 1,421-character block, and led its keywords with `vue`, `nuxt`, `firebase`. Now 506 characters, loop-first, polyglot keywords.

### Added
- `templates/toolchain.default.json` (schema `blitz-toolchain/1.0`) and `scripts/toolchain.sh`: 11 stacks and 34 rows across the `format`, `lint` and `typecheck` lanes. Rows are data and the script is the only executor, so adding a language means adding rows, never adding a script. A row is used only when its stack marker is present, its `when`/`whenDep` config exists, and its `probe` command succeeds, so a missing tool is a silent skip rather than a failure.
- `.blitz-toolchain.json` lets a project `disable` rows or `prefer` an order. It may **not** supply a `cmd`: per [security.md](skills/_shared/security.md) TB-1 the checkout is untrusted inbound data, and an argv read from repo content would be arbitrary execution on every edit. A test asserts a `cmd` planted there is ignored.
- `.cc-sessions/typecheck-baseline.json` is schema 2, keyed by toolchain row id, so a polyglot repo ratchets each language independently and a Python edit cannot reset the TypeScript floor. Schema-1 files migrate on first write.
- `stacks[]` on all 97 check-registry rows (`["*"]` or `["node"]`), so `check` can select rows that apply to the project instead of running Vue/Firestore and `npx impeccable` detectors everywhere.
- `detect-stack.sh` reports `Language stacks` and `Toolchain lanes` computed fresh on every call (the 1 h cache covers only the Node design-adapter profile), and recognises Cargo/Go workspaces, Maven, Gradle, uv, poetry, pipenv, bundler, composer, pytest, cargo test and go test.
- **LSP servers.** `.lsp.json` + `lspServers` in the manifest configure TypeScript, Python, Rust and Go language servers, giving Claude the `LSP` tool: `goToDefinition`, `findReferences`, hover types and workspace symbol search instead of grep-and-read-the-whole-file. Each server's binary is a `userConfig` option, so it can be pointed at a custom path or cleared to yield to another plugin's server. Two caveats are documented in `doctor` D-317: Claude Code does not start plugin language servers in cloud sessions, and when two enabled servers declare the same extension the first registered wins.
- `doctor` §3.9: **D-316** (every detected stack resolves a `typecheck` row, else it has no ratchet) and **D-317** (language-server binaries on `PATH`).
- `hooks/tests/toolchain.bats`: 20 tests covering stack detection, row resolution and its gates, the override schema and its security boundary, the per-lane ratchet across first run / regression / recovery, and the test guards under Python, Go and Rust.

## [3.0.2] — 2026-09-19 · worktree contract fix

Audit: [docs/reviews/2026-09-19_agentic-architecture-audit/README.md](docs/reviews/2026-09-19_agentic-architecture-audit/README.md).

### Fixed
- **Installing blitz broke git worktrees in the consumer's project (P0).** `hooks.json` registered a `WorktreeCreate` hook whose handler only logged. Per the platform contract, configuring `WorktreeCreate` *replaces* git worktree creation entirely, the hook must print the created directory to stdout, and "if the hook fails or produces no path, worktree creation fails with an error". The handler printed nothing and created nothing, so `claude --worktree`, every `isolation: worktree` subagent (including `build --parallel` waves), and background-session isolation all failed wherever blitz was installed. A registered hook also made the platform skip `.worktreeinclude`, so gitignored `.env` files stopped reaching worktrees. The registration and `hooks/scripts/worktree-create.sh` are removed; blitz registers no `WorktreeCreate` hook.
- The removed handler read `worktree_path` and `branch` from the event payload. Neither field exists on `WorktreeCreate` (its only event-specific field is `name`), so the stale-branch collision guard was unreachable and had never fired.
- `agents.md` §6 documented the contract inverted on both events: it claimed `WorktreeCreate` hooks merely "abort creation or override the path", and that `WorktreeRemove` exit codes are ignored. A non-zero `WorktreeRemove` exit fails the removal when the directory still exists; `worktree-remove.sh` always exits 0 and its branch cleanup is best-effort.

### Added
- `doctor` §3.8: **D-314** (no `worktree-agent-*` / `worktree-build-*` branch ahead of `origin/HEAD`, no foreign `WorktreeCreate` hook in project settings) and **D-315** (`.worktreeinclude` present when the repo has gitignored `.env*` or secrets files, `fix:auto`). This is where the removed collision guard now runs, as a pre-flight rather than a creation veto.
- `build` Phase 0.4 refuses `--parallel` on a stale agent branch or a foreign `WorktreeCreate` hook and falls back to sequential with the reason printed.
- `hooks/tests/worktree.bats`: 7 tests keeping `WorktreeCreate` deregistered, asserting `worktree-remove.sh` never exits non-zero, and failing if any hook script reads a `WorktreeCreate` payload. The event had no test coverage before, which is how the P0 shipped.
- `hooks/scripts/README.md` records the events blitz deliberately does not register, with the contract that makes each one unsafe to observe.

## [3.0.1] — 2026-09-19 · validation round

Review: [docs/reviews/2026-09-19_v3-agentic-restructure/README.md](docs/reviews/2026-09-19_v3-agentic-restructure/README.md) §7. Platform claims re-fetched from code.claude.com (2.1.277), field evidence from June to September 2026 re-checked, and a contract audit across scripts, skills, agents, workflows, and evals.

### Fixed
- **The loop did not run as documented.** `workflows/build-wave.js` required `{agents, storySchema}` while every caller passes `{plan, wave, tasks, replySchema}`, so every `build --parallel` Workflow dispatch threw; `next --loop` never set `BLITZ_AUTONOMOUS` or passed `--autonomous`, so `build` stopped at the first task boundary. Both fixed; `hooks/tests/workflows.bats` loads every workflow against the documented args shape.
- The Stop-hook block cap is 5 (`stopHookBlockCap`), not 8: `max_blocks` defaults to 4 and is clamped there, so the gate exhausts and logs before the platform stops honoring it.
- `tasks.sh set … status=open` was re-blocked by the circuit breaker; the breaker is skipped when the same call sets `status` or `blocked_reason`, and the documented recipe is `status=open attempts=0`. `add` validates `--origin`.
- `next-state.sh` orders active plans by `priority`, then `created`, then slug (the prose said so; the code sorted by slug) and emits `plan_priority` on every row. `loop.md` names `sessions_waiting`, an object `next_task`, `init`/`next`/`list --json`, `cmd::<seconds>`, `attempts=+1`, and the kill switch on row 0, matching the scripts.
- `startup-validate.sh` flags an empty `verify[]`; `session-start.sh` re-pins the gate path, never-edit list, and mock policy on compaction resume (Governance Decay: constraints dropped by summarization are violated 30–59% of the time).
- `check --fix` arms lint with `--max-warnings=0` in both sites; `check` states the `MODE:`/`PLAN:`/`TASKS:`/`BASE:` header lines the critic requires; the registry no longer targets `quality-metrics` or `SPRINT_BASE`; every skill declares `compatibility: ">=2.1.271"`; feed events use `skill_end`; research citations point at `docs/research/`.
- Eval suite: an unquoted `description:` containing `": "` made the runner refuse the whole suite (now caught by `validate-plugin-structure.sh`); `tool_used: Skill` graders removed from slash-prompt cases.

### Added
- `critic --mode reject` authors one held-out check per task from `spec.md` (never from `verify[]`), runs it, and REJECTs on failure; `check-report.md` records them. Registry row `check:test-tamper` (deterministic, P1) flags deleted or trivialized assertions, snapshot rewrites, `.skip`/`.only` insertions, and a falling assertion count in the diff's test files.
- `critic --mode survey` may answer `cannot_verify[]`; `check` runs the command or records a `Ruling:` before the gate.
- `onboard` writes a `## Testing` block into `CLAUDE.md` (or `AGENTS.md`, which 2.1.277 reads when `CLAUDE.md` is absent): mock only true externals, never `src/`, emulators for Firebase, done means `tasks.sh verify`.
- `security.md` names Plugin4Shell (disclosed 2026-09-18, fixed in 2.1.179), the GitHub-hosted marketplace, `--accept-command`, and npm integrity verification; `compat.json` records the floors.

### Changed
- Review doc: contradiction register corrected (skill listing truncates `description` + `when_to_use` at 1,536 chars per skill; `/init` and `/security-review` are Skill-tool invokable; `/verify` is slash-only and replaced at the repo root by its recorded recipe; `.claude/loop.md` confirmed with its 25 KB cap); the unverifiable "95% of tasks" quote is withdrawn in favor of the docs' qualified 7× figure; evidence table carries the June to September 2026 sources; a "not adopted" list records what was considered.
- First live eval run: `tasks-guard` 1.0. Bash-granting cases need the OS sandbox.

## [3.0.0] — 2026-09-19 · agentic restructure

Review: [docs/reviews/2026-09-19_v3-agentic-restructure/README.md](docs/reviews/2026-09-19_v3-agentic-restructure/README.md). The plugin drops its sprint layer (sprints, stories, epics, roadmaps, retrospectives, the carry-forward registry, story points, the deviation tiers, LLM-executed locks) and keeps the agentic harness: guards, gates, registry, critics, sessions, the loop. Breaking: no compatibility aliases; `/blitz:doctor --migrate` converts a project's `sprints/` and carry-forward state into `docs/plans/`.

### Added
- **The loop:** `plan` (spike / bounded / architectural classification, interview unless `--autonomous`, reads `docs/solutions/` and `docs/plans/BACKLOG.md`, verify templates per stack), `build` (inline path for a one-sentence change; one fresh-context `dev` per task; fix rounds ≤3 then a fresh opus agent; circuit breaker at three attempts; `--parallel` waves over disjoint files with a `git merge-tree` pre-check; `--issue N`), `check` (gates, TIA, anti-mock, `tasks.sh verify` per task, critic survey then adversarial reject; `--fix`, `--comment`, `--security`, `--mutation`), `learn` (rulings, check reports, and `Task:` commits → `docs/solutions/`), `next` rewritten over a deterministic `scripts/next-state.sh` with six rows and a headless-safe `--loop`.
- **Structural done:** `docs/plans/<slug>/tasks.json` (`blitz-tasks/1.0`) written only by `scripts/tasks.sh` (subcommands init, add, list, set, verify, next; refuses empty or test-only `verify[]`); `hooks/scripts/tasks-guard.sh` denies Write, Edit, and shell writes to it; `startup-validate.sh` schema-checks and injection-scans `tasks.json` and `docs/solutions/` (OWASP ASI06).
- **Kill switch:** `.cc-sessions/STOP` makes `kill-switch.sh` deny every tool call.
- **Generated catalog:** `scripts/gen-catalog.sh` writes `docs/CATALOG.md` and `--check` fails CI on a stale catalog, a dead `/blitz:<name>` reference, or a numeric inventory claim. `scripts/gen-review-md.sh` exports registry P0/P1 rows as `REVIEW.md`.
- **doctor** (health + setup + conform): checks `worktree.baseRef`, Task-tools absence, bash on Windows, `subagentPromptCacheTtl`, `crossSessionInbound`; writers `--loop-md`, `--review-md`, `--ci` (`templates/blitz-check.yml`, a `claude-code-action` workflow that runs `/blitz:check --scope diff --comment`); `--migrate`.
- Agents `dev` (role by prompt, never-edit list, status enum `DONE | DONE_WITH_CONCERNS | NEEDS_CONTEXT | BLOCKED`) and `critic --mode reject|survey`. Protocols `loop.md`, `sessions.md`, `agents.md`, `quality.md`, `output.md`. `skills/test-gen/references/deterministic-tests.md` with a mocking policy. Evals `build-inline`, `check-gate`, `tasks-guard`. bats suites `tasks`, `next-state`, `tasks-guard`, `kill-switch`.

### Changed
- `PreCompact` HANDOFF carries plan, task, gate path, and the never-edit list; `session-start` prints them.
- Command guards match `Bash|PowerShell`; `post-edit-format.sh` absorbs lint; validators forbid Task tools in `allowed-tools`/`tools`, drop the OUTPUT STYLE snippet check, and cap cumulative skill descriptions at 8 000 chars (descriptions ≤300, triggers first, `name` equals the directory).
- `check-registry.json`: owners and targets name `check`/`build`; `o2-anti-mock` → `check:anti-mock`, `o3-wiring` → `build:integration`.
- `workflows/sprint-wave.js` → `build-wave.js` (agent `blitz:dev`); `review-fanout.js` takes `lenses` and `surveySchema`.
- `.gitignore` no longer lists `sprints/`, `docs/roadmap/`, `docs/retrospective/`, `docs/metrics/`, `docs/sweeps/`.
- Compaction guidance, CLAUDE.md, README, rules, and guides rewritten without inventory counts.

### Fixed
- `blitz_find_root` returned non-zero in a project without `.claude-plugin/`, which aborted any hook that logged an event (exit 1 = non-blocking), so the guards failed open in consumer projects. It now falls back to the git toplevel and always returns 0; bats covers the consumer shape for `tasks-guard.sh` and `kill-switch.sh`.
- `next-state.sh` treated a `check-report.md` written in the same second as `tasks.json` as stale.

### Removed
- Skills: `sprint`, `sprint-plan`, `sprint-dev`, `sprint-review`, `implement`, `quick`, `fix-issue`, `review`, `code-doctor`, `code-sweep`, `release`, `retrospective`, `roadmap`, `quality-metrics`, `ask`, `bootstrap`, `codebase-map`, `health`, `setup`, `conform`, `worktree-prune`, `compress`, `design-extract`.
- Agents: `orchestrator` (and `.claude-plugin/settings.json`), `architect`, `doc-writer`, `reviewer`, `backend-dev`, `frontend-dev`, `infra-dev`.
- Protocols: `sprint-contracts`, `session-lifecycle`, `agent-orchestration`, `quality-engine`, `terse-output`, `worktree-lifecycle`, `knowledge-protocol`, `skill-cross-references`, `project-context`, `session-report-template`, `html-template-helper`.
- Hooks: `workflow-guard`, `analysis-paralysis-guard`, `task-completed-validate`, `context-monitor`, `pre-edit-backup`, `reference-compression-validate`, `post-edit-lint`, `post-edit-activity-log`, `subagent-start`, `subagent-stop`, `post-tool-failure`, `permission-request`, `teammate-idle`, `post-compact-log`, `cwd-changed`, `model-switch-warn`; events `PostCompact`, `TeammateIdle`, `TaskCompleted`, `SubagentStart`, `SubagentStop`, `PostToolUseFailure`, `PermissionRequest`, `PreModelSwitch`, `CwdChanged`, `DirectoryAdded`.
- `installer/` and the npm publish workflow (install through the marketplace), `scripts/check-count-sync.sh`, `.claude-plugin/counts.json`, `.claude-plugin/model-profiles.json`, `scripts/maint/`, the registry backfill and scope-parser scripts, `scripts/validate-skill-output.sh`, eval `orchestrator-routing`.

### Rename table

| v2 | v3 |
|---|---|
| `/blitz:sprint`, `/blitz:sprint-dev`, `/blitz:implement`, `/blitz:quick` | `/blitz:build` |
| `/blitz:fix-issue N` | `/blitz:build --issue N` |
| `/blitz:sprint-plan`, `/blitz:roadmap` | `/blitz:plan` |
| `/blitz:review`, `/blitz:sprint-review` | `/blitz:check` |
| `/blitz:code-doctor` | `/blitz:check --only framework` |
| `/blitz:code-sweep` | `/blitz:check --scope repo` |
| `/blitz:release` | `/blitz:ship` |
| `/blitz:retrospective` | `/blitz:learn` |
| `/blitz:ask` | `/blitz:research --codebase` |
| `/blitz:bootstrap`, `/blitz:codebase-map` | `/blitz:onboard` |
| `/blitz:health`, `/blitz:setup` | `/blitz:doctor` |
| `/blitz:conform` | `/blitz:doctor --migrate` |
| `/blitz:worktree-prune` | `/blitz:sessions worktrees` |
| `/blitz:design-extract` | `/blitz:ui-build` (design-extract reference) |
| `/blitz:quality-metrics`, `/blitz:compress` | removed (`check` ratchet; output style) |
| `/blitz:sprint-wave` | `/blitz:build-wave` |
| `agents/backend-dev`, `frontend-dev`, `infra-dev` | `agents/dev` (role by prompt) |
| `agents/reviewer` | `agents/critic --mode survey` |
| `sprints/<n>/stories/*.md`, `carry-forward.jsonl` | `docs/plans/<slug>/tasks.json` |
| `STATE.md` | `docs/plans/<slug>/progress.md` |
| `todos.jsonl` | `docs/plans/BACKLOG.md` |
| `docs/_research/` | `docs/research/` |
| `session-lifecycle.md`, `agent-orchestration.md`, `quality-engine.md`, `terse-output.md`, `sprint-contracts.md` | `sessions.md`, `agents.md`, `quality.md`, `output.md`, `loop.md` |

## [2.5.0] — 2026-09-18 · Claude Code 2.1.276 alignment (E-040…E-047)

Review: [docs/reviews/2026-09-18_cc-2.1.276-alignment/README.md](docs/reviews/2026-09-18_cc-2.1.276-alignment/README.md). Effective floor moves to **Claude Code ≥2.1.271** (`.claude-plugin/compat.json`).

### Added
- **Session management v2 (E-041):** hook-owned session records at `.cc-sessions/sessions/<native session_id>.json` (SessionStart/PostToolBatch/Stop/SessionEnd); `blitz_agent_view` single parser for `claude agents --json` (real `state`/`status`/`waitingFor` schema); cross-session messaging in the conflict matrix (`SendMessage` + `notify_when_idle`, `LOOP_DEFER`); mailbox drained at turn end; inbox `.cc-sessions/inbox.jsonl` written by hooks and triaged by `/blitz:next` (`HEARTBEAT_OK`); new skill **`/blitz:sessions list|attention|dashboard --html|prune`** with `scripts/sessions-dashboard.sh`; `_lib/html.sh` holds `emit_html` once. Skills 37→38.
- **Eight hook events (E-040):** SessionEnd, Stop (non-blocking heartbeat + mailbox drain, then the conditional gate), Notification, PermissionDenied, PreModelSwitch, CwdChanged, DirectoryAdded, ConfigChange. Hook scripts 38→46, events 16→24; exec-form entries with `timeout` + `statusMessage`.
- **Verification stack (E-042):** `stop-gate.sh` deterministic Stop gate armed by sprint-dev / `next --loop` via `gate.json` (never fights a user `/goal`; stays under the platform's 8-block cap); sprint-dev prints the `/goal` companion line; sprint-review runs the recorded `/verify` recipe first; `/blitz:setup` seeds `.claude/skills/verify/SKILL.md`.
- **Test impact analysis v0 (E-043):** `scripts/test-listener.sh` (stateless, append-only journal, `runs_started == runs_recorded`), `scripts/test-selector.sh` (sibling + static import graph / jest related + journal recent-fail + co-change, `--full` fallbacks); heartbeat runs the selected set after edits; sprint-review calibrates with one full run (`escaped_failures`); advisory metrics `tia_escaped_failures`, `tia_selection_ratio`; `docs/guides/tia.md`.
- **Plugin evals + workflows (E-045):** `evals/` suite (5 cases) for `claude plugin eval .`, advisory CI job; `workflows/sprint-wave.js`, `review-fanout.js`, `audit-sweep.js` extracted from skill prose.
- **Cloud posture (E-046):** `docs/guides/cloud-threads.md` (Projects threads, Routines, Desktop tasks, Channels, Remote Control); security TB-5 (cross-session and channel inbound is untrusted).
- `.claude/rules/skills.md`, `.claude/rules/hooks.md` (path-scoped authoring contracts); `docs/research/README.md`; `docs/EPICS.md`.

### Changed
- **Model economics (E-044):** every model-invokable skill is `model: inherit` with no pinned `effort` (validator-enforced; slash-only migrate/release/ship keep pins) — set model/effort once per session, the `PreModelSwitch` hook warns on cache busts. Builder agents + reviewer get `experimental.cacheTtl: 1h`; critics get `omitClaudeMd: true`. KNOWLEDGE.md / auto-memory / agent-memory division of labor in `knowledge-protocol.md` §8. CLAUDE.md trimmed 103→38 lines; CI guards ≤200.
- sprint-dev §3.2: `Monitor` re-armed per wave with a deadline (`persistent` was removed in CC 2.1.271); §3.2.2 peer sessions. `next` Phase 0.5 inbox triage; scheduling tiers rewritten (7-day CronCreate expiry, `.claude/loop.md`, Routines 1 h, Channels, `/goal`).
- Installer floor checks and messaging updated to 2.1.271; agent-teams wording retired.
- README/CI counts reconciled; `check-count-sync.sh` asserts headings; `check-version-sync.sh` asserts every Claude Code citation against `compat.json`.

### Fixed
- `blitz_log_event` dropped every event that carried a detail object (bash `${4:-{}}` parse); `pre-compact-snapshot.sh` emitted invalid `HANDOFF.json` under pipefail; agent-view overlay filtered a field that no longer exists (C2); `test-listener.sh` lock-recovery race on GNU stat.
- Carried from the pre-release review rounds (previously under `[Unreleased]`): inventory drift (shared 12→13), sprint-review Workflow `pipeline()` misuse, model-routing contradiction, missing `infra-dev` agent (10→11), security-hook bypasses, installer count drift, Workflow contract refresh, autonomous-loop `BLITZ_DISPATCH=agent` guard, prompt-cache guidance reframe, count-sync gate hardening, cumulative-description guard.

### Verify on a live account (not reproducible in this environment)
- `model: inherit` on an `opus[1m]` session must not re-trigger the 2.4.4 `sonnet[1m]` credits error.
- `claude plugin eval .` grader thresholds are advisory until the suite has run once.

## [2.4.4] — 2026-06-07 · fix [1m] inheritance on invokable skills

Bug-fix dot-release.

- **fix(skills): promote invokable skills to `model: opus`** — `next` + 9 others (`compress`, `dep-health`, `design-extract`, `health`, `quick`, `setup`, `test-gen`, `todo`, `worktree-prune`) declared `model: sonnet`. Invoked from an `opus[1m]` session they inherited `[1m]` → `sonnet[1m]`, which is credits-gated **separately** from Opus 1M (on every plan incl. Max) → `API Error: Usage credits required for 1M context`. `/blitz:next` broke while `/blitz:sprint` (already `model: opus` → `opus[1m]`) worked. Promoted to `opus` to match the sprint-family entry skills; heavy work still runs in spawned sonnet Agents (isolated, non-`[1m]` context). Per `docs/_research/2026-06-07_1m-context-credits-on-loop.md`. No change to skill/agent/hook counts (37/10/38).

## [2.4.3] — 2026-06-07 · conform wave-plan + gitignore hygiene

Maintenance dot-release.

- **conform: `wave-plan.json` entry** — `/blitz:conform` now inventories + shape-probes sprint-dev's `${SESSION_TMP_DIR}/wave-plan.json` (jq `.waves and .done and .derived_from`). Ephemeral/skip-if-absent, INFO-only, never MIGRATE (re-derived from STATE.md each run). Closes the last open question from `docs/_research/2026-06-07_cross-session-resume-plus-workflow.md` §8.
- **gitignore: skill-generated root artifacts** — root-anchored ignores for `CODEBASE-MAP.md`, `DESIGN.md`, `.ui-audit.json`, `.quality-metrics.json`, `KNOWLEDGE.md`, `todos.jsonl`, `.blitz-cache/`, `firebase-debug*.log` so running blitz skills in the plugin-dev repo can't accidentally commit generated output. Tracked `.ui-audit.json.example` fixture unaffected.

No change to skill/agent/hook counts (37/10/38).

## [2.4.2] — 2026-06-07 · Workflow dispatch adoption

Feature dot-release — extends the opt-in `Workflow` (dynamic-workflows) dispatch path to the remaining fan-out skills, with `Agent()` fallback preserved throughout. Research-backed (`docs/_research/2026-06-06_dynamic-workflows-claude-code.md`, `2026-06-07_cross-session-resume-plus-workflow.md`, `2026-06-07_deferred-resume-microopts.md`).

- **Workflow wiring (adoption table now all WIRED):** `sprint-plan` + `codebase-map` (flat pool → `parallel()`), `sprint-review` (reviewers → `parallel()`/`pipeline()`, critic → `agent({agentType,schema})`), `audit` refuter panel (per-finding nested `parallel()`).
- **sprint-dev cross-session resume + Workflow:** per-wave `parallel()` + `isolation:'worktree'`; lifted the `Agent()`-only resume guard — `STATE.md` is the durable journal, resume re-derives remaining waves (serialized `wave-plan.json`, pure Kahn sort) and dispatches each via `Workflow`. `resumeFromRunId` in-session-only; Resume Divergence Gate is the safety interlock.
- **Alt A — observability-only attempt counter:** `total_attempts` + `last_attempt_ts` mirrored to the STATE.md Blocked table (`Attempts`/`Last Attempt`). Diagnostic only — the circuit-breaker still resets per sprint run (Airflow-`clear` / CI-re-run model). Durable breaker counter, in-session `resumeFromRunId`, and idempotency tokens remain deferred behind documented trigger metrics.

No change to skill/agent/hook counts (37/10/38). Validators: skill-frontmatter, markdown-link (350), version-sync expected green.

## [2.4.1] — 2026-06-06 · compaction passes II–III

Maintenance/refactor pass — **zero behavior change** (validator-attested: skill-frontmatter, agent-frontmatter, markdown-link, check-registry, reference-compression, plugin-structure, count-sync, version-sync all exit 0; hook test suite 66/66). Skill semantics, hook wiring, agent roles, and flags are identical. Attacks the content pools v2.4.0 left untouched (`docs/`, `references/main.md`), plus changelog history and duplicated hook helpers.

**Tracked lines 54,803 → 42,301 (−12,502).**

- **`docs/` 91 → 14 files (11,408 → 1,854 lines).** Removed the uncited 51-file `docs/validation/v1.16.0/` snapshot (recoverable via `git tag validation-v1.16.0`) and archived design-process history across `consolidation/review-audit`, `integrations/harness-design`, `integrations/impeccable`, `security/containment` — keeping only runtime-cited references (`effectiveness-research.md`, `audit-spec.md`, `design-critic-upgrade.md`, `references-regrounded.md`, `detector-rebuild.md`, `blitz-surface-map.md`, the impeccable design pillar core + Apache-2.0 license/attribution). Every inbound link to a removed file rewritten in-commit.
- **`.review/` untracked + gitignored** — audit-skill generated output, not source (same category as the `.original` files v2.4.0 removed).
- **`counts.json` phrasing fix** — `canonical_phrasing.shared` now reads "12 shared protocol files".
- **`references/main.md` (12,718 → 12,708)** — collapsed two duplicated file-lock step-lists in `roadmap/references` to cite `session-lifecycle.md §File-Based Locking Protocol`. The hypothesized large de-boilerplating win did not materialize: the top reference files are dense skill-specific procedure protected by named-section SKILL.md contracts and the agent-prompt-payload invariant (intentional verbatim duplication), not boilerplate.
- **`agent-orchestration.md` (1,454 → 1,435)** — removed two HEARTBEAT/PARTIAL default blocks re-embedded in the boilerplate section, which already declared §3 canonical. No `_shared` file re-split.
- **`CHANGELOG.md` (870 → 201 lines, −87 KB)** — archived the 16 `1.x` releases (1.16.0 → 1.5.0) to `CHANGELOG-ARCHIVE.md` behind an "Older releases" pointer; kept `[Unreleased]`, the Release-Process header, and all `2.x` releases live so version-sync stays green.
- **`hooks/scripts/_lib/common.sh`** — hoisted the byte-identical `fail()` helper out of `agent-frontmatter-validate.sh` + `skill-frontmatter-validate.sh` (both already sourced common.sh). `find_project_root`/`block`/`validate_one`/`usage` left inline — not byte-identical across call sites (or semantically distinct from `blitz_find_root`). Hook-script count unchanged (38).

## [2.4.0] — 2026-06-06 · unification & slimming pass

Maintenance/refactor pass — **zero behavior change**. Reduces redundancy and lazy-loaded context across the suite. Skill semantics, hook wiring, agent roles, and flags are identical.

**`_shared/` protocols: 32 → 12 `.md` files** (+ `check-registry.json`). Fragmented single-concern protocols collapsed into cohesive docs so a skill loads one file per concern instead of many. All inbound cross-references rewritten mechanically; every linked anchor preserved:

- `terse-output.md` ← `verbose-progress.md` (canonical OUTPUT STYLE block untouched — validator-pinned).
- `agent-orchestration.md` ← `spawn-protocol`, `agent-prompt-boilerplate`, `agent-routing`, `agent-view-dispatch`, `workflow-dispatch`, `token-budget`.
- `session-lifecycle.md` ← `session-protocol`, `checkpoint-protocol`, `context-management`, `state-handoff`, `scheduling`.
- `sprint-contracts.md` ← `carry-forward-registry`, `story-frontmatter`, `definition-of-done`, `deviation-protocol`, `scope-limit-protocol`.
- `quality-engine.md` ← `check-registry.md`, `quality-matrix`, `shortcut-taxonomy`, `ratchet-protocol`, `deterministic-test-recipe` (the `check-registry.json` data file stays separate).
- `security.md` ← `threat-model`, `hook-trust`, `package-install-policy`.

> **Forking note:** if your fork references `skills/_shared/<old-name>.md` directly, repoint to the consolidated file above. Each consolidated file carries a top-of-file map listing what it absorbed; former section anchors are preserved.

**SKILL.md bodies de-boilerplated** — 11 oversized skills slimmed by 916 lines total (over-granular sub-phase numbering collapsed, prose tightened to terse-technical). Every distinct top-level Phase, command, safety block, and the verbatim OUTPUT STYLE line preserved.

**Cleanup** — dropped 17 tracked `*.original` compress backups (git history is the backup; pattern gitignored); fixed the retired `frontend-design-heuristics.md` link and the pre-existing CLAUDE.md 30-vs-32 shared-count drift.

No skills merged (quality surface + UX routers stay deliberately distinct per the `quality-engine.md` four-question test). Validators green: count-sync, version-sync, plugin-structure, skill/agent-frontmatter (OUTPUT STYLE hash resolves), markdown-link, check-registry, reference-compression.

## [2.3.5] — 2026-06-06 · critic-gemini stderr JSON fix

### Fixed
- **`critic-gemini.sh` stderr noise broke JSON parsing** (#17): line 146 captured gemini output with `2>&1`, merging the CLI's terminal-capability warnings ("True color (24-bit) support not detected", "Ripgrep is not available…") into the JSON on stdout, so `jq -e .` failed and the wrapper exited 1 — disabling the cross-model critic (gemini-only / dual-CMC modes). Now captures stderr to a tempfile (surfaced only on real invocation failure) and adds a line-based pre-JSON guard (`awk '/^[[:space:]]*\{/{f=1} f'`) as defense-in-depth for gemini-cli #21433 (startup messages leaking to stdout). Regression coverage: `hooks/tests/critic-gemini.bats` (5 tests, incl. brace-in-string non-truncation). Background: `docs/_research/2026-06-06_critic-gemini-stderr-json.md`.

## [2.3.4] — 2026-06-01 · argument-hint coverage + concision

### Fixed
- **argument-hint coverage**: added the field to the 7 arg-taking skills that lacked it (`audit`, `research`, `compress`, `sprint-dev`, `sprint-plan`, `sprint-review`, `ui-build`) — all 37 skills now show an autocomplete arg chip. Display-only field; no change to invocation or argument delivery.

### Changed
- **argument-hint concision**: trimmed the `-- <prose explanation>` tails from 15 hints (`review`, `browse`, `code-doctor`, `conform`, `dep-health`, `doc-gen`, `next`, `perf-profile`, `quality-metrics`, `roadmap`, `release`, `setup`, `ship`, `sprint`, `ui-audit`) to short chips, keeping every flag spelling. Aligns with the field's short-chip intent. Background: `docs/_research/2026-06-01_command-argument-hints.md`.

## [2.3.3] — 2026-06-01 · audit remediation + README rewrite

### Fixed
- **orchestrator boot summary**: removed unsupported `initialPrompt` frontmatter (silently ignored per the documented plugin-agent field allowlist) and folded the boot state-summary into the system-prompt body so it actually fires.
- **trigger collisions**: added reciprocal routing boundaries for `review`↔`sprint-review`, `ship`↔`release`, and the bare-`audit`/`security audit` overload (object-noun routing); secondary boundaries for `sprint`↔`implement`↔`sprint-dev`, `codebase-map`↔architect, `browse`↔`ui-audit`.
- **hook path robustness**: quoted all 38 `"${CLAUDE_PLUGIN_ROOT}"` command values in `hooks.json` (shell-form, install-paths-with-spaces safe); taught `scripts/validate-plugin-structure.sh` to strip the quotes when resolving.
- **version-gating**: surfaced the effective Claude Code minimum (`>=2.1.117`) in `plugin.json` description (no manifest `engines` field exists).
- **orphan agents**: documented `architect` + `doc-writer` as orchestrator-only freeform targets.
- de-orphaned `_shared/scheduling.md` (linked from `next` + `code-sweep`); removed unsupported `color` frontmatter from 4 agents; added worker-agent invocation markers (`reviewer`/`test-writer`/`doc-writer`); documented external deps (Playwright MCP, Gemini CLI).

### Changed
- **README**: full rewrite — corrected the ANSI Shadow ASCII banner; converted 4 ASCII diagrams to Mermaid (holistic-machine overview, the Blitz cycle, review/audit registry core, carry-forward lifecycle); corrected stale counts (shared protocols → 32, check-registry → 94 checks); dropped the nonexistent typed-agent-definitions section.

## [2.3.2] — 2026-05-31 · cohesion + count-drift cleanup

Plugin-wide cohesion pass: eliminated count/version drift, de-duplicated the routing surface, clarified maintenance-skill boundaries, and brought every SKILL.md body under 450 lines — without touching the holistic-machine contracts (orchestrator → skill → worktree-agent → registry-gated critic → disk-state). No skill merged, demoted, or deleted (all three overlap clusters resolved KEEP-SEPARATE), so this is a patch.

### Added
- **`.claude-plugin/counts.json`** — authoritative, filesystem-computed plugin inventory (skills, agents, shared protocol files, hook scripts/wired/sub-invoked/critic-spawned, events, detectors). Single source of truth for every prose count.
- **`scripts/check-count-sync.sh`** — recomputes counts from disk, asserts `counts.json` is current, and validates curated prose claims in `README.md` / `CLAUDE.md` / `plugin.json` / `marketplace.json`. Wired into `pre-commit-validate.sh` (blocks when a count-bearing doc is staged with drift). `--write` regenerates `counts.json`. Root-cause fix for the count drift `check-version-sync.sh` (semver-only) never caught.

### Changed
- **Count drift fixed** (`counts.json` truth): shared protocol files 29/30 → **32**; anti-shortcut detectors 19 → **20** (13 reject / 7 advisory); hook scripts 37 → **38** (35 event-wired, 2 sub-invoked, 1 critic-spawned); `skill-cross-references.md` `EXPECTED_FILES` off-by-one 7 → **6**.
- **Routing table de-duplicated** — `skills/ask` Phase 1 now reads `agents/orchestrator.md §2` as the canonical intent→skill map at runtime + a 6-row fallback; the divergent prose mirror (with its malformed `audit` row and stale `ship`/`migrate`/`/sprint cmd` slugs) is gone (123 → 107 lines).
- **Maintenance boundaries tightened** — reciprocal one-line statements added to `health` (read-only assert + runtime probes) and `conform` (`--fix` schema repair); `setup` (CLAUDE.md-rule conflicts) already orthogonal. No merge.
- **`implement` slimmed to pure dispatch** — re-declared sprint-dev flags + duplicated pre-flight removed; slug preserved (61 → 30 lines).
- **Conciseness pass** — 12 SKILL.md bodies relocated their largest non-startup blocks to `references/main.md` (verbatim, zero behavioral loss); all now ≤450 (was 450–496). `next` gained its first `references/main.md`.

### Removed
- **sprint-19 deprecation cutover finalized** — `completeness-gate` / `integration-check` standalone skill dirs were already removed; updated the live docs (`orchestrator §2`, `quality-matrix`) that still claimed "legacy slug still works" to reflect the completed sprint-20 cutover (use `/blitz:review --only completeness|wiring`). Historical validation/consolidation docs + CHANGELOG retain the old names by design. Fixed stale `det-01..19` → `det-01..20` range in `review`.

## [2.3.1] — 2026-05-31 · browse broken-wiring detection + interaction coverage

Ports the two functional (non-aesthetic) behaviors of v2.3.0's design-critic E2 live-navigation pattern into `/blitz:browse`. From research `docs/_research/2026-05-31_browse-live-navigation-e2.md` (R1 + R3); R2/R4/R5 deferred. Sprint 22.

### Added
- **Broken-wiring detection (R1)** — `skills/browse` Phase 3.5 / loop Phase 4.6: after each existing safe-allow-listed click (tabs / pagination / sort / accordion), a control that renders but produces no observable response (no a11y-tree change AND no route change AND no network request) is recorded as a `broken_wiring` finding — Warning, or Error when the inert control is a primary action. Couples the snapshot-diff with the network check to separate renders-but-inert from handler-fires-backend-404. False-positive guard for legitimately-inert clicks. New "Broken Wiring" report section + Error-Classification taxonomy row.
- **interaction_coverage schema (R3)** — additive per-page fields in `crawl-visited.json`: `interaction_coverage {safe_clicks, broken_wiring_checked, responsive_checked}` + `broken_wiring[]`. Non-breaking (existing readers unaffected). `responsive_checked` is a forward-compat placeholder for the deferred R2 opt-in responsive pass.

### Notes
- Rides **only** browse's existing safe-interaction allow-list — the 7 NON-NEGOTIABLE safety rules + "NEVER interact with" list are unchanged. No new tool grant (`browser_snapshot`/`browser_network_requests`/`browser_click` already loaded at Phase 1.2); `allowed-tools` frontmatter unchanged. `skills/browse/SKILL.md` 389/500 lines. Critic LGTM.

## [2.3.0] — 2026-05-31 · GAN-harness design-loop integration (E1–E5)

Closes the five deltas between blitz's design loop and the planner/generator/evaluator harness in [anthropic.com/engineering/harness-design-long-running-apps](https://www.anthropic.com/engineering/harness-design-long-running-apps). Blitz already had the architecture (sprint-plan → ui-build/sprint-dev → design-critic/critic); these are the deltas, not a rebuild. Specs: `docs/integrations/harness-design/`.

### Added
- **`skills/_shared/design-criteria.md`** — single-source 5-dimension design rubric, shared by the generator (steering) and evaluator (scoring). The criteria themselves steer the model off generic defaults before any evaluator cycle.
- **E1 criteria-as-steering** — `ui-build` Phase 3.0.1.1 carries the 5 dims ("museum quality") into generation, not just into the evaluator. Tone-conditional phrasing for informal tones.
- **E2 live-navigating evaluator** — `agents/design-critic.md` granted the Playwright navigation subset and navigates the live page before scoring (click primaries, exercise states, resize for responsive, read console). New `coverage_boundary` reply field; static-screenshot path retained as fallback (never silently passes interaction dims). `maxTurns` 15→30. `browser_run_code_unsafe`/`browser_evaluate` deliberately NOT granted (threat-model §5 posture).
- **E3 iterate + pivot** — `ui-build` Phase 5.4.2 flat-3 cap replaced with `ceiling = min(10, budget)`; refine-vs-pivot strategic decision after each evaluation (pivot space = the 13-tone menu).
- **E4 sprint-contract negotiation** — `sprint-dev` Phase 0.6: generator↔evaluator negotiate testable acceptance before code; persisted as co-owned `scope.acceptance`. Registered in `state-handoff.md`.
- **E5 capability-relative trigger** — `ui-build` `standard` tier evaluates only on edge-of-capability signals (novel aesthetic / interaction complexity / low generator confidence / deterministic-lane hits); `high` always evaluates. Re-examine per model release; cites the v1.16.0/cohesion/det-20 detector re-justification precedent.

### Changed
- `agents/design-critic.md` — "read screenshots, not source" → "read the rendered app, not the source" (input surface expands to live DOM; the source prohibition stands).

## [2.2.1] — 2026-05-30 · fix check-registry schema (v2.2.0 hotfix)

v2.2.0's LANE-1 re-laned 41 rows to `lane: semantic` but left `detection.type: command` and one `verdict_authority: reject` — which the `check-registry-validate` CI gate rejects (semantic rows must be `detection.type: semantic` + `verdict_authority: advisory`). The gate runs in CI only and was not run locally, so v2.2.0 shipped with a schema-invalid registry (red CI on `main`).

### Fixed
- `check-registry.json` — the 41 semantic design rows now carry `detection.type: "semantic"` (the `npx impeccable detect` command is retained on the row) and `verdict_authority: "advisory"` (`design-low-contrast` was `reject`). Registry passes `hooks/scripts/check-registry-validate.sh` (90 checks, derivation clean).
- `hooks/tests/design-pillar.bats` — added two guards that run the CI schema validator + assert every semantic design row is `type:semantic`/`advisory`, so this class of drift fails locally (suite 57→59).
- `.github/workflows/{ci,publish}.yml` — `actions/checkout` + `actions/setup-node` bumped `v4 → v5` (Node 24 compat; silences the Node 20 deprecation warning).

## [2.2.0] — 2026-05-30 · design-pillar reliability + precision hardening

Post-release hardening of the v2.1.0 design pillar. A validation pass found the absorption architecturally sound but with concrete reliability/precision gaps in the deterministic lane: an undeclared impeccable dependency that silently no-ops, 42 browser-rendered rows mislabeled `deterministic`, and regex rules that false-positive on the token definitions they protect. Fixed across five epics (`docs/integrations/impeccable/improvements/`), each gated by a new permanent test suite.

### Added
- `scripts/design/preflight.sh` — design-lane availability gate. Resolves impeccable **from the target project** (not the plugin; it's a browser/puppeteer-class dep), emits a machine-readable `DESIGN_LANE_STATUS` line, and fails **loud** (`DESIGN_LANE_UNAVAILABLE` + `npm i -D impeccable@2.3.2` hint) instead of silent-green when the semantic lane can't run. Exit 0 — the deterministic regex lane is never blocked.
- `scripts/detect-stack.sh` normalized `DESIGN_ADAPTER primary=… variant=… secondary=… incompat=… confidence=…` token — single parseable line consumers read instead of the prose block.
- 8 native blitz **deterministic** static rules (key-free, browser-free grep approximations of the impeccable slop tells): `bounce-easing-static`, `thin-border-wide-shadow-static`, `repeating-stripes-static`, `gradient-text-static`, `extreme-negative-tracking-static`, `tiny-text-static`, `all-caps-body-static`, `overused-font-static`.
- `check-registry.json` top-level `design.exclude` — token-definition exclusion set (file globs + content guards + line guards) applied to every deterministic design regex row before reporting; eliminates within-stack false positives on `@theme`/`tailwind.config`/`quasar.variables`/Vuetify-theme surfaces, comments, and SVG paint (measured 75%→0% FP on the raw-color-literal fixture).
- `hooks/tests/design-pillar.bats` — 22-test permanent gate: adapter-detection matrix, layer-gating selection harness, reconciliation suppression, FP exclusions, lane integrity, and the preflight loud-failure contract.

### Changed
- **41 vendored impeccable rows re-laned `deterministic` → `semantic`.** They are browser-rendered (require the impeccable package + a rendered DOM) — the deterministic tag was false. The genuinely deterministic design lane is now the blitz-authored grep rows only (`{ semantic: 41, deterministic: 19 }`; zero deterministic rows shell out to `npx`).
- **Gemini routing** — stripped impeccable's `--gpt --gemini` provider flags from all detector commands (the deterministic run is now key-free); the provider-gated tells route through `design-critic`'s gemini CLI, reusing the adversarial critic's `BLITZ_GEMINI_BIN`/`BLITZ_GEMINI_MODEL` env instead of a separate Gemini API key.
- `/blitz:review --only design` + `/blitz:audit --pillar design` — run the preflight first, parse the `DESIGN_ADAPTER` token + inclusion map, apply `design.exclude` + FP-verify before reporting.
- `scripts/maint/design/gen-design-rows.mjs` — dropped the silent `/tmp/impeccable-src` default (non-reproducible); the impeccable source path is now a required explicit arg.
- `skills/setup` + `skills/bootstrap` recommend `npm i -D impeccable@2.3.2` to the **target project** (the plugin never installs it).

### Removed
- 5 near-duplicate color rules (`tw-arbitrary-color`, `md3-role-conformance`, `vuetify-hardcoded-color`, `quasar-inline-hex`, `quasar-color-outside-brand`) folded into a single consolidated `design-raw-color-literal` carrying per-adapter messaging (`perAdapter`) + the `*.html` coverage. Design rows 57→60 (−5 color, +8 static).

### Fixed
- `installer/install.sh` one-line installer + `installer/src/index.js` docs link — corrected stale `lasswellt/blitz` → `lasswellt/blitz-cc` (the one-liner 404'd as written; the live remote/npm/homepage were already `blitz-cc`).
- `hooks/tests/_helpers.bash` — `fake_tool_input`/`fake_edit_input` were missing `tool_name`, so `block-test-deletion.sh` (which dispatches on it) fell through to allow instead of block — two long-standing test failures. Full `hooks/tests` suite now 57/57.

## [2.1.0] — 2026-05-30 · framework-adaptive design pillar (impeccable absorption)

Absorbed `pbakaus/impeccable@2.3.2` (Apache-2.0) as a **framework-adaptive design pillar**: a normalized 7-facet design model + pluggable adapters (Tailwind v4 · Tailwind+MD3 · Vuetify v4/v3/v0 · Quasar 2) that detect the project's UI stack and adapt guidance + conformance to it. Specs in `docs/integrations/impeccable/`; epics E0→E6 (`SYNTHESIS.md`). The universal AI-slop detection runs on any stack; per-adapter conformance fires only for the detected stack (no cross-stack false positives).

### Added
- `docs/integrations/impeccable/` — 8 spec docs (normalized-model, adapter-detection, framework-profiles, detector-rebuild, references-regrounded, migration-spec, ATTRIBUTION, SYNTHESIS) + vendored Apache-2.0 `LICENSE-APACHE-2.0.txt`.
- `check-registry.json` `design` pillar — **57 rows** (39 Layer-0 universal slop · 5 Layer-1 token-discipline · 13 Layer-2 adapter conformance), tagged by `layer`/`adapter` with per-adapter `reconciliation`; registry now 87 checks. Vendored from impeccable@2.3.2, re-grounded (Apache-2.0).
- `scripts/detect-stack.sh` Adapter Stack selector — primary + variant (Vuetify v3/v4/v0, Tailwind v3/v4, tailwind-md3) + secondary + incompatibility; component framework wins over Tailwind.
- `/blitz:review --only design` (precision) + `/blitz:audit --pillar design` (recall) + `design-critic` as the design pillar's semantic/vision lane. Deterministic detection shells out to `npx impeccable detect`.
- `scripts/maint/design/gen-design-rows.mjs` — idempotent registry-row generator (re-runnable against an impeccable checkout).

### Changed
- **Repository renamed** `lasswellt/cc-plugin-suite` → `lasswellt/blitz-cc` (matches the `blitz-cc` npm package). GitHub redirects the old URL; plugin-manifest `homepage`/`repository` + installer URLs updated to the new slug. The legacy `cc-plugin-suite@cc-plugin-suite` plugin-enablement key is retained for backward-compatibility.
- `ui-build` / `design-extract` / `ui-audit` made adapter-aware; `design-extract` DESIGN.md template gains a `## Stack` section; `quality-matrix` + orchestrator §2 route the design pillar.

### Removed
- `skills/_shared/frontend-design-heuristics.md` (122 lines) — superseded by the design pillar (normalized-model + `references-regrounded.md` §8.1 + the Layer-0 detector). Coverage proven in `migration-spec.md` §2; consumers redirected; `CLAUDE.md` reference updated.

## [2.0.0] — 2026-05-29 · review/audit consolidation (sprints 18–20)

Collapsed the 7-skill review/audit/quality surface into **2 entry points over a shared check registry**, grounded in the verified research in `docs/consolidation/review-audit/`.

### Added
- `skills/_shared/check-registry.json` (schema `blitz-check-registry/2.0`) + `check-registry.md` — single source of truth for every review/audit check: `lane` (deterministic|semantic), `verdict_authority` (reject|advisory, derived), `base_confidence`, `detection.{type,command}`, provenance. 30 checks (20 detectors + 5 semantic pillars + O2/O3/fw).
- `hooks/scripts/check-registry-validate.sh` — schema lint (verdict-authority derivation invariant + detection presence/type); wired into `pre-commit-validate.sh`.
- `/blitz:review` — consolidated **precision** front-door (two detection lanes, confidence gate + reject-bypass, FP-verify, `--only completeness|wiring|framework|full`).
- `/blitz:audit` — consolidated **recall** entry point with net-new flaw-finding: deterministic lane, Multi-Review aggregation (≥2 independent agreers → high confidence), adversarial FP-verify panel, and `coverage_boundary` recall instrumentation.

### Changed
- `agents/critic.md` — verdict-flip asymmetry (ground-truth → REJECT; advisory → annotate-only), reject-bypass of the confidence gate, FP-verify substep, principled CMC routing, registry-driven §2.1. Detector count reconciled to **20 catalogued (13 reject, 7 advisory)**.
- `agents/research-critic.md` — §2.5 claim-grounding promoted to a graded gate, `UNVERIFIED` first-class verdict, refuse-without-evidence for `scope:` claims, carry-forward citation-drift re-verification, corrected 4-way-taxonomy attribution.
- `shortcut-taxonomy.md` → human-readable view of the registry; `quality-matrix.md` rewritten for the 2-entry-point model.

### Removed (BREAKING)
- `skills/completeness-gate/` and `skills/integration-check/` — folded into `/blitz:review --only completeness` and `/blitz:review --only wiring`. Deprecation shims (sprint-19) removed in the sprint-20 cutover.
- `skills/codebase-audit/` — **renamed** to `skills/audit/` (the engine; `/blitz:audit` is the entry point). All ~50 references migrated. Skill count 39 → 37.


## Older releases

1.x and earlier moved to [CHANGELOG-ARCHIVE.md](CHANGELOG-ARCHIVE.md).
