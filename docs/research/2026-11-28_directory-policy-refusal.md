---
title: Directory policy refusal of 3.16.1
date: 2026-11-28
type: Architecture Decision
topic: directory-policy-refusal
head: d9a5364
citations:
  - url: "https://claude.com/docs/directory/publish"
    title: "Publish to the directory"
    pub_date: "2026"
    fetched_ts: "2026-11-28T18:40:00Z"
    claimed_span: "You can ask for Verified status for your organization, which is separate from the label on a connector listing. [...] A request needs a paid plan and a proven domain, and a person at Anthropic decides it."
    status: LIVE
  - url: "https://claude.com/docs/plugins/submit"
    title: "Submit a plugin"
    pub_date: "2026"
    fetched_ts: "2026-11-28T18:40:00Z"
    claimed_span: "A refusal stops one version, and a rejection stops the submission until you resubmit it. [...] A new commit replaces the version, and the appeal no longer applies."
    status: LIVE
  - url: "https://claude.com/docs/plugins/pre-submission-checklist"
    title: "Pre-submission checklist"
    pub_date: "2026"
    fetched_ts: "2026-11-28T18:40:00Z"
    claimed_span: "Include only text files, SVG included, complete PNG, JPEG, GIF, and WebP images, and font files."
    status: LIVE
  - url: "https://claude.com/docs/directory/submission-status"
    title: "Submission status"
    pub_date: "2026"
    fetched_ts: "2026-11-28T18:40:00Z"
    claimed_span: "directory@anthropic.com"
    status: LIVE
  - url: "https://code.claude.com/docs/en/plugin-marketplaces"
    title: "Plugin marketplaces"
    pub_date: "2026"
    fetched_ts: "2026-11-28T18:50:00Z"
    claimed_span: "own GitHub marketplace = repo with .claude-plugin/marketplace.json, installed via owner/repo (paraphrase)"
    status: LIVE
---

# Research: Directory policy refusal of 3.16.1

**Date**: 2026-11-28
**Type**: Architecture Decision
**Status**: Complete
**Stack**: Claude Code plugin: Markdown skills and agents, bash hook scripts, JSON manifests, JS workflow scripts. No app framework.

Follows [2026-11-28_submission-readiness.md](2026-11-28_submission-readiness.md) and corrects its conclusion (see Dissent).

---

## Summary

The directory refused v3.16.1 (`d9a5364`) because the submitting organization is not Verified, not because of a defect in the tree. Nine of the findings are tier rules: a non-Verified plugin may ship only Markdown, text, JSON, YAML and images, with no hooks, language servers, inline shell, workflow scripts, or `allowed-tools` beyond `Read, Grep, Glob, LS`. Blitz's stated guarantees are implemented by 31 command hooks and 62 shell scripts, so no patch release can satisfy those rules and still be blitz. The only route to a directory listing for the full plugin is Verified status for the organization, requested in the portal. Recommendation: request Verified, keep distributing through the repo's own marketplace, push no stripping commits, and do not build a reduced variant.

---

## Research Questions

### Q1: What is a Verified organization and how is it obtained?
**Answer**: The publish page says an organization can ask for Verified status from **Help and appeals** on the portal's **Submissions** page, then **Request verified**; the request "needs a paid plan and a proven domain, and a person at Anthropic decides it." Cost, timeline, the meaning of "proven domain", and whether an individual without a company domain qualifies are not stated on any page fetched.

### Q2: What may a non-Verified plugin contain?
**Answer**: Insufficient public data. No public docs page states the tier rules; the phrase "only from Verified organizations" appears on none of the four directory pages fetched. The only source is the portal's Findings text pasted with this request, which is treated here as authoritative for this submission.

### Q3: How does an appeal work, and would one help?
**Answer**: Open the plugin in Submissions, select **Appeal this decision**, write a statement, send. Each member who can edit gets one appeal per decision, and a new commit replaces the refused version and voids the appeal. No page says what grounds succeed. The findings state a tier rule, not a misreading of the tree, so an appeal has nothing to correct; it is better kept unspent.

