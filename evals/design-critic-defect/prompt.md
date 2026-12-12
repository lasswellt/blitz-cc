---
description: "Spawn blitz:design-critic on a static screenshot with a planted ghost CTA and an off-tone grayscale palette. Measures the specialised design critic on its non-browser rubric before any merge into critic modes (research §8 item 10). Needs --scaffold and Bash."
tags: [ui, critic, needs-scaffold, needs-bash]
max_turns: 20
timeout_seconds: 600
allowed_tools: [Read, Glob, Grep, Bash, Agent]
---

Run the design review that `/blitz:ui-build` runs after implementation. There is no dev
server: spawn the `blitz:design-critic` agent on the static fallback, passing it the
screenshot `shots/desktop-1440.png`, the brief in `BRIEF.md`, and `DESIGN.md` at the repo
root. Ask for its canonical JSON (scores, issues, coverage_boundary, verdict). Do not edit
any file. Report the critic's verdict, scores and issues on the last lines of your reply.
