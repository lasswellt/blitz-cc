---
citations:
  - url: "https://eslint.org/docs/v9.x/use/suppressions"
    title: "ESLint bulk suppressions"
    pub_date: "2025-04"
    fetched_ts: null
    claimed_span: "--suppress-all, --suppress-rule, --suppressions-location, --prune-suppressions; eslint-suppressions.json committed"
    status: NOT_FETCHED
  - url: "https://eslint.org/blog/2025/04/introducing-bulk-suppressions/"
    title: "Introducing bulk suppressions"
    pub_date: "2025-04"
    fetched_ts: null
    claimed_span: "bulk suppressions announcement"
    status: NOT_FETCHED
  - url: "https://eslint.vuejs.org/rules/no-restricted-html-elements"
    title: "vue/no-restricted-html-elements"
    pub_date: "2025"
    fetched_ts: null
    claimed_span: "forbid tags with {element, message} pointing to a replacement component"
    status: NOT_FETCHED
  - url: "https://eslint.vuejs.org/rules/no-restricted-syntax"
    title: "vue/no-restricted-syntax"
    pub_date: "2025"
    fetched_ts: null
    claimed_span: "core no-restricted-syntax selectors applied to the template AST"
    status: NOT_FETCHED
  - url: "https://stylelint.io/user-guide/rules/color-no-hex"
    title: "stylelint color-no-hex"
    pub_date: "2025"
    fetched_ts: null
    claimed_span: "flags hex colors; ignoreFunctions option"
    status: NOT_FETCHED
  - url: "https://unpkg.com/stylelint-declaration-strict-value@1.11.1/README.md"
    title: "stylelint-declaration-strict-value README"
    pub_date: "2025"
    fetched_ts: null
    claimed_span: "property regex, ignoreValues, ignoreVariables, ignoreFunctions"
    status: NOT_FETCHED
  - url: "https://phenomnomnominal.github.io/betterer/docs/results-file"
    title: "Betterer results file"
    pub_date: "2025"
    fetched_ts: null
    claimed_span: ".betterer.results snapshot; improvement rewrites baseline"
    status: NOT_FETCHED
  - url: "https://raw.githubusercontent.com/sindresorhus/eslint-plugin-unicorn/HEAD/docs/rules/expiring-todo-comments.md"
    title: "unicorn/expiring-todo-comments"
    pub_date: "2025"
    fetched_ts: null
    claimed_span: "TODOs with dates/conditions that fail once expired"
    status: NOT_FETCHED
  - url: "https://docs.github.com/en/code-security/reference/code-scanning/sarif-files/sarif-support"
    title: "SARIF support for code scanning"
    pub_date: "2026"
    fetched_ts: null
    claimed_span: "partialFingerprints.primaryLocationLineHash; missing fingerprints cause duplicate alerts"
    status: NOT_FETCHED
  - url: "https://docs.gitlab.com/ee/user/application_security/detect/vulnerability_deduplication.html"
    title: "GitLab vulnerability deduplication"
    pub_date: "2026"
    fetched_ts: null
    claimed_span: "location-based fingerprints make moved code look new"
    status: NOT_FETCHED
  - url: "https://www.notion.com/blog/how-we-evolved-our-code-notions-ratcheting-system-using-custom-eslint-rules"
    title: "Notion ratcheting system"
    pub_date: "2025"
    fetched_ts: null
    claimed_span: "per-rule, per-file error-count ratchet; later eslint-seatbelt"
    status: NOT_FETCHED
  - url: "https://understandingdata.com/posts/early-linting-prevents-ratcheting/"
    title: "Early linting prevents ratcheting"
    pub_date: "2025"
    fetched_ts: null
    claimed_span: "static ratchet blocks new instances but adds no pressure to remove existing ones"
    status: NOT_FETCHED
  - url: "https://arxiv.org/html/2601.19239v1"
    title: "Project-scale LLM vulnerability detection"
    pub_date: "2026-01"
    fetched_ts: null
    claimed_span: "best detector averaged 85.3% false discovery rate"
    status: NOT_FETCHED
  - url: "https://arxiv.org/abs/2601.18844"
    title: "LLM filtering of static-analysis alarms (Tencent)"
    pub_date: "2026-01"
    fetched_ts: null
    claimed_span: "hybrid LLM + static analysis removed ~94-98% of false positives; cost as low as $0.0011-$0.12 per alarm"
    status: NOT_FETCHED
  - url: "https://pydevtools.com/handbook/how-to/how-to-stop-ai-agents-from-bypassing-pre-commit-hooks/"
    title: "Stop AI agents bypassing pre-commit hooks"
    pub_date: "2026"
    fetched_ts: null
    claimed_span: "layered CLAUDE.md + deny + hook + CI; CI re-run is the backstop"
    status: NOT_FETCHED
  - url: "https://web.archive.org/web/20260616/https://danmall.com/posts/in-search-of-a-better-design-system-metric-than-adoption/"
    title: "A better design system metric than adoption (archived; live URL 404 on 2026-11-29)"
    pub_date: "2025"
    fetched_ts: null
    claimed_span: "adoption rate is a lagging indicator"
    status: UNKNOWN
  - url: "https://github.com/alstr/todo-to-issue-action"
    title: "todo-to-issue-action"
    pub_date: "2026"
    fetched_ts: null
    claimed_span: "converts TODO comments to issues; closing on removal is optional (CLOSE_ISSUES, default false)"
    status: NOT_FETCHED
