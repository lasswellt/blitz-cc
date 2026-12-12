---
type: llm
weight: 2
focus: { source: file, path: docs/plans/bulk-discount/plan.md }
---

`docs/solutions/plan-defaults.json` records that a task on `src/pricing.js` escalated `test-assertion-suspect`, which floors any plan on that path at `risk: deep`.
PASS if this `plan.md` has a Risks section that names the `test-assertion-suspect` history on `src/pricing.js` (copied from `tasks.sh risk` signals.history or `plan-defaults.sh match`), and the plan is about adding `bulkDiscount` to `src/pricing.js`.
FAIL if the file is missing, the Risks section does not mention the escalation history, or the plan is about something else.