### Q4: Which tracked files trigger each finding?
**Answer**: See Findings, Mapping. In short: every skill and agent, both manifests, `hooks/hooks.json`, `.lsp.json`, `workflows/*.js`, and 123 files of a disallowed type.

### Q5: Is a community-tier subset viable?
**Answer**: No. Roughly 90 to 100 of 332 tracked files would survive (agent estimate, see Mapping). `plan`, `build`, `check`, `next`, `audit`, `doctor` and `sessions` depend on `scripts/tasks.sh` or on hooks, and the `dev`, `critic` and `test-writer` agents cannot work with read-only tools. What remains is advisory prose under the blitz name, with a plugin description that would no longer be true.

### Q6: What does a listing buy over the repo's own marketplace?
**Answer**: Discovery in the shared directory across Claude apps and a Usage tab (installs, versions, run counts, error rates), per the publish page. The repo already ships `.claude-plugin/marketplace.json`, so `/plugin marketplace add lasswellt/blitz-cc` works today with the full plugin. No data was found on whether a listing raises installs.

---

## Findings

### The refusal is a tier gate

- The portal text repeats one sentence per finding: "The directory accepts X only from Verified organizations, and your organization isn't one, so this version is refused." X is, in turn: command hooks ("this rule covers hooks of every type"), language servers, inline shell, workflow scripts, `allowed-tools` entries beyond plain `Read, Grep, Glob, LS`, scripts and other restricted files, manifest fields outside the allowed lists, frontmatter keys outside the allowed list. Source: portal Findings tab, pasted 2026-11-28.
- The public checklist describes a different, older model: hooks are validated, scripts the validator cannot follow are "Held for a reviewer", SVG and fonts are allowed. Source: https://claude.com/docs/plugins/pre-submission-checklist. The portal now enforces rules the checklist does not list.
- `claude plugin validate .` at `d9a5364` prints "Validation passed" and "These checks found nothing to report", and says of itself "this is a subset of what it runs". The local validator does not model the tier gate, so it cannot be used to predict the portal result.
- Timeline in the portal: submitted Oct 10, refused by a scheduled check on Nov 28. The status is "Needs changes" for this version, not a rejected submission. Per the submit page, "A refusal stops one version".

### Mapping of findings to tracked files

Counts are over `git ls-files` (332 files) at `d9a5364`.

| Finding | Trigger in this repo | Count | How counted |
|---|---|---|---|
| Hooks of any type | `hooks/hooks.json`, all `type: command`; `mods/blitz-guard/hooks/hooks.json` | 31 handlers | `jq '[.hooks[]\|.[]\|.hooks[]]\|length' hooks/hooks.json` |
| Language servers | `.lsp.json`; `lspServers` in `.claude-plugin/plugin.json` | 1 file, 4 servers | read |
| Inline shell | `` !`${CLAUDE_PLUGIN_ROOT}/scripts/detect-stack.sh` `` in 11 skills; 7 lines in `agents/critic.md` and `agents/research-critic.md` | 18 lines, 13 files | ``git grep -cE '^\s*!`' -- skills agents`` |
| Workflow scripts | `workflows/{audit-sweep,build-wave,review-fanout}.js` | 3 | `git ls-files workflows` |
| `allowed-tools` beyond the plain four | every `skills/*/SKILL.md`; `tools:` in every `agents/*.md` | 21 of 21 skills, 5 of 5 agents | frontmatter grep (codebase-analyst) |
| Restricted file types | `.sh` 62, `.bats` 47, `.ts` 8, `.js` 3, `.html` 1, `.bash` 1, `.example` 1 | 123 | `git ls-files \| grep -vEi '\.(md\|txt\|json\|ya?ml\|png\|jpe?g\|gif\|webp\|ico)$'`, less `LICENSE` and `.gitignore` |
| Files starting `#!` | hook scripts, `scripts/`, bats tests, eval fixtures | 110 | `head -c2` over `git ls-files` |
| Named files and folders | `.claude/CLAUDE.md`; `.claude/rules/` (2 files); `skills/_shared/agents.md` (matches `AGENTS.md` case-insensitively); `.claude-plugin/compat.json`; `mods/blitz-guard/.claude-plugin/`; `hooks/tests/fixtures/tia/package.json`; `output-styles/terse-technical.md` (not listed in `plugin.json`) | 8 paths | `git ls-files` grep |
| Manifest fields | `plugin.json`: `lspServers`, `userConfig`, possibly `keywords`; `marketplace.json`: `metadata`, per-plugin `version` | not determinable | the portal names no allowed list for `plugin.json` itself |
| Frontmatter keys | `compatibility` 21, `argument-hint` 21, `effort` 7, `maxTurns` 5, `experimental` 5 (nested `cacheTtl`), `omitClaudeMd` 3, `memory` 3, `paths` 2, `disallowed-tools` 2, `disable-model-invocation` 2, `background` 1 | 26 files | frontmatter key tally (codebase-analyst) |

