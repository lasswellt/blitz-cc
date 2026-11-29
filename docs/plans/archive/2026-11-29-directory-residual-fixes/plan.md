# Plan: directory residual fixes (3.16.2)

## Architecture

One change of form, applied in three places and then guarded.

- **Before:** `allowed-tools: ... Bash(${CLAUDE_PLUGIN_ROOT}/scripts/detect-stack.sh)` and the injection `` !`${CLAUDE_PLUGIN_ROOT}/scripts/detect-stack.sh` ``.
- **After:** `Bash(bash ${CLAUDE_PLUGIN_ROOT}/scripts/detect-stack.sh *)` and `` !`bash ${CLAUDE_PLUGIN_ROOT}/scripts/detect-stack.sh` ``.

The grant and the injected command have to change together, because the grant only pre-approves a command it matches.

Order keeps every gate green at each commit. `scripts/skill-scan.sh` allow-lists inline lines by their first token and today accepts only the direct form, so it learns the `bash` form first (T-001), the skills move (T-002), and only then do the scanner and the validator drop or refuse the old form (T-003, T-004).

Chosen: fix the one finding with known files. Rejected: fixing all four blind (the 3.16.0 to 3.16.1 round fixed four inferred credential candidates and the finding returned); writing nothing until the Verified decision (the certain fix is small and independent of it).

## File map

| Path | Change | Task |
|---|---|---|
| `scripts/skill-scan.sh` | `ALLOW_FIRST` accepts `bash` + plugin script; later drops the direct form | T-001, T-004 |
| `hooks/tests/skill-scan.bats` | case for the `bash` form; fixture at line 23 moves to it; case that the direct form is flagged | T-001, T-004 |
| `skills/{audit,build,check,doc-gen,doctor,onboard,perf-profile,plan,research,ship,ui-build}/SKILL.md` | grant entry and injection line | T-002 |
| `hooks/scripts/skill-frontmatter-validate.sh` | rule 12 refuses `Bash(${CLAUDE_PLUGIN_ROOT}/...)`, message "runs a plugin script directly"; header comment | T-003 |
| `hooks/tests/skill-grants.bats` | case that the direct grant is refused | T-003 |
| `.claude/rules/skills.md` | lines 17 and 18 show the `bash` form and name the refusal | T-005 |
| `scripts/detect-stack.sh` | header comment, line 4 | T-005 |
| `skills/doctor/references/main.md` | line 163 runs the script through `bash` | T-005 |
| `.claude-plugin/plugin.json`, `.claude-plugin/marketplace.json`, `CHANGELOG.md` | 3.16.2 | T-006 |

## Coverage

| Outcome | Skills | Scanner | Validator | Docs | Tests | Release |
|---|---|---|---|---|---|---|
| No direct plugin-script grant or injection | T-002 | T-001 | n/a | n/a | T-001 | n/a |
| Old form cannot return | n/a | T-004 | T-003 | n/a | T-003, T-004 | n/a |
| Contract shows the new form | n/a | n/a | n/a | T-005 | n/a | n/a |
| 3.16.2 released, gate green | n/a | n/a | n/a | n/a | n/a | T-006 |

No gaps.

## Risks

- **The fix may not be what the scanner matched.** The finding names no file. If "Pre-approves broad shell access" persists after 3.16.2 under a Verified check, the remaining candidates are the `Bash(git ... *)` grants.
- **No-argument match.** If `Bash(bash <script> *)` does not pre-approve the bare command, eleven skills prompt once on load. The manual check after T-002 catches it; the fallback is a second entry without the wildcard.
- **T-002 is eleven files.** Above the usual task size. It is one behaviour and a two-line edit per file; splitting it would slice by file.
- **T-004's absence check** forbids the string `detect-stack` in a direct-form fixture line of `hooks/tests/skill-scan.bats`. The new "direct form is flagged" case should use another script name.
- **Three findings stay open.** 3.16.2 will not, by itself, clear the credential, downloads-code or arrow findings.
- **Pushing ends the appeal** on `d9a5364`. The research doc judged the appeal low value.
- **Verified may not be granted.** The portal describes it as knowing the organization "is a real company". If it is refused, this release is still a harmless tightening and the plugin stays on the repository marketplace.

## Solutions consulted

- `docs/solutions/`: absent.
- `docs/plans/BACKLOG.md`: absent.
- `docs/plans/submission-fixes/spec.md`: read for precedent. Effect: its assumption that repository secrets and target-project package guidance are out of scope is kept, and its blind-fix outcome is the reason three findings wait for file names.

## Research

- `docs/research/2026-11-28_directory-policy-refusal.md` (`--from-research`). One correction made while planning: the `git` grants match the portal's accepted form and are not candidates.
