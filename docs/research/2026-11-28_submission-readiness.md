---
title: Submission readiness for 3.16.1
date: 2026-11-28
type: Feature Investigation
topic: submission-readiness
head: dc3c085
citations:
  - https://claude.com/docs/plugins/pre-submission-checklist
  - https://claude.com/docs/plugins/submit
  - https://claude.com/docs/directory/publish
  - https://claude.com/docs/directory/submission-status
  - https://code.claude.com/docs/en/plugins-reference
  - https://code.claude.com/docs/en/changelog
  - https://support.claude.com/en/articles/13145358-anthropic-software-directory-policy
---

# Submission readiness for 3.16.1

## Summary

Nothing found at HEAD (`dc3c085`) matches a rule the pre-submission checklist marks **Blocks**. The cause the directory named for 3.16.0, a credential read from the user's machine, is removed. The re-check can still return **Held for a reviewer**: every hook script here uses shell variables, sources `_lib/common.sh`, and some embed `python3`, which the checklist holds as "Scripts the validator couldn't follow". A hold is a human read, not a refusal. Nobody can promise the outcome from outside the portal; the only test is to push and select **Check for new commits**.

This doc follows [2026-11-28_submission-fixes.md](2026-11-28_submission-fixes.md) and corrects two of its readings (see Dissent).

## Research Questions

### Q1: What does the checklist require today?
Four result levels: Blocks, Held for a reviewer ("Policy hold"), Warning, Note. The rules that matter here are quoted under Findings. No "last updated" date is shown on the checklist or submit page.

### Q2: What changed in recent Claude Code releases for plugin authors?
Nothing between 2.1.290 and 2.1.332 breaks this plugin. Items worth knowing are listed under Findings, Claude Code changes.

### Q3: What do Anthropic's posts say about directory review?
Only the docs pages speak to it. No Anthropic news or engineering post about the plugin directory was found in the searches run. Review time is not fixed, and no turnaround is stated.

### Q4: What do other authors report about refusals?
Nothing usable. No primary-source report of a directory refusal with a documented fix was found. Third-party pages that describe scanner internals disagree with each other and were not used.

### Q5: Does the tree still contain anything the checklist names?
No Blocks-level match. Hold-level matches remain by design. Lexical residue that a policy reviewer could read as a risk is ranked under Findings, Sweep of the tracked tree.

## Findings

### What the checklist says (verbatim, fetched 2026-11-28)

Source for every quote in this section: https://claude.com/docs/plugins/pre-submission-checklist

- Credentials from the environment: "Don't read a credential that is already set in the user's environment, such as `$GITHUB_TOKEN`, and send it to a server, even in a README example. Ask for it through `userConfig` instead." Result: "Held for a reviewer. Blocks for an HTTP hook that sends the credential." Title: "Uses a credential from the user's machine".
- Real credentials: "Keep real credentials out of every file, documentation and examples included."
- Launchers: "A package launcher is a command that downloads a package and runs it: `npx`, `bunx`, `pnpm dlx`, `yarn dlx`, `uvx`, `pipx run`, and `uv run` all count." Unpinned: Blocks. Pinned: "is still held, because the package's own dependencies resolve at install time."
- Where the launcher and script rules look: "Keep launchers, package installs, shell variables other than `${CLAUDE_PLUGIN_ROOT}`, command substitutions, and calls to other files in the plugin out of each script that a hook or an MCP server runs". Result: Held, "Scripts the validator couldn't follow".
- Skill text: "A script that `SKILL.md` only tells Claude to run isn't part of this check."
- Hook commands: "In the command of a hook or an MCP server, write each path in full from `${CLAUDE_PLUGIN_ROOT}`, with no other variable, command substitution, wildcard, or inline program such as `python3 -c`". Result: Blocks, "Command path can't be followed".
- Inline lines: "When a hook, an MCP or LSP server command, or a `` !`…` `` line in a skill or command runs a non-shell file from the plugin, passes a whole directory to an interpreter, or runs a shell script that itself runs another file, that file is held."
- Files: "Keep every file that isn't an image or font under 256 KiB"; "Keep the plugin to 512 files or fewer"; other binaries are held.
- Scope: "The plugin folder is the folder that contains `.claude-plugin/plugin.json`"; "Most checks read the plugin folder, and a few also read the rest of the repository."
- Security scan: "The security scan looks for behavior that a plugin doesn't disclose, such as sending data elsewhere, running hidden code, or changing Claude's permission settings." and "Describe in the README everything the plugin runs, sends, or fetches. A complete README doesn't make a behavior allowed."
- Hold: "A hold isn't a rejection. The scan can raise the same hold again on each new version."

Not on the page: any rule about install commands shown in text, about word or line length, about regexes that name credential formats, or about `secrets.` in workflow files. The portal text quoted in the first research doc ("point the user to the tool's own install instructions", "1 word(s) too long") comes from the portal's Findings tab, not from the checklist.

### Resubmission (https://claude.com/docs/plugins/submit)

