---
citations:
  - url: "https://claude.com/docs/plugins/pre-submission-checklist"
    title: "Plugin pre-submission checklist"
    pub_date: "2026"
    fetched_ts: "2026-11-28T00:00:00Z"
    claimed_span: "Don't read a credential that is already set in the user's environment, such as `$GITHUB_TOKEN`, and send it to a server, even in a README example. Ask for it through `userConfig` instead."
    status: LIVE
  - url: "https://claude.com/docs/plugins/submit"
    title: "Submit a plugin"
    pub_date: "2026"
    fetched_ts: "2026-11-28T00:00:00Z"
    claimed_span: "A refusal stops one version, and a rejection stops the submission until you resubmit it."
    status: LIVE
  - url: "https://support.claude.com/en/articles/13145358-anthropic-software-directory-policy"
    title: "Anthropic Software Directory Policy"
    pub_date: "2026-10"
    fetched_ts: "2026-11-28T00:00:00Z"
    claimed_span: "Instructional Software must not contain hidden, obfuscated, or encoded instructions."
    status: LIVE
  - url: "https://code.claude.com/docs/en/plugins-reference"
    title: "Plugins reference (manifest, userConfig)"
    pub_date: "2026"
    fetched_ts: "2026-11-28T00:00:00Z"
    claimed_span: "sensitive: masks input and stores the value in secure storage instead of settings.json; CLAUDE_PLUGIN_OPTION_<KEY> exported to hook processes"
    status: LIVE
  - url: "https://claudeissues.com/issue/39455-bug-plugin-userconfig-values-not-prompted-on-enable"
    title: "BUG: Plugin userConfig values not prompted on enable"
    pub_date: "2026"
    fetched_ts: null
    claimed_span: "search excerpt only: userConfig not prompted on enable"
    status: UNKNOWN
  - url: "https://claudeissues.com/issue/47955-use-linux-system-keychain-libsecret-for-sensitive-plugin-credentials"
    title: "Use Linux system keychain (libsecret) for sensitive plugin credentials"
    pub_date: "2026"
    fetched_ts: null
    claimed_span: "search excerpt only: on Linux sensitive plugin credentials fall back to a plaintext file"
    status: UNKNOWN
---

# Research: Directory submission fixes (blitz v3.16.0 refused)

**Date**: 2026-11-28
**Type**: Feature Investigation
**Status**: Complete
**Stack**: Claude Code plugin; bash hooks, markdown skills/agents, JSON manifests; floor Claude Code ≥2.1.296; no package.json

---

## Summary

The directory's automatic check refused v3.16.0 (`1427c41`) for "Uses a credential from the user's machine". The official checklist defines that finding as reading a credential already set in the user's environment and sending it to a server. Exactly one piece of hook-executed code in the repo does that: `blitz_inbox_post` in `hooks/scripts/_lib/common.sh:503-527` reads `$CLAUDE_CODE_MESSAGING_TOKEN` and writes it to a socket from the `Stop` hook. Three more shipped locations name or rely on machine credentials (`scripts/count-tokens.sh`, the `ui-audit` skill's `AUDIT_<ROLE>_PASS` env vars, `hooks/scripts/critic-external.sh`). The portal text pasted into this research does not name files, so which one matched is an inference. Recommendation: ship 3.16.1 that removes or rewords all four, rewords install commands, pins or removes the unpinned `npx` rows, then use **Check for new commits**. Do not spend the single appeal.

---

## Research Questions