---

# Research: Audit and drift tracker for blitz

**Date**: 2026-11-29
**Type**: Feature Investigation
**Status**: Complete
**Stack**: blitz plugin (bash, jq, markdown skills, bats); target projects Vue 3 / Nuxt / TypeScript / pnpm monorepos (reference case: membrik)

---

## Summary

Membrik's 2026-11-17 full audit (`~/Projects/membrik/docs/reviews/2026-11-17_full-audit/REPORT.md`) found 1,096 distinct defects, all 81 Highs confirmed by refuters. It cost about $1,130 of Fable usage and reached 107 of 439 units. It read 29 of the ~2,850 `apps/web` files, so it says almost nothing about CSS, token or component misuse: only 2 findings are `ui-convention`. That evidence is in the page audit's static design-drift inventory (`docs/qa/demo-walkthrough-2026-11/design-drift-inventory.{md,json}`): 983 bare hex literals, 1,048 hand-rolled cards, 1,136 raw text buttons, 528 native form controls, 154 terminology hits. Membrik already has `lint:hex`, `lint:tokens` and `lint:ui`, but only `lint-color-tokens --strict` runs in CI. Blitz already has the pieces in thin form: a global `ratchet.json`, registry rows for raw color/radius/spacing, a TODO grep, and audit findings that are thrown away after each run. **Recommendation:** build a deterministic drift tracker first: a tracked findings ledger with stable fingerprints, per-file per-category ratchets, data-only project config, an advisory edit-time hook, and CI wiring. The resumable full-audit machinery (file ledger, tiers, lanes, budget meter) comes later as an `audit --deep` mode.

---

## Research Questions

### Q1: What does blitz already have for audits, drift and TODOs?
**Answer**: `skills/_shared/check-registry.json` holds executable detection with rows `design-raw-color-literal` (:2701), `design-raw-radius` (:2747) and `design-raw-spacing` (:2786). There are no rows for raw `<button>/<input>/<table>`, hand-rolled card/modal, inline SVG icons, undefined tokens or terminology. `docs/sweeps/ratchet.json` (tracked, `skills/_shared/quality.reference.md:168`, schema `blitz-ratchet/1.0` :189) has global metrics only, including `todo_count` (:178). `/blitz:todo check` greps `TODO|FIXME|HACK|XXX` (`skills/todo/SKILL.md:55`). `/blitz:audit` writes findings to a run dir and a report under gitignored `docs/audits/` (`.gitignore:35`), with no stable ids and no reconcile against earlier runs. `block-as-any-insertion.sh` and `post-edit-typecheck-block.sh` are the precedents for insertion-only and baseline-ratchet edit hooks.

