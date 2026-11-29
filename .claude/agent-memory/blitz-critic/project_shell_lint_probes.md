---
name: shell-lint-probes
description: Bypass probes for blitz's regex-based shell linters (skill-scan.sh bang-cmd, validator rule 12 grant shapes) that found real holes on 2026-11-28
metadata:
  type: project
---

When a plan hardens `scripts/skill-scan.sh` or rule 12 of `hooks/scripts/skill-frontmatter-validate.sh`, the bats suites only pin the spellings the author thought of. Probes that got through on 2026-11-28 (directory-residual-fixes, commit 9e5973b):

- Mixed or escaped quotes hide separators and `$(...)` from a mask-then-split scanner: `echo "don't" ; chmod 777 a ; echo 'ok'`, `echo "it's $(id)'"`, `echo \' ; chmod 777 x ; echo \'`.
- Quoted or escaped command word gets past a `case "$first"` shell check that strips only the leading quote: `Bash("bash" -c *)`, `Bash('bash' -c *)`, `Bash(\bash -c *)`.
- A path character class that allows `.` lets `${CLAUDE_PLUGIN_ROOT}/../../x.sh` through.
- An allow-listed "read-only" command with write or exec flags: `sort -o f`, `sort --compress-program=sh`, `git log --output=f`.

Round 2 (commit 25672b9, after the `mask_quotes` tokenizer and `--output` rule landed), still through:

- ANSI-C quoting desyncs the tokenizer: `echo $'\'' ; chmod 777 x ; echo \'` (bash runs chmod; tokenizer sees one quoted span).
- Quoting the flag beats a `(^|\s)--output\b` raw-text regex: `git log -1 "--output=x"`, `'--output'=x`, `--outpu\t=x` (all write the file).
- Deny-list names miss variants: `Bash(python3.12 -c *)`, `Bash(rbash -c *)`, `Bash(mksh -c *)`, `Bash(nodejs -e *)`, `Bash(pwsh -c *)`, `Bash(busybox sh -c *)`, `Bash(stdbuf -oL bash -c *)`, `Bash(setsid bash -c *)`, `Bash(bash${IFS}-c *)`.
- Scanner prefix match lets `bash ${CLAUDE_PLUGIN_ROOT}/scripts/../../../tmp/evil.sh` through (path class has `.`, no anchor).
- Pre-existing: `echo hi &>f`, `echo hi 1>f`, `2>f` beat the file-write lookbehind `(?<![0-9&])>`.
- Note: validator's awk `-F': *'` turns `Bash(ksh:*)` into `Bash(ksh *)`, so `:*` forms are caught by accident.
- Probe text containing `git branch -D` trips the blitz PreToolUse hook; use harmless spellings.

**Why:** the linters are regex-based, not tokenizers, and each fix round pins only the cases the reviewer named.

**How to apply:** build a scratchpad fixture (`skills/demo/SKILL.md`, then `--root` or `BLITZ_ROOT`) and run these probes plus wrapper forms (`command`, `exec`, `nohup`, `timeout N`, `ksh`, `fish`). Related: [[citation-retarget-scope]].