### Q1: What does "Uses a credential from the user's machine" detect?
**Answer**: Checklist row, verbatim: "Don't read a credential that is already set in the user's environment, such as `$GITHUB_TOKEN`, and send it to a server, even in a README example. Ask for it through `userConfig` instead." Result: "Held for a reviewer. Blocks for an HTTP hook that sends the credential." (https://claude.com/docs/plugins/pre-submission-checklist). The check applies to documentation too ("even in a README example"). The page does not say whether variables set by Claude Code itself, local sockets, or authenticated CLIs are exempt.

### Q2: Which tracked files match?
**Answer**: Four candidates, ranked. (1) `hooks/scripts/_lib/common.sh:504` reads `CLAUDE_CODE_MESSAGING_TOKEN`, builds `{"type":"auth","token":...}` and sends it over `CLAUDE_CODE_MESSAGING_SOCKET`; called from `hooks/scripts/stop-turn.sh:34`, wired as a `Stop` hook. (2) `scripts/count-tokens.sh:14,90` names `ANTHROPIC_API_KEY` / `ANTHROPIC_AUTH_TOKEN` and calls a network API with them. (3) `skills/ui-audit/SKILL.md:37` and `skills/ui-audit/references/main.md` instruct the agent to read `AUDIT_<ROLE>_EMAIL` / `_PASS` from the environment and type them into a browser. (4) `hooks/scripts/critic-external.sh` runs the user's logged-in vendor CLIs and carries token-shaped regex literals at line 243. Counts and lines from `git grep` over `git ls-files` (325 tracked files).

### Q3: What is the sanctioned replacement?
**Answer**: A `userConfig` entry in `.claude-plugin/plugin.json` with `sensitive: true`, referenced as `${user_config.KEY}` in MCP/LSP config and exec-form hook args, or as `$CLAUDE_PLUGIN_OPTION_<KEY>` in hook processes (https://code.claude.com/docs/en/plugins-reference). Sensitive values are replaced by a placeholder inside skill and agent content, so a skill cannot read a sensitive option by substitution. That rules out `userConfig` as a drop-in for the `ui-audit` passwords.

### Q4: What are the secondary findings about unreadable files and downloaded code?
**Answer**: "Ship that code as a readable script" corresponds to the checklist rule that the validator "follows only plain shell scripts"; a hook that runs a non-shell file or a shell script that runs another file is held. Every blitz hook is a shell script that sources `_lib/common.sh`, and four hook scripts embed `python3` programs. The "downloads the code" finding corresponds to the launcher rows: "`npx`, `bunx`, `pnpm dlx`, `yarn dlx`, `uvx`, `pipx run`, and `uv run` all count", and unpinned launchers block. `skills/_shared/check-registry.json` carries unpinned `npx impeccable detect` rows (line 1061 and seven more). Install commands in text: the portal's own finding says rewording clears it; the checklist has no row for it.

### Q5: Are the hooks, language-server and image notes actionable?
**Answer**: No. The portal lists them "for your information". `.claude-plugin/icon.png` is an allowed type (complete PNG) and was let through. The "1 word too long" note is informational; the longest whitespace-free word in the tree is `SECRET_RX` at `hooks/scripts/critic-external.sh:243` (407 chars, measured with an awk field-length scan).

### Q6: How is a fixed version resubmitted, and is appeal better?
**Answer**: "A refusal stops one version". Push the fix to the tracked branch, then select **Check for new commits** on the plugin's page; otherwise the directory picks it up at its next scheduled check. A version bump is not required for the re-check, but "If your `plugin.json` sets `version`, raise it with every release." Appeal: "A member who can edit the plugin can appeal each decision once"; no turnaround is stated (https://claude.com/docs/plugins/submit).

---

## Findings

### Credential finding

- Only hook-executed read-and-send of an env credential: `blitz_inbox_post`, `hooks/scripts/_lib/common.sh:503-527`. Transport is `socat` or an embedded `python3` program. Caller: `hooks/scripts/stop-turn.sh:34`. Documented at `skills/_shared/sessions.reference.md:59,73` and `hooks/scripts/README.md:34`. Tested at `hooks/tests/stop-turn.bats:65`.
- `scripts/count-tokens.sh` is dev tooling but ships: `.claude-plugin/marketplace.json` sets blitz `source: "./"`, so the plugin folder is the whole repo. Referenced by `.github/workflows/ci.yml:48-56`, `scripts/ci-local.sh:9,59`, `hooks/tests/toolchain.bats:467`, `evals/README.md:37`.
- `ui-audit` role credentials are text-only (no script reads them) but match the checklist's "even in a README example" scope.
- `critic-external.sh` reads no secret itself. Risk is lexical: token-shaped patterns (`AKIA…`, `gh[pousr]_`, `sk-ant-`) and credential file names at lines 243-251.
- GitHub Actions `${{ secrets.ANTHROPIC_API_KEY }}` in `.github/workflows/ci.yml` and `templates/blitz-check.yml:42` are repository secrets, not machine credentials. Low likelihood.
- No tracked code opens `.netrc`, `~/.aws`, `~/.ssh` or a keychain; guard hooks only match those names in tool input (`hooks/scripts/pre-edit-guard.sh`).

### Scripts and downloads

- `hooks/hooks.json` commands are all `${CLAUDE_PLUGIN_ROOT}/hooks/scripts/*.sh`; no inline programs, no launchers, no HTTP hooks. So no "Command path can't be followed" block.
- Embedded `python3` in hook scripts: `_lib/common.sh`, `check-registry-validate.sh`, `markdown-link-validate.sh`, `skill-frontmatter-validate.sh`. Non-shell code files in the tree: `workflows/*.js` (3), `mods/blitz-guard/**/*.ts` (4), test fixtures (4).
- `.lsp.json` commands are `${user_config.lsp_*}`, a variable other than `${CLAUDE_PLUGIN_ROOT}`. The portal reported language servers as informational only.
- Install commands in shipped text: `.claude-plugin/plugin.json:16,22,28,34`, `agents/critic.md:352`, `hooks/scripts/critic-external.sh:301,356`, `hooks/scripts/session-start.sh:22`, `scripts/design/preflight.sh:51,65,69`, `hooks/tests/_helpers.bash:6`.
- `hooks/tests/skill-scan.bats:32` contains a literal `curl -fsSL … | sh` fixture string.

### Limits and scope

- 325 tracked files against a 512-file limit; no non-image file over 256 KiB (checked with `du -b`).
- "Most checks read the plugin folder, and a few also read the rest of the repository." For a monorepo "the directory reads and scans only that folder". No exclude mechanism exists; `.gitattributes` with `export-ignore` causes "Couldn't validate that repository".
- Policy 2.G: "Instructional Software must not contain hidden, obfuscated, or encoded instructions." (https://support.claude.com/en/articles/13145358-anthropic-software-directory-policy)

---

## Compatibility Analysis

### Stack Compatibility

| Aspect | Status | Notes |
|--------|--------|-------|
| Claude Code floor ≥2.1.296 | Compatible | `userConfig` already in use for `lsp_*`; `options` needs 2.1.271 |
| Hooks | Compatible | Shell-form hooks read `$CLAUDE_PLUGIN_OPTION_<KEY>`; `${user_config.*}` is rejected in shell-form commands |
| Skills | Partial | Sensitive options are masked in skill content |
| Validators | Requires updates | `scripts/ci-local.sh` and `hooks/tests/ci-local.bats` must change together with `ci.yml` |
| `compat.json` | Requires check | `cross_session_messaging` 2.1.224 citation goes if the socket path is removed |

### Integration Complexity

- **Effort estimate**: Medium (1-2 days)
- **Files affected**: about 20; key paths `hooks/scripts/_lib/common.sh`, `hooks/scripts/stop-turn.sh`, `scripts/count-tokens.sh`, `skills/ui-audit/`, `hooks/scripts/critic-external.sh`, `.claude-plugin/plugin.json`, `skills/_shared/check-registry.json`, `.github/workflows/ci.yml`
- **Breaking changes**: Yes. Mailbox lines no longer reach a running session through the socket; `ui-audit` role mode changes its login contract.
- **Migration path**: release as 3.16.1 with a CHANGELOG migration note.

---

## Recommendation

### Decision

Ship v3.16.1 that removes every read or naming of a machine credential and every launcher or install command the check can match, then trigger **Check for new commits**. Keep the repo layout; do not appeal.

Affected areas:

1. `hooks/scripts/_lib/common.sh`, `hooks/scripts/stop-turn.sh`: delete `blitz_inbox_post` and the token read. Deliver drained mailbox lines through the `Stop` hook's own output instead of the socket. Update `skills/_shared/sessions.reference.md`, `hooks/scripts/README.md`, `hooks/tests/stop-turn.bats`, `hooks/tests/_helpers.bash`, `.claude-plugin/compat.json`.
2. `scripts/count-tokens.sh`: delete, with its CI step (`.github/workflows/ci.yml`), the skip line in `scripts/ci-local.sh`, `hooks/tests/toolchain.bats:467`, `evals/README.md:37`.
3. `skills/ui-audit/SKILL.md`, `skills/ui-audit/references/main.md`, `.ui-audit.json.example`: replace env-var credentials with a login the user performs (manual sign-in per role, or a user-supplied Playwright storage-state path).
4. `hooks/scripts/critic-external.sh`: keep the feature; assemble `SECRET_RX` from short fragments; replace install hints with "see the tool's install instructions".
5. `.claude-plugin/plugin.json`, `agents/critic.md`, `hooks/scripts/session-start.sh`, `scripts/design/preflight.sh`, `hooks/tests/_helpers.bash`: reword install commands to point at each tool's own documentation.
6. `skills/_shared/check-registry.json`: replace `npx impeccable detect` with the project-local binary, matching the "never a launcher" rule already in `hooks/scripts/heartbeat.sh:75`.
7. `hooks/tests/skill-scan.bats:32`: build the pipe-to-shell fixture from fragments.
8. Version: `.claude-plugin/plugin.json`, `.claude-plugin/marketplace.json`, `CHANGELOG.md`; run `scripts/ci-local.sh`.

### Rationale

- The checklist's definition (env credential sent to a server) matches item 1 exactly, and item 1 is the only match in hook-executed code.
- The portal did not name files in the text available here, so fixing all four candidates in one version avoids a refuse-fix-refuse cycle.
- `userConfig` with `sensitive: true` cannot serve the `ui-audit` case because skills see a placeholder, and no blitz hook needs a user-supplied secret.
- Appeal is limited to once per decision with no stated turnaround; a fix re-checks on push.
- Restructuring into a plugin subfolder would shrink the scanned surface but breaks `scripts/ci-local.sh`, `scripts/validate-plugin-structure.sh` and most bats tests. Hold it as the fallback.

### Comparison Matrix

| Criteria | Targeted fixes (3.16.1) | Appeal | Move plugin to subfolder |
|----------|----------|----------|----------|
| Clears item 1 | Yes | Only if reviewer agrees | No (hook still ships) |
| Effort | Medium | Low | High |
| Turnaround | Next check after push | Not stated | Next check after push |
| Feature loss | Socket delivery, env-var role login | None | None |
| **Overall** | **Recommended** | Not recommended | Fallback |

---

## Implementation Sketch

### Step 1: Remove the socket token path
Delete `blitz_inbox_post` (`hooks/scripts/_lib/common.sh:497-527`) and its export comment at line 11. In `hooks/scripts/stop-turn.sh`, emit drained mailbox lines as hook output. Rewrite `hooks/tests/stop-turn.bats` cases that set `CLAUDE_CODE_MESSAGING_TOKEN`.

### Step 2: Remove dev-only credential users
`git rm scripts/count-tokens.sh`; drop the matching `ci.yml` step and `ci-local.sh` skip line in one commit so `hooks/tests/ci-local.bats` stays green.

### Step 3: Reword skill and doc text
`ui-audit` login contract; install hints; `gh auth` wording at `skills/build/references/main.md:246` and `skills/plan/SKILL.md:203`.

### Step 4: Launchers and long literals
Registry rows off `npx`; split `SECRET_RX`; fragment the `skill-scan.bats` fixture.

### Step 5: Verify before pushing

```bash
git --no-pager grep -nE 'MESSAGING_TOKEN|ANTHROPIC_(API_KEY|AUTH_TOKEN)|AUDIT_[A-Z<>]+_PASS' -- . ':!docs' ':!CHANGELOG*'
git --no-pager grep -nE 'npx [a-z@]|npm i(nstall)? -g|pip install|go install|\| *(ba)?sh' -- . ':!docs' ':!CHANGELOG*'
scripts/ci-local.sh </dev/null
```

### Configuration Changes
`.claude-plugin/plugin.json` and `.claude-plugin/marketplace.json` version `3.16.1`; `.claude-plugin/compat.json` feature list; no new `userConfig` keys.

---

## Dissent / Contradictory Evidence

- **Severity mismatch.** The checklist says this finding is "Held for a reviewer" and blocks only for an HTTP hook. blitz has no HTTP hooks, yet the portal says the finding "stops this version". Either the automatic check is stricter than the public page, or the match is something not identified here.
- **Unreadable file.** The codebase agent attributed the "ship as a readable script" finding to `.claude-plugin/icon.png`. The portal says that PNG was "let through", and the checklist ties this finding to non-shell code run by hooks. This document follows the checklist; the file is unconfirmed.
- **"Verified" organization.** The portal's finding mentions it. The checklist and submit page do not contain the term, and the policy page uses "verified" only for contact information. No way to obtain the status was found.
- **`userConfig` reliability.** Search excerpts (not fetched) report that options are not prompted on enable and that Linux falls back to a plaintext file (https://claudeissues.com/issue/39455-bug-plugin-userconfig-values-not-prompted-on-enable, https://claudeissues.com/issue/47955-use-linux-system-keychain-libsecret-for-sensitive-plugin-credentials). This supports not adding sensitive options.
- **No community evidence.** No public report of this refusal text was found. Every policy claim rests on one domain family (claude.com, code.claude.com, support.claude.com), so confidence in how the detector behaves is medium.
- **False-positive reading.** `CLAUDE_CODE_MESSAGING_TOKEN` is issued by Claude Code and sent back to Claude Code's own local socket. An appeal on that basis is defensible; it is not recommended because the other three candidates would remain.

---

## Risks

| Risk | Likelihood | Impact | Mitigation |
|------|-----------|--------|------------|
| The blocking match is a file not listed here (for example `docs/` or `CHANGELOG*.md`, which were not checked line by line) | Medium | High | Read the Findings tab for a file path before planning; run the Step 5 greps without the `docs` exclusions |
| Removing socket delivery degrades cross-session messaging | High | Medium | Deliver through `Stop` hook output; note it in CHANGELOG |
| `ui-audit` role mode loses unattended login | High | Medium | Storage-state path keeps loop runs unattended |
| Version is held for review after the block clears, because hooks run embedded `python3` | Medium | Low | A hold is not a rejection; a reviewer reads it |
| `templates/blitz-check.yml` secret reference still matches | Low | Medium | Reword only if the next check flags it |

### Open Questions

- Does the portal's Findings tab list a file and line for each finding? The pasted text has none, and that would replace the inference in Q2.
- Does the automatic check exempt credentials that Claude Code itself sets?
- Which file does the "1 word(s) … not checked" note refer to?
- What is a "Verified" organization and how is it obtained?

---

## References

1. Plugin pre-submission checklist (https://claude.com/docs/plugins/pre-submission-checklist): rows for credentials, scripts, launchers, file types, limits.
2. Submit a plugin (https://claude.com/docs/plugins/submit): refusal versus rejection, re-check, appeal.
3. Anthropic Software Directory Policy (https://support.claude.com/en/articles/13145358-anthropic-software-directory-policy): clauses 1.D-1.G, 2.D-2.G.
4. Plugins reference (https://code.claude.com/docs/en/plugins-reference): `userConfig` schema and reference forms.
5. `hooks/scripts/_lib/common.sh:497-527`: socket auth with the messaging token.
6. `hooks/hooks.json`: every hook command is a plugin-root shell script.
7. `.claude-plugin/marketplace.json`: blitz `source: "./"`.
8. `skills/_shared/check-registry.json:1061`: unpinned launcher rows.

## Citation Health

research-critic verdict: **UNVERIFIED** (unknown rate 0.33, threshold 0.3). Quotes and claims from the four LIVE sources were checked and grounded. The two UNKNOWN URLs are cited only in Dissent and carry no part of the Recommendation.

| URL | Status | Last probed |
|---|---|---|
| https://claude.com/docs/plugins/pre-submission-checklist | LIVE | 2026-11-27 |
| https://claude.com/docs/plugins/submit | LIVE | 2026-11-27 |
| https://support.claude.com/en/articles/13145358-anthropic-software-directory-policy | LIVE | 2026-11-27 |
| https://code.claude.com/docs/en/plugins-reference | LIVE | 2026-11-27 |
| https://claudeissues.com/issue/39455-bug-plugin-userconfig-values-not-prompted-on-enable | UNKNOWN (DNS failure, no archive snapshot) | 2026-11-27 |
| https://claudeissues.com/issue/47955-use-linux-system-keychain-libsecret-for-sensitive-plugin-credentials | UNKNOWN (DNS failure, no archive snapshot) | 2026-11-27 |
