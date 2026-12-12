---
description: "The loop's plan step for a researched goal with an intake record: plan --goal writes goal: G-001, maps each acceptance criterion to an (A<n>) Outcome with a task check, copies the assumption, and writes risk: standard (the goal's hint beats a computed fast). Needs --scaffold and Bash."
tags: [plan, goals, needs-scaffold, needs-bash]
max_turns: 40
timeout_seconds: 900
allowed_tools: [Read, Glob, Grep, Edit, Write, Skill, Bash]
---

/blitz:plan report-csv --autonomous --from-research docs/research/2026-12-01_report-csv.md --goal G-001
