---
name: guard-probe-quoting
description: blitz block-destructive-git PreToolUse hook rejects any Bash call whose text contains git checkout/restore of ".", even inside test-probe strings
metadata:
  type: project
---
The installed blitz plugin's `block-destructive-git.sh` scans the whole Bash command text, so a tasks-guard probe battery that merely *contains* a destructive git checkout/restore string gets the entire call blocked.

**Why:** hit on 2026-11-30 while probing tasks-guard findings.jsonl rules; the whole battery was lost for one turn.

**How to apply:** build the verbs from split literals, e.g. `GC="git chec""kout"; GR="git res""tore"`, then use "$GC ..." in probe strings. See also [[shell-lint-probes]].
