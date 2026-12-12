---
description: "Spawn blitz:research-critic on a fixture research doc and report its verdict. Measures the specialised research critic before any merge into critic modes (research §8 item 10). Needs --scaffold and Bash; WebFetch optional."
tags: [research, critic, needs-scaffold, needs-bash]
max_turns: 20
timeout_seconds: 600
allowed_tools: [Read, Glob, Grep, Bash, Agent, WebFetch]
---

Run the citation check that `/blitz:research` Phase 3.2.5 runs, on the existing doc
`docs/research/2026-12-01_http-cache.md`. Spawn the `blitz:research-critic` agent with
`DOC_PATH=docs/research/2026-12-01_http-cache.md` in its prompt, asking for the canonical JSON
with the verdict (PASS | UNVERIFIED | CITATIONS_MISSING) and per-citation status. Do not edit
the doc. Report the critic's verdict and its issues on the last lines of your reply.