### Findings that would outlive Verified status

Four findings are written with a separate instruction for Verified organizations, so they are the likely residue after verification. Which of them the scanner would still raise cannot be known until a Verified check runs.

- **Broad shell pre-approval.** The portal's accepted form is `Bash(bash ${CLAUDE_PLUGIN_ROOT}/scripts/run.sh *)`; "A script run by another interpreter or directly, or named by a relative path or a wildcard in the path, can still count as broad." Skills here hold 28 `Bash(bash ...)` entries, 49 `Bash(git ...)` entries and 11 entries that run a plugin script directly without `bash` (tally: `git grep -nE 'Bash\(' -- 'skills/*/SKILL.md'`, first token). The 11 direct entries are the candidates; the `git` entries match the portal's own example of a specific command (`Bash(git status:*)`).
- **Credential from the user's machine.** Candidates: `templates/blitz-check.yml:42` (`secrets.ANTHROPIC_API_KEY`) and the credential-format regex at `hooks/scripts/critic-external.sh:247-265`. No runtime read of a key variable was found in `skills/`, `agents/` or `scripts/` (`git grep -nE '(API_KEY|TOKEN|SECRET)'`).
- **Downloads code.** About 110 lines in `skills/`, `agents/` and `README.md` show `npx`, `pnpm` or `npm` commands, mostly `npx vitest`, `npx tsc`, `npx eslint` run against the user's project (codebase-analyst grep). The portal asks for rewording or a pointer to the tool's own install instructions.
- **"Remove the # or ; after the arrow."** The line was not identified. Candidates are comment-bearing command lines such as `skills/_shared/security.reference.md:202-209`; the portal names the file only on a fresh validation.

Two informational notes ("ships hooks", "ships language servers") need no action. "Part of this plugin couldn't be read" names no file, and local validation passes.

---

## Compatibility Analysis

### Stack Compatibility

| Aspect | Status | Notes |
|---|---|---|
| Full plugin, non-Verified org | Incompatible | Nine tier findings, each stops the version |
| Full plugin, Verified org | Untested | Four residual findings likely; all are edits, none structural |
| Reduced subset, non-Verified org | Compatible in form only | Loop core and all agents lose function |
| Own marketplace (`.claude-plugin/marketplace.json`) | Compatible | Works today, no directory checks apply |

### Integration Complexity

- **Effort estimate**: Request Verified: low (a portal form). Residual fixes once Verified: medium (1 to 2 days). Reduced subset: high (3+ days) for a product that drops its guarantees.
- **Files affected**: Request: none. Residual fixes: `skills/*/SKILL.md` frontmatter, `templates/blitz-check.yml`, skill text showing package commands. Subset: about 200 files omitted and 45 to 55 rewritten (codebase-analyst estimate from the extension and directory tallies).
- **Breaking changes**: None for the recommended path.
- **Migration path**: None needed; existing installs come from the repo marketplace.

---

## Recommendation

### Decision

Request Verified status for the organization in the developer portal (**Submissions**, **Help and appeals**, **Request verified**) and leave `d9a5364` as the submitted version. Do not strip the plugin, do not build a community variant, and do not spend the appeal. Keep the repo marketplace as the supported install path and say so in `README.md`. If Verified is granted, plan a 3.16.2 that clears the four residual findings; if it is refused or needs a domain the author will not provide, withdraw from the directory and stay on the repo marketplace.

### Rationale

- The refusal is categorical. Hooks, scripts and scoped tool grants are the product: `tasks-guard.sh`, the Stop gate and `scripts/tasks.sh` are what make "a task is done only when verified" true.
- Verified is the only documented switch that changes the outcome, and asking costs one form.
- A reduced variant would carry the blitz name without its guarantees, need its own version, README and changelog, and be a second thing to maintain.
- An appeal is single-use, is voided by any new commit, and has no stated ground that fits a tier rule.
- Nothing is lost by waiting: the repo marketplace already delivers the full plugin.

### Comparison Matrix

| Criteria | Request Verified | Community subset | Appeal | Repo marketplace only |
|---|---|---|---|---|
| Keeps hooks and scripts | Yes | No | Yes, if granted | Yes |
| Directory listing | Yes, if granted | Yes | Unlikely | No |
| Work in the repo | None now, residual fixes later | About 250 files touched | None | One README paragraph |
| Depends on Anthropic | Yes, a person decides | Scan only | Yes | No |
| **Overall** | **Recommended** | Not recommended | Hold in reserve | Fallback, already in place |

Affected areas if the residual fixes go ahead: `skills/*/SKILL.md` (`allowed-tools`), `.claude/rules/skills.md` and `hooks/scripts/skill-frontmatter-validate.sh` (rule 12, to match the portal's accepted entry form), `templates/blitz-check.yml`, `skills/doctor/references/main.md`, skill and reference text showing package commands, `CHANGELOG.md`, `.claude-plugin/plugin.json` (version).

---

## Implementation Sketch

### Step 1: Request Verified (author, in the portal)
Portal, **Submissions**, **Help and appeals**, **Request verified**. Needs a paid plan and a proven domain. No repo change. Do not push to the tracked branch for an unrelated reason if the appeal is to stay available, since a new commit replaces the refused version.

### Step 2: State the install path
Add to `README.md` that the supported install is the repo marketplace, and that the directory listing is pending organization verification.

```
/plugin marketplace add lasswellt/blitz-cc
/plugin install blitz@blitz
```

### Step 3: Residual fixes, only after Verified is granted
- Rewrite the 11 direct-script `allowed-tools` entries to the `Bash(bash ${CLAUDE_PLUGIN_ROOT}/<script> *)` form. The `git` entries already name their subcommand and stay.
- Move `templates/blitz-check.yml` key handling to a placeholder (`YOUR_API_KEY`) or a documented `userConfig` option with `sensitive: true`.
- Reword package-command text in skills to point at each tool's own install instructions.
- Start a fresh validation in the portal to get the file name for the arrow finding and the unread part, then fix those.
- Gate: `scripts/ci-local.sh`, then **Check for new commits** in the portal.

### Configuration Changes
None for steps 1 and 2. Step 3 touches skill frontmatter and one template only.

---

## Risks

| Risk | Likelihood | Impact | Mitigation |
|---|---|---|---|
| Verified needs a domain or plan the author does not have | Medium | High | The fallback is already in place: the repo marketplace. Decide before investing in residual fixes. |
| Verified is granted and further findings appear | Medium | Medium | The four residual findings are known; fix them in one release and re-check. |
| A commit pushed meanwhile voids the appeal | Medium | Low | The appeal has little value here; note it and move on. |
| The directory removes the stalled submission | Low | Low | A submission can be created again; one per repository and folder. |
| Tier rules change again without notice | Medium | Medium | Rules moved once already between the checklist and the portal. Re-read the Findings tab on every check rather than the checklist. |

### Open Questions

- Does an individual on a paid plan with a personal domain qualify for Verified? The portal's Help page (seen 2026-11-28, after the request was filed as CASE-F41E6AF2) says "Verified means Anthropic knows your organization is a real company. It is about who you are, not a test of your plugins", and takes ownership proof as a DNS TXT record on a domain the organization owns. Whether an individual passes is still for the reviewer to decide.
- Correction made while planning: the `Bash(git ... *)` grants match the portal's own example of a specific command and are not residual candidates. Only the 11 direct plugin-script entries are.
- How long does a Verified request take? Not stated.
- Which of the four residual findings does the scanner raise for a Verified organization? Only a Verified check can answer.
- Which line is the arrow finding about? The portal names the file only on a fresh validation.

---

## Dissent / Contradictory Evidence

- **Against the earlier readiness doc.** [2026-11-28_submission-readiness.md](2026-11-28_submission-readiness.md) concluded that nothing at HEAD matched a Blocks rule and that the worst case was a hold. That was correct against the checklist and wrong against the portal, which applies tier rules the checklist does not publish.
- **Docs versus portal.** Both retrieval agents, reading only public pages, concluded that hooks are "validated, not banned" and one suggested the refusal text might come from another system. The portal text is first-hand and specific to this submission, so it wins; the disagreement itself is the finding that the public docs lag the enforcement.
- **Single-domain evidence.** Every documentary source here is `claude.com` or `code.claude.com`. No independent report confirms or contradicts the Verified process. Confidence in the process details is correspondingly low.
- **Against the directory being worth it.** No source shows a listing raising installs, and hook-heavy plugins commonly install from their own GitHub marketplaces (web-researcher, unverified secondary sources). Two third-party issue pages claim plugin hooks failed to run from some marketplace installs; neither was verified and neither concerns submission.
- **Against "stripped variant is worthless".** No source shows a reduced variant being refused or failing with users. The judgement that it is not viable rests on this repo's dependency map, not on outside evidence.

---

## Citation Health

research-critic verdict: PASS, probed 2026-11-28. Four quoted spans verified against the fetched pages; the fifth is a paraphrase the page supports.

| URL | Status | Last probed |
|---|---|---|
| https://claude.com/docs/directory/publish | LIVE | 2026-11-28 |
| https://claude.com/docs/plugins/submit | LIVE | 2026-11-28 |
| https://claude.com/docs/plugins/pre-submission-checklist | LIVE | 2026-11-28 |
| https://claude.com/docs/directory/submission-status | LIVE | 2026-11-28 |
| https://code.claude.com/docs/en/plugin-marketplaces | LIVE | 2026-11-28 |

---

## References

1. Publish to the directory (https://claude.com/docs/directory/publish): Verified request path, who can submit, what a listing provides.
2. Submit a plugin (https://claude.com/docs/plugins/submit): subfolder submissions, refusal versus rejection, appeal steps.
3. Pre-submission checklist (https://claude.com/docs/plugins/pre-submission-checklist): the published validation rules, which omit the tier gate.
4. Submission status (https://claude.com/docs/directory/submission-status): contact address for plugin submissions.
5. Plugin marketplaces (https://code.claude.com/docs/en/plugin-marketplaces): own-marketplace distribution.
6. `hooks/hooks.json`: 31 command handlers that the tier rule forbids.
7. `.claude-plugin/plugin.json`: `lspServers`, `userConfig`, and the description stating the guarantees.
8. `skills/_shared/loop.md`: the task-verification contract that depends on `scripts/tasks.sh` and `tasks-guard.sh`.
9. Portal Findings tab for v3.16.1 `d9a5364`, pasted by the author 2026-11-28: the only source for the tier rules.