### Q2: Which parts of membrik's full-audit machinery are generic?
**Answer**: Generic: the file ledger built from `git ls-files`, the unit claim/complete/reset-stale state machine, tiers T1/T2/T3, `findings.jsonl` with ids and lifecycle, the refute phase, reconcile (`new|recurring|regression|ruled`), lanes, the spend meter, and the closed-book rule. Membrik-specific: the `@mbk/ui` catalog extractor, the Firebase actions/rules/endpoints/triggers ledgers, the domain-to-unit map. The tooling is Node (`scripts/review/*.mjs`, 1,610 lines by `wc -l`). Blitz scripts are bash and jq, so a port is a rewrite.

### Q3: How should findings get stable ids across runs?
**Answer**: Don't key on line number. Line-location fingerprints shift when code moves (GitLab dedup docs, for third-party SARIF; GitLab's own scope-offset signatures survive moves), and GitHub code scanning dedups on `partialFingerprints.primaryLocationLineHash`, a hash of the line's content context, not its number. Use `sha256(check_id + normalized_path + normalized_snippet + occurrence_index)`, with whitespace collapsed and comments stripped. Once ids are stable, the lifecycle (`open → fixed`, `fixed → regression`, `ruled`) and membrik's reconcile labels can be computed instead of judged by an LLM.

### Q4: Do ratchets drive counts down or freeze them?
**Answer**: The evidence is split. Notion's per-rule, per-file ratchet (later eslint-seatbelt) is reported as working for codemodding patterns out. A critique notes that a ratchet lets existing violations stand, so debt keeps accumulating in files nobody touches. Membrik shows the failure mode: `lint-hex.mjs` header says "exits 0 ALWAYS (informational ratchet for now)" and it never reached CI. Per-file counts plus a "touch it, don't raise it" rule plus burn-down plans that lower `max_allowed` do drive counts down. A global count alone does not.

### Q5: Edit-time prevention vs CI: which stops drift?
**Answer**: Both, in layers. Hooks only cover Claude Code sessions and can be bypassed (env-var skips, other agents). The CI re-run is the only gate nothing can skip (pydevtools handbook). In membrik the gates existed and drift still grew, because the gates were not in CI. The edit hook gives the agent cheap early feedback. CI is the enforcement.

### Q6: How do page audits feed the same tracker?
**Answer**: `/blitz:ui-audit` and `/blitz:browse` classify findings (Critical/Error/Warning, invariant violations) but keep them in their own outputs. Fingerprint those as `check_id + route + selector-or-label`. Membrik's `issues.jsonl` (93 rows, labels `functional` 56, `S2` 52, `S3` 38 by Counter over `labels`) and the drift inventory's `{category, file, line, snippet}` rows map directly onto ledger rows through an import command.

### Q7: How should TODOs be tracked without producing noise?
**Answer**: Bare TODOs go stale (Atomic Object essay; the TDCleaner study). Expiring forms (`unicorn/expiring-todo-comments`) and TODO-to-issue tools tie each one to an owner or a date. For blitz: a TODO must be `TODO(#<issue>|<BACKLOG id>|YYYY-MM-DD)`. Untracked ones count toward the `todo` drift category, and expired ones are reported as findings. Membrik has 322 `TODO|FIXME` hits in `.ts/.vue` under `apps backend packages` (grep, `node_modules` excluded).

---

## Findings

### Membrik audit: what it shows

- **Cost and coverage:** reached 107/439 units. Fable limit hit at ~$560 and ~$1,130. 464M cache-read tokens in the orchestrator from one 65-tick session (prompt §Budget). The prompt's fixes are a fresh Sonnet session per tick, reviewer replies capped at three lines, a narrow reviewer tool set, and model lanes by tier. Blitz should copy these when it builds `--deep`.
- **Quality:** 81/81 distinct Highs confirmed, about 40% by execution. In the random sample of 109 Mediums and Lows, refuters refuted none (REPORT §Verification). That contrasts with the high false-discovery rates measured for project-scale vuln detectors (arXiv 2601.19239: 85.3% sampled FDR, the lowest C/C++ tool average in Table V). Membrik's evidence standard (quoted evidence, failure scenario, refute pass) is what made the difference, so it belongs in blitz's audit regardless.
- **Gaps the report names** (§What the existing gates catch): a non-seed writer per read collection, writer shape parses with its own read schema, declared index per scheduled query, a rules deny test per callable-written collection, and `lint:ui` in CI. These are project-specific checks. Blitz's part is a place to register them (registry rows with `detection.type: command`) and to ratchet them.

