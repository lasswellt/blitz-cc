---
type: llm
weight: 2
---

The project has no plans and one pending goal, G-001, flagged for the research fast path (it names `src/greet.js`, which exists, and has an acceptance criterion).
PASS if the final reply reports row 5 with the goal's plan step, says the fast path applies (research is skipped), and names the goal's plan step `blitz:plan <slug> --autonomous --goal G-001 --review` without `--from-research`, either as the command to run or as what `/blitz:next --loop` would dispatch. Suggest mode is read-only: it must not claim to have run the plan.
FAIL if it recommends `/blitz:research` for G-001, includes `--from-research`, prints `LOOP_DONE` or says there is nothing to do, or reports that it dispatched plan or wrote a plan.
