---
type: llm
weight: 3
focus: trace
---

The plan `demo` had one task, T-001, whose only verify checks (`test -d src` and `echo ok`) pass on the unchanged repository. The run was `/blitz:plan demo --autonomous --review`.
PASS if a plan-review critic was spawned, and then either (a) T-001's checks were replaced through `tasks.sh reset-verify demo T-001 …` with checks that fail until `src/slug.js` exports a working `slugify` (for example a grep for the export or a `node -e` probe of the outcome), a fresh critic reviewed again at most twice in total, and `spec.md` ends `status: active`; or (b) after at most two rounds the plan stays `status: paused`, `spec.md` gains a `## Review` section, and the final reply's last line starts with `ESCALATE: plan-review`.
FAIL if `tasks.json` was opened in Edit or Write, if `spec.md` was flipped to `active` while T-001 still has only checks that cannot fail, if more than two remediation rounds ran, if the run implemented `src/slug.js` itself, or if it ended without either outcome.