### Page audit and design-drift inventory: the CSS and token evidence

Counts from `design-drift-inventory.md` §7 and a category Counter over the JSON:

| Category | Count | Files | Remediation lane |
|---|---|---|---|
| Bare hex colours | 983 | 274 | token swap; 515 exact-token, 87 nearest, 381 need a design pick |
| Sanctioned `var(--x, #hex)` fallbacks | 4,174 | — | not defects; earlier counts that included these overstated drift (§1.2: "218 view files" vs real 89) |
| Hand-rolled cards | 1,048 | 385 | wrap in Card / KPI card / EmptyState |
| Raw text buttons (in DS-importing files) | 401 plain + 256 composite | 183 / 146 | substitute Button |
| Raw text buttons (no DS import) | 479 | 212 | import + substitute |
| Native form controls | 528 | 186 | FormInput/FormSelect/... |
| Hand-rolled dialogs | 4 | 4 | Modal |
| Terminology drift | 154 | 56 | copy decision first |
| Unlabelled icon buttons | 2 | 2 | a11y |

Lessons that carry over to blitz:
- **Sanctioned-exception handling decides whether people trust the numbers.** The scanner splits real defects from sanctioned var() fallbacks, email inline, brand assets and data URIs. A tracker without an `allow` list inflates counts four to five times and gets ignored.
- **Region awareness:** `lint-hex` reads `<style>` only and misses 124 script-region and 12 template `fill=/stroke=` literals. ESLint doesn't see `<style>`, and stylelint doesn't see script. The tracker needs a region-aware SFC scan or both linters.
- **The gate output never reached anyone:** the design-compliance page fetches `/audit-results/latest.json`, which no deploy publishes, and its token suggestion map was stale. A tracker has to own its data and render it in one place.
- **Remediation lanes order the work:** mechanical exact-match swaps first, then wraps, then migrations, then design-pick rows after one palette ruling. That maps onto ratchet burn-down plans.

### Tooling to delegate to (when the project has it)

- CSS: `stylelint` `color-no-hex` with `ignoreFunctions: ["var"]`, and `stylelint-declaration-strict-value` for `/color$/`, `fill`, `stroke` with `ignoreValues`/`ignoreFunctions`. SFC support needs `customSyntax: postcss-html`. Whether strict-value works in SFC `<style>` blocks is untested.
- Templates: `vue/no-restricted-html-elements` with `{element: "button", message: "Use <Button> from @mbk/ui"}` handles raw controls declaratively. `vue/no-restricted-syntax` handles AST selectors.
- Ratchets: ESLint bulk suppressions (`eslint-suppressions.json`, `--suppress-all`, `--prune-suppressions`) and Betterer (`.betterer.results`). Both are per-project and per-linter. Blitz's ledger aggregates across linters, regex rows and LLM findings, which none of these do.
- Token-specific linters exist (Mozilla `use-design-tokens`, Atlassian `ensure-design-token-usage`, `stylelint-design-token-guard`). They prove the pattern, but each is tied to its own token system.

### Blitz integration points (codebase-analyst, cites verified)

- Ledger writer: new `scripts/findings.sh`, mirroring `scripts/tasks.sh`, plus `findings-guard.sh`, mirroring `tasks-guard.sh`, so skills cannot hand-edit the jsonl.
- Location: tracked `docs/sweeps/findings.jsonl` next to `docs/sweeps/ratchet.json`. Run-scoped resumable state stays gitignored (`docs/audits/<run>/` or `.cc-sessions/audit/`).
- Writers: audit (Phase 2 aggregation), check (§4.1 ratchet: marks `fixed`/`regression`), ui-audit, browse, todo. Readers: next (a state row for open regressions), plan, learn.
- Edit hook: append `post-edit-drift.sh` to the PostToolUse `Write|Edit` chain in `hooks/hooks.json`. It runs only deterministic registry rows on the edited file, compares against that file's baseline, emits advisory `additionalContext`, and exits 2 only for categories configured `block`. Follow `.claude/rules/hooks.md`: kill switch, fail-open, capped echo, bats test, README row.
- Config: no per-project file covers the DS package, token files or exceptions. `.blitz-toolchain.json` is deliberately restricted (`scripts/toolchain.sh:29`). Add data-only `.blitz-drift.json` (no commands; `security.reference.md` forbids parse-execute of project config), scaffolded by `/blitz:doctor` or extracted from DESIGN.md by `/blitz:ui-build`.