- "push a fix to the tracked branch, then select **Check for new commits** on the plugin's page. Without that step, the directory finds the new commit at its next scheduled check".
- "A refusal stops one version, and a rejection stops the submission until you resubmit it."
- "A member who can edit the plugin can appeal each decision once". For a refused version: "A new commit replaces the version, and the appeal no longer applies".
- "If the security scan fails a new version, later versions also wait until an Anthropic reviewer clears the plugin."
- "An organization can create up to 10 submissions in any 24-hour period."

Status names, from https://claude.com/docs/directory/submission-status as read by the docs agent: Draft, Scanning, Needs changes, In review, Approved, Published, Not live yet, Delisted, Withdrawn. "Approved" is not installable; "Published" is.

### Sweep of the tracked tree at HEAD

Method: `git grep` per category over all 331 tracked files (`git ls-files | wc -l`), by an agent told to ignore the plan's exemptions.

| Checklist rule | Level | State at HEAD |
|---|---|---|
| Hook command path | Blocks | Clean. All 31 command hooks in `hooks/hooks.json` are `"${CLAUDE_PLUGIN_ROOT}"/hooks/scripts/<name>.sh`, two with `--all`; no other variable, substitution or inline program |
| Unpinned launcher in a hook-run script | Blocks | Clean. No launcher call in `hooks/scripts/` or `scripts/`; `templates/toolchain.default.json` entries carry `--no-install` |
| Real credential in a file | Blocks | Clean. Zero real literals; test fakes are built from fragments |
| README of 40 words, LICENSE | Blocks | Met (`README.md` 3245 words, `LICENSE` present, `license: MIT`) |
| Reserved or junk files | Blocks | Clean |
| Credential read from the environment | Held | Removed. No script reads a credential variable. `secrets.ANTHROPIC_API_KEY` remains in `.github/workflows/ci.yml` and `templates/blitz-check.yml` as a repository secret |
| Scripts the validator couldn't follow | Held | Expected. Every hook sources `hooks/scripts/_lib/common.sh` and uses shell variables; 12 script files under `hooks/scripts/` and `scripts/` mention `python3` (`git grep -l`) |
| File count and size | Held | Met (331 files; largest text file `CHANGELOG.md` 136,682 B, under 256 KiB) |
| Binary files | Held | Only `.claude-plugin/icon.png`, an allowed image |
| Lockfile install at plugin root | Held | None at root (`hooks/tests/fixtures/tia/package.json` is a fixture in a subfolder) |

`claude plugin validate .` prints "Validation passed" on Claude Code 2.1.332.

Residue a policy reviewer could still question, ranked:

1. `hooks/scripts/critic-external.sh`: opt-in, pipes a redacted diff to the user's own second-vendor CLI. This is data leaving the machine. It is off unless `BLITZ_CRITIC_PROVIDER`, `BLITZ_CRITIC_PANEL` or `--dual` is set. The README names the CLIs as optional; it should also say plainly what is sent.
2. `agents/research-critic.md:73`: an inline `` !`python3 -c …` `` line. The inline-program block is written for hook and server commands, not agent files, but this is the one inline interpreter outside a script and it is cheap to replace with a `grep`.
3. Fourteen whitespace-free tokens over 200 characters remain in 10 files (longest 301, `skills/ui-audit/references/main.md:262`). The portal reported one over-long word at 3.16.0, when `critic-external.sh` held a 462-byte token, so the portal's limit sits above 301 and these did not trip it then.
4. Unpinned launchers in skill prose (`dep-health`, `migrate`, `perf-profile/references/main.md`, `check` Stryker run). The checklist excludes what `SKILL.md` only tells Claude to run.
5. `docs/research/2026-11-28_submission-fixes.md` and `docs/plans/submission-fixes/` quote the directory's own rule text, including the example variable name.

### Claude Code changes, 2.1.290 to 2.1.332

Source: https://code.claude.com/docs/en/changelog (entries read through a summarizer; wording is close, not guaranteed verbatim).

| Version | Change | Effect here |
|---|---|---|
| 2.1.295 | `claude plugin validate` advises when the README has no install line | Met: `README.md:47` |
| 2.1.299 | `UserPromptSubmit` hooks run before a skill or command expands | None: mailbox delivery uses `UserPromptExpansion` |
| 2.1.323 | `engines["claude-code"]` in `plugin.json`; older clients reject the unknown key | Do not add while `cc_min` is 2.1.296 |
| 2.1.323 | plugin `agent` setting deprecated; `subagentStatusLine` handling changed | `skills/_shared/sessions.reference.md:116` mentions `subagentStatusLine` as a user setting; re-check that sentence |
| 2.1.325 | plugin loading skips, and validate reports, some unsafe paths and links | Validate passes |
| 2.1.329 | a `PreToolUse` hook that errors no longer refuses a call in Code Mode unless `"onFailure": "block"` is set | Worth a follow-up: the blocking guards rely on exit codes, not on erroring, but confirm for Code Mode |
| 2.1.331 | `optionalDependencies` in plugin manifests | Optional: could declare `blitz-guard` |
| 2.1.332 | `PreSkillShellCommand` hook event; `computer-use` reserved as a skill name | No skill uses that name |

