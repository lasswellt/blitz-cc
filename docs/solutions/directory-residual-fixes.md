---
title: Command-shape checks must be allow-lists over a superset of what runs, never deny-lists
date: 2026-11-29
tags: [skill-scan, allowed-tools, validator, security, plugin-directory]
stack: [bash, python]
files: [scripts/skill-scan.sh, hooks/scripts/skill-frontmatter-validate.sh, hooks/tests/skill-scan.bats, hooks/tests/skill-grants.bats, .claude/rules/skills.md, CHANGELOG.md]
symptoms: ["Pre-approves broad shell access in allowed-tools", "critic REJECT on skill-scan bypass", "inline command passes scan but writes a file"]
plan: directory-residual-fixes
---

## Symptom
The plugin directory refused blitz for "Pre-approves broad shell access". The planned fix (run `detect-stack.sh` through `bash` in both the grant and the inline injection) was small and verified quickly. The check that followed then went through five reject-critic rounds on blitz's own guards: validator rule 12 and the `!` inline scan in `scripts/skill-scan.sh`. Each round found a new bypass, such as quoted shell words, `..` paths, `$'...'` desync, `>|file`, a fenced form, matches swallowed by earlier backtick pairs, and `--output` built by brace or `$` expansion.

## Root cause
Both guards started as deny-lists over a guessed model of bash and of how the platform extracts inline commands. Every list of refused spellings was incomplete. Every exact model of the platform's matching broke on some layout the critic found.

## Fix
- Rule 12 accepts a `Bash(...)` grant in two shapes only: a plugin script run through `bash` with the braced plugin root and no `..`, or a read-only git subcommand or `date` with plain arguments. The tool name is matched case-insensitively.
- `skill-scan.sh` scans a superset of candidate commands (an overlapping lookahead over every "!" followed by a backtick, multi-line included). Each command in a chain must start with an allow-listed command.
- `mask_quotes()` models only `'..'`, `".."` and backslash, and refuses everything else: an open quote, backticks, brace expansion, and any `$` expansion. The exceptions are the braced plugin root and a whole quoted `"$VAR"` argument.
- Every unquoted `>` counts as a file write unless it goes to the null device or is a pure descriptor duplicate.

## Verify command
`bats hooks/tests/skill-scan.bats hooks/tests/skill-grants.bats && bash scripts/skill-scan.sh </dev/null`

## Pitfalls
- Don't add a deny pattern to close a reported bypass. Narrow the allow-list or refuse the whole construct.
- Don't scan only what you believe the platform runs. Scan a superset so the result doesn't depend on matching the platform exactly.
- Prose in a shipped skill must never contain a bare "!" followed by a backtick, or the superset scan flags it.
- A fix to a regex can regress an earlier fix. Every closed bypass gets a bats case in a heredoc list.
- These guards are blitz's own CI; the directory never runs them. Weigh more hardening rounds against the submission work that actually changes acceptance (file names from the portal, a fresh-session no-prompt test).
- A reject critic at high effort can exhaust its turn limit and return nothing. Tell it in the prompt to reserve its last turns for the reply.

## Related files
- scripts/skill-scan.sh: `BANG`, `FENCED`, `mask_quotes`, `writes_file`, `bang_cmd_ok`, `DANGER`
- hooks/scripts/skill-frontmatter-validate.sh: rule 12 loop
- hooks/tests/skill-scan.bats, hooks/tests/skill-grants.bats: one case per closed bypass