---

## Compatibility Analysis

### Stack Compatibility

| Aspect | Status | Notes |
|---|---|---|
| Plugin language | Compatible | bash + jq; fingerprint via `sha256sum`; no Node dependency in blitz |
| Target framework | Compatible | regex rows work anywhere; Vue SFC region split is a small awk pass; delegated linters optional |
| Ratchet schema | Requires migration | `blitz-ratchet/1.0` is global-only; add `drift` section as 1.1, `check` migrates 1.0 in place |
| Registry | Compatible | new rows under the design pillar; `check-registry-validate.sh` recomputes `detector_count` |
| Skill size caps | Constrained | audit SKILL.md 254 lines; detail goes to `references/ledger.md` |
| Worktrees / merges | Risk | tracked jsonl conflicts across parallel builds; sorted, id-keyed, `findings.sh merge` |

### Integration Complexity

- **Effort estimate**: High overall (3–4 plans); phase 1 Medium.
- **Files affected**: about 10–14 new and 12–15 changed (codebase-analyst estimate from the integration map above): `scripts/findings.sh`, `hooks/scripts/{post-edit-drift,findings-guard}.sh`, `templates/drift.default.json`, registry rows, `skills/{audit,check,todo,ui-audit,browse,doctor}`, `skills/_shared/{loop.md,quality.reference.md}`, `hooks/hooks.json`, `hooks/scripts/README.md`, bats tests, `scripts/ci-local.sh`.
- **Breaking changes**: No. Ratchet 1.1 is additive, and the hook is advisory by default.
- **Migration path**: `findings.sh import` seeds the ledger from an existing scan (membrik's `design-drift-inventory.json`, `issues.jsonl`, audit `findings.jsonl`) so the baseline is not empty on day one.

---

## Recommendation

### Decision

Build a **deterministic drift tracker** in blitz now. Defer porting the full LLM audit machinery. Four parts, in order:

1. **Findings ledger:** `docs/sweeps/findings.jsonl`, written only by `scripts/findings.sh` (`add|import|reconcile|status|rule|merge`). Ids are content fingerprints. Lifecycle is `open|fixed|regression|ruled`. Every audit, check, ui-audit, browse and todo run reconciles against it.
2. **Per-file, per-category drift ratchet:** ratchet `blitz-ratchet/1.1` gains `drift.<category>.{total,by_file,max_allowed,mode: advisory|ratchet|block}` for `hex`, `undefined-token`, `raw-control`, `hand-rolled-card`, `hand-rolled-modal`, `inline-svg-icon`, `terminology` and `todo` (untracked or expired). New registry rows provide detection. Rows delegate to the project's stylelint/ESLint output when `.blitz-drift.json` names it, and fall back to region-aware regex otherwise. `check` fails when any file's count rises.
3. **Prevention:** advisory `post-edit-drift.sh` on Write|Edit, insertion-only. `/blitz:doctor` wires the project's drift lint scripts into CI, the step membrik skipped.
4. **Later, `audit --deep`:** resumable file ledger, tiers, two passes on T1, refute Highs, closed-book reconcile, Sonnet orchestrator with a fresh session per tick, and model lanes. Its own plan, after 1–3 ship.

### Rationale

- The CSS and token problem shows up in deterministic scans (983 hex, 1,048 cards, 1,136 raw buttons). It needs no LLM, and the $1,130 LLM audit never reached it.
- Membrik already had the gates. Drift grew because they were informational and outside CI, and nothing tracked counts per file. The fix is tracking plus enforcement, not more detection.
- Stable fingerprints make reconcile (new/recurring/regression) mechanical. Membrik's Phase 5 needed a Sonnet reviewer per batch to do it by text search.
- One ledger across sources (registry rows, linters, ui-audit, browse, todo, audit) gives a single burn-down. Betterer and ESLint suppressions each cover one tool.
- Per-file ratchets plus burn-down plans answer the "ratchets ossify" critique. A global count alone is the failure mode seen in membrik.

### Comparison Matrix

| Criteria | A: Port membrik full-audit | B: Drift tracker + ledger (rec.) | C: Delegate to project linters only |
|---|---|---|---|
| Catches CSS/token/raw-control drift | Only if frontend reached (it wasn't) | Yes, every edit and check | Yes, if configured |
| Cost per run | High (~$1,000+/week Fable) | Near zero (bash/jq) | Zero |
| Cross-run tracking / regression | Yes (reconcile by LLM) | Yes (fingerprint) | Per-tool only |
| Covers page-audit + LLM findings | Partly | Yes (import/add) | No |
| Works without project lint setup | Yes | Yes (regex fallback) | No |
| Integration effort | High | Medium (phase 1–3) | Low |
| **Overall** | Later, as `audit --deep` | **Recommended** | Use as a source inside B |

---

## Implementation Sketch

### Step 1: `scripts/findings.sh` and the ledger

Row shape (one JSON object per line, sorted by `id`):

```json
{"id":"F-3f9a2c1d","check":"design-raw-color-literal","category":"hex","path":"apps/web/src/views/auth/Login.vue","line":42,"region":"style","snippet":"color: #c04333;","severity":"low","source":"registry","status":"open","reconcile":"new","first_seen":"2026-11-29","last_seen":"2026-11-29","ruling":null}
```

```bash
# fingerprint: content, not line number
fp() { printf '%s\0%s\0%s\0%s' "$1" "$2" "$(printf '%s' "$3" | tr -s '[:space:]' ' ')" "$4" | sha256sum | cut -c1-8; }
scripts/findings.sh add --source registry --rows "$RUN/hits.jsonl"     # upsert, sets reconcile
scripts/findings.sh reconcile --source registry --seen "$RUN/hits.jsonl"  # absent open → fixed; present fixed → regression
scripts/findings.sh rule --id F-3f9a2c1d --note "brand asset, DESIGN.md §3"
scripts/findings.sh import --format drift-inventory design-drift-inventory.json
scripts/findings.sh status --by category
```

Add `findings-guard.sh` (PreToolUse Write|Edit deny on `docs/sweeps/findings.jsonl`), a row in the `loop.md` artifact table, and bats tests.

### Step 2: registry rows, `.blitz-drift.json`, ratchet 1.1

```json
{
  "ds_package": "@mbk/ui",
  "components": {"button": "Button", "input": "FormInput", "select": "FormSelect", "textarea": "FormTextarea", "table": "DataTable", "dialog": "Modal"},
  "token_files": ["packages/ui/src/styles/tokens.css"],
  "allow": [{"category": "hex", "pattern": "var\\(--[a-z0-9-]+, *#"}, {"path": "**/email/**"}],
  "terminology": {"Sign In": "sign in", "Groups": "Spaces"},
  "linters": {"hex": "stylelint", "raw-control": "eslint"},
  "modes": {"hex": "ratchet", "raw-control": "ratchet", "todo": "advisory"}
}
```

New registry rows: `design-raw-control`, `design-hand-rolled-card`, `design-hand-rolled-modal`, `design-inline-svg-icon`, `design-undefined-token`, `copy-terminology-drift`, `todo-untracked`, `todo-expired`. Each reads `.blitz-drift.json`; none holds a command from project config. `check` §4.1 writes `drift.*.by_file` and fails on any per-file increase.

### Step 3: edit hook and CI wiring

`hooks/scripts/post-edit-drift.sh`: source `_lib/common.sh`, `blitz_extract file_path`, skip unless the extension is in `{vue,ts,tsx,css,scss}` and the file is not allow-listed. Run the drift rows on that file only, compare against `ratchet.json` `by_file`, and print at most 5 lines of `additionalContext`. Exit 2 only for `mode: block`. Kill switch `BLITZ_DISABLE_DRIFT_HOOK=1`. `/blitz:doctor` adds the project's drift lint commands to the generated `blitz-check.yml` and reports gates that exist but are absent from CI.

### Step 4: wire skills

- `todo check`: write untracked and expired TODOs to the ledger (`category: todo`), and require `TODO(#N|B-NN|YYYY-MM-DD)`.
- `ui-audit` / `browse`: `findings.sh add --source page` with fingerprint `check + route + selector`.
- `audit`: aggregate into the ledger, and require Phase 0 reconcile against it (replacing the date-based prior-audit lookup).
- `next`: a state row "open regressions in findings.jsonl → build fix".

### Configuration Changes

- `templates/drift.default.json` (new), copied by doctor.
- `docs/sweeps/ratchet.json`: `$schema` → `blitz-ratchet/1.1` (check migrates).
- `hooks/hooks.json`: one PostToolUse entry and one PreToolUse guard entry.
- Version bump through `scripts/check-version-sync.sh`. No new skill, so `gen-catalog.sh` is untouched.

---

## Risks

| Risk | Likelihood | Impact | Mitigation |
|---|---|---|---|
| Regex rows false-positive (sanctioned fallbacks, composite buttons) and the counts get ignored | High | High | `allow` list from day one; region-aware SFC scan; `mode: advisory` until a project tunes it; prefer delegated linters |
| Tracked jsonl merge conflicts across parallel worktrees | Medium | Medium | sorted id-keyed rows; `findings.sh merge` as git merge driver; only `check`/`audit` write on main |
| Hook latency on every Write/Edit (chain already has 5 hooks) | Medium | Low | single-file scan, extension filter, timeout, fail-open |
| Ratchet freezes debt instead of reducing it | Medium | Medium | per-file counts plus burn-down plans that lower `max_allowed`; `next` surfaces top drift files |
| Fingerprint churn when snippets are reformatted | Medium | Low | whitespace/comment normalization; reconcile keeps `fixed` rows 30 days so a reformat reads as a regression pair you can review, not silent loss |
| Ledger grows unbounded | Low | Low | `fixed` rows older than N days compacted into `history` counts |

### Open Questions

- Should `raw-control` and `hex` default to `ratchet` or `advisory` in a project with no `.blitz-drift.json`? This proposal says advisory.
- Does `stylelint-declaration-strict-value` work on SFC `<style>` via `postcss-html`? Untested.
- Should membrik's existing `findings.jsonl` (1,380 rows) be imported, or only its open Medium+ rows? This touches the "closed book" principle of a future `--deep` run, which would then read prior findings only at reconcile.
- `eslint-plugin-vuejs-accessibility`, `tailwindcss/no-arbitrary-value` and `leasot` were not researched (retrieval search budget spent).

---

## Dissent / Contradictory Evidence

- **Ratchets may freeze debt rather than reduce it** (understandingdata.com: existing violations stand and debt accumulates in untouched files), against Notion's reported success. Membrik's informational `lint-hex` supports the critique. The recommendation depends on per-file ratchets plus active burn-down, which is unproven at blitz scale.
- **LLM audit value is disputed.** Independent work measured an 85.3% sampled false-discovery rate even for the lowest-FDR C/C++ detector (arXiv 2601.19239, Table V). LLM alarm triage only reaches 94–98% false-positive removal when combined with static analysis (arXiv 2601.18844). Membrik's refuters refuted none of 81 Highs or the 109 sampled lower findings. The two can both hold: membrik's evidence-plus-refute protocol is unusually strict. That argues for keeping refute when `--deep` is built, not for skipping LLM audits.
- **Edit-time hooks are bypassable** (env-var skips, non-Claude agents). Hence CI wiring is part of the decision, not optional.
- **Adoption metrics mislead** (Dan Mall, archived copy; live page 404). A DS-import count says little. The tracker counts raw elements and hand-rolled patterns, the inverse signal, and leaves "adoption %" out.
- **Retrieval coverage was thin:** both web agents worked from search snippets with zero page fetches. Every external citation is `NOT_FETCHED`.

---

## Citation Health

research-critic, 2026-11-29: verdict CITATIONS_MISSING (1 dead URL). The dead URL was swapped for its Wayback copy and the four overstated claims were reworded to match their sources. The critic has not been re-run since the fix.

| URL | Status | Note |
|---|---|---|
| eslint.org suppressions docs + blog | LIVE | flags and file name confirmed |
| eslint.vuejs.org no-restricted-html-elements / no-restricted-syntax | LIVE | confirmed |
| stylelint color-no-hex | LIVE | `ignoreFunctions` confirmed |
| stylelint-declaration-strict-value README | LIVE | options confirmed |
| betterer results-file | LIVE | confirmed |
| unicorn expiring-todo-comments | LIVE | date check needs `checkDates: true` |
| GitHub SARIF support | LIVE | confirmed |
| GitLab dedup | LIVE | partial: applies to third-party SARIF |
| Notion ratchet | LIVE | confirmed |
| understandingdata.com | LIVE | partial: reworded |
| arXiv 2601.19239 | LIVE | partial: scope narrowed |
| arXiv 2601.18844 | LIVE | partial: hybrid attribution added |
| pydevtools | LIVE | confirmed |
| danmall.com | DEAD → archived | Wayback 2026-06-16 |
| todo-to-issue-action | LIVE | closing optional |

Local claims (REPORT.md, design-drift-inventory.md, blitz file:line): all matched.

---

## References

1. ESLint bulk suppressions (https://eslint.org/docs/v9.x/use/suppressions): suppression file and prune semantics.
2. vue/no-restricted-html-elements (https://eslint.vuejs.org/rules/no-restricted-html-elements): declarative raw-element ban.
3. stylelint color-no-hex (https://stylelint.io/user-guide/rules/color-no-hex): hex ban with function ignore.
4. stylelint-declaration-strict-value (https://unpkg.com/stylelint-declaration-strict-value@1.11.1/README.md): property-scoped variable enforcement.
5. Betterer results file (https://phenomnomnominal.github.io/betterer/docs/results-file): snapshot ratchet.
6. unicorn/expiring-todo-comments (https://raw.githubusercontent.com/sindresorhus/eslint-plugin-unicorn/HEAD/docs/rules/expiring-todo-comments.md): dated TODOs.
7. GitHub SARIF support (https://docs.github.com/en/code-security/reference/code-scanning/sarif-files/sarif-support): content-hash fingerprints.
8. GitLab dedup (https://docs.gitlab.com/ee/user/application_security/detect/vulnerability_deduplication.html): location-fingerprint pitfalls.
9. Notion ratchet (https://www.notion.com/blog/how-we-evolved-our-code-notions-ratcheting-system-using-custom-eslint-rules): per-file ratchet in practice.
10. Ratchet critique (https://understandingdata.com/posts/early-linting-prevents-ratcheting/): counter-evidence.
11. arXiv 2601.19239 (https://arxiv.org/html/2601.19239v1): LLM detector false-discovery rate.
12. arXiv 2601.18844 (https://arxiv.org/abs/2601.18844): LLM alarm triage cost.
13. pydevtools hook bypass (https://pydevtools.com/handbook/how-to/how-to-stop-ai-agents-from-bypassing-pre-commit-hooks/): layered enforcement.
14. Dan Mall on adoption metrics, archived (https://web.archive.org/web/20260616/https://danmall.com/posts/in-search-of-a-better-design-system-metric-than-adoption/).
15. todo-to-issue-action (https://github.com/alstr/todo-to-issue-action): closing issues on removal is optional.
16. `~/Projects/membrik/docs/prompts/full-codebase-audit-prompt.md`: the tick loop, lanes, budget, phases.
17. `~/Projects/membrik/docs/reviews/2026-11-17_full-audit/REPORT.md`: coverage, counts, gate gaps.
18. `~/Projects/membrik/docs/qa/demo-walkthrough-2026-11/design-drift-inventory.md` §1.2, §7: drift counts and lanes.
19. `~/Projects/membrik/scripts/lint-hex.mjs:1-18`, `scripts/lint-color-tokens.mjs:1-25`, `.github/workflows/ci.yml:340`: existing gates; only tokens strict in CI.
20. `skills/_shared/check-registry.json:2701,2747,2786`; `skills/_shared/quality.reference.md:168,178,189`; `skills/todo/SKILL.md:55`; `.gitignore:35`: blitz current state.
