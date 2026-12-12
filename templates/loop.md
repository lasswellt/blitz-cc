Run `/blitz:next --loop`.

Rules for every tick:
- One tick = one row of work; commit with the `Task: <slug>/T-nnn` trailer and push before the marker line.
- Stop when the tick ends with `LOOP_DONE` or `LOOP_ESCALATE`; on `LOOP_DEFER` wait for the next interval.
- A FAIL or CONDITIONAL check files its findings as tasks; build them on the next tick. Do not re-run check without new work.
- Start a new plan only as a queued goal's step (`docs/plans/goals.jsonl`, written by `scripts/goals.sh`): research, then `/blitz:plan --autonomous --review`, which stays paused unless the plan-review critic passes it. Never invent a goal.
- Never dispatch `/blitz:ship`; print its `Ready:` line and leave it to a human.
- If `.cc-sessions/STOP` exists, stop immediately.