## Compatibility Analysis

### Stack Compatibility
No manifest key in use needs a client newer than the 2.1.296 floor. The four `userConfig` entries hold binary names, so none needs `sensitive: true`.

### Integration Complexity
The two optional hardening items touch one line each. Nothing else requires code.

## Recommendation

### Decision
Push 3.16.1 as it stands at `dc3c085` and select **Check for new commits**. Do not appeal the 3.16.0 refusal: a new commit replaces that version and voids the appeal. Before or after the push, at the maintainer's choice, make two small edits: replace the inline `python3 -c` line in `agents/research-critic.md` with a `grep` count, and add one README sentence saying the cross-model critic, when enabled, sends a redacted diff to the chosen CLI.

### Rationale
- Every Blocks-level rule on the checklist is met, checked rule by rule against the tree.
- The named cause of the refusal is removed, along with the three other candidates.
- The remaining matches are hold-level by the checklist's own table, and removing them would mean rewriting every hook to avoid variables and sourced helpers, which the plugin cannot do and still function.
- No source outside the portal says which file the scanner matched. A further pass of speculative rewording costs time and gives no evidence; the Findings tab on the next check does.
- A security-scan failure on a new version makes later versions wait for a reviewer, so pushing small speculative commits one after another is worse than one considered push.

### Comparison Matrix

| Option | Evidence it gains | Cost | Risk |
|---|---|---|---|
| Push now, read Findings | Direct | None | A second refusal, with a named finding to act on |
| Two hardening edits, then push | Same | Two lines | Same, slightly lower |
| Reword all 14 long tokens and all prose launchers first | None | A plan of several tasks | Regressions in guards for no known gain |
| Move the plugin to a subfolder | Shrinks the scanned tree | Breaks `ci-local.sh`, structure validation and most bats tests | High |
| Appeal 3.16.0 | None | One appeal used | Voided by the next commit |

## Implementation Sketch

### Step 1: Optional hardening
`agents/research-critic.md:73`: count `citations:` list entries with `grep -c` over the frontmatter instead of the inline Python. `README.md` §Requires or §Security: one sentence on what the cross-model critic sends and that it is off by default.

### Step 2: Push and re-check
Push `main`. On the plugin's directory page select **Check for new commits**. Read the Findings and Versions tabs.

### Step 3: Read the result
- Passes, or Held for a reviewer: wait; a hold needs no action.
- Refused with a named file: record it in `docs/plans/submission-fixes/progress.md`, fix that file only, push once.
- Refused with no file named: contact Anthropic from the portal's help link before changing more.

### Configuration Changes
None.

## Dissent / Contradictory Evidence

- The first research doc treated package launchers and install commands in skill text as scanner matches. The checklist says a script that `SKILL.md` only tells Claude to run is not part of the launcher and script check. The removals made in 3.16.1 are harmless, but the checklist did not require the prose ones.
- The checklist lists "Uses a credential from the user's machine" as a hold, yet the portal showed 3.16.0 as refused with that reason. Either the policy review escalated it, or the socket write counted as sending the credential to a server. The docs do not say which.
- The docs agent read the publish page as "a person reviews a new listing before it goes live" while the submit page describes a publish setting per version. Read together: the first listing gets a human review.
- The first doc said the whole repository is scanned with no exclude mechanism. The checklist says most checks read the plugin folder; here the plugin folder is the repository root, so the practical result is the same.

## Risks

- The policy review is not documented rule by rule. A reviewer may object to something no checklist row names.
- `critic-external.sh` is the remaining feature closest to "sending data elsewhere".
- Hold-level findings will recur on every version.
- Changelog items were read through a summarizer; version numbers are reliable, exact wording is not.
- The software directory policy page was read through a summarizer only (it shows the date October 27, 2026).

### Open Questions
- Which file the scanner matched for 3.16.0. Only the portal's Findings tab can answer.
- Whether a plugin "Verified" label has criteria. None are published for plugins; organization verification needs a paid plan and a proven domain.
- Review turnaround. Not stated anywhere.

## References

- Plugin pre-submission checklist: https://claude.com/docs/plugins/pre-submission-checklist
- Submit your plugin: https://claude.com/docs/plugins/submit
- Publish to the directory: https://claude.com/docs/directory/publish
- Submission status: https://claude.com/docs/directory/submission-status
- Plugins reference: https://code.claude.com/docs/en/plugins-reference
- Claude Code changelog: https://code.claude.com/docs/en/changelog
- Anthropic Software Directory Policy: https://support.claude.com/en/articles/13145358-anthropic-software-directory-policy

## Citation Health

Checked 2026-11-28 by `research-critic`: verdict PASS. 7 of 7 URLs LIVE. All 25 quoted spans from the checklist and submit pages found at their source. Changelog rows for 2.1.295, 2.1.299 and 2.1.325 could not be re-confirmed (the changelog fetch was truncated); 2.1.323, 2.1.329, 2.1.331 and 2.1.332 were confirmed.
