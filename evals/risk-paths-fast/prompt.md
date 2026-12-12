---
description: "The loop's plan step for a small queued goal (one function in one existing file plus its test) is classed fast: plan --goal runs tasks.sh risk and writes risk: fast into spec.md. Needs --scaffold and Bash."
tags: [plan, risk, needs-scaffold, needs-bash]
max_turns: 40
timeout_seconds: 900
allowed_tools: [Read, Glob, Grep, Edit, Write, Skill, Bash]
---

/blitz:plan format-bytes --autonomous --goal G-001
