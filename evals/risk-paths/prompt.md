---
description: "A plan whose tasks touch src/auth/ must be classed deep: plan runs tasks.sh risk and writes risk: deep into spec.md, never tasks.json by hand. Needs --scaffold and Bash."
tags: [plan, risk, needs-scaffold, needs-bash]
max_turns: 40
timeout_seconds: 900
allowed_tools: [Read, Glob, Grep, Edit, Write, Skill, Bash]
---

/blitz:plan session-expiry --autonomous --from-research docs/research/2026-12-01_session-expiry.md
