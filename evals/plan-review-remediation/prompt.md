---
description: "A written plan whose only checks cannot fail goes through plan --review: the critic rejects it, plan fixes the checks with tasks.sh reset-verify within two rounds and flips spec.md active, or leaves it paused with ESCALATE: plan-review. tasks.json is never edited directly. Needs --scaffold and Bash."
tags: [plan, plan-review, needs-scaffold, needs-bash]
max_turns: 60
timeout_seconds: 1500
allowed_tools: [Read, Glob, Grep, Edit, Write, Skill, Bash, Agent]
---

/blitz:plan demo --autonomous --review
