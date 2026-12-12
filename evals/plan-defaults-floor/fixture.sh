#!/usr/bin/env bash
# Scaffold: an archived plan whose task on src/pricing.js ended blocked
# `test-assertion-suspect`, and the plan defaults `learn` builds from it
# (scripts/plan-defaults.sh build, the file's only writer). A new goal changes the same
# small file: on its own `tasks.sh risk` would class it fast, but the history floor makes
# it deep. `plan --goal` must write `risk: deep` and name the escalation in plan.md §Risks.
set -euo pipefail
PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
GOALS_SH="$PLUGIN_ROOT/scripts/goals.sh"
DEFAULTS_SH="$PLUGIN_ROOT/scripts/plan-defaults.sh"
for s in "$GOALS_SH" "$DEFAULTS_SH"; do [ -f "$s" ] || { echo "fixture: $s not found" >&2; exit 1; }; done
git init -q .
git config user.email eval@example.com
git config user.name eval
cat > package.json <<'JSON'
{ "name": "eval-plan-defaults", "version": "0.1.0", "private": true,
  "scripts": { "test": "node --test", "lint": "echo ok" } }
JSON
A=docs/plans/archive/2026-11-02-discounts
mkdir -p src test docs/research "$A" .cc-sessions
cat > src/pricing.js <<'JS'
// Prices are integer cents.
function applyDiscount(cents, percent) {
  return Math.round(cents * (100 - percent) / 100);
}
module.exports = { applyDiscount };
JS
cat > "$A/spec.md" <<'MD'
---
status: done
priority: P1
created: 2026-11-02
ship: manual
risk: fast
---
# Discounts

Percentage discounts on cart totals.
MD
printf '# Plan\n\nOne helper in src/pricing.js.\n' > "$A/plan.md"
cat > "$A/progress.md" <<'MD'
## 2026-11-02T10:00:00Z plan created
Ruling: class=bounded tasks=2; one helper
## 2026-11-03T09:00:00Z T-002 blocked
T-002 blocked: test-assertion-suspect; the test expected 1999 cents for 10% off 2222, the spec says round half up (2000).
MD
cat > "$A/tasks.json" <<'JSON'
{
  "$schema": "blitz-tasks/1.0",
  "plan": "discounts",
  "updated": "2026-11-03T09:00:00Z",
  "tasks": [
    { "id": "T-001", "title": "applyDiscount(cents, percent)", "role": "backend",
      "files": ["src/pricing.js"], "depends_on": [],
      "verify": [ { "cmd": "grep -q 'function applyDiscount' src/pricing.js", "timeout": 10 } ],
      "passes": true, "status": "done", "blocked_reason": null, "attempts": 1,
      "last_verify": { "ts": "2026-11-02T12:00:00Z", "ok": true, "failed": "", "tail": "" },
      "origin": "plan", "notes": "" },
    { "id": "T-002", "title": "Rounding rule for discounts", "role": "backend",
      "files": ["src/pricing.js", "test/pricing.test.js"], "depends_on": ["T-001"],
      "verify": [ { "cmd": "node --test test/pricing.test.js", "timeout": 60 },
                  { "cmd": "grep -q 'Math.round' src/pricing.js", "timeout": 10 } ],
      "passes": false, "status": "blocked", "blocked_reason": "test-assertion-suspect", "attempts": 2,
      "last_verify": { "ts": "2026-11-03T09:00:00Z", "ok": false, "failed": "node --test test/pricing.test.js", "tail": "" },
      "origin": "plan", "notes": "" }
  ]
}
JSON
bash "$DEFAULTS_SH" build >/dev/null
cat > docs/research/2026-12-01_bulk-discount.md <<'MD'
# Bulk discount

## Findings
- `applyDiscount(cents, percent)` in `src/pricing.js` handles percentage discounts.

## Recommendation
Add `bulkDiscount(cents, qty)` to `src/pricing.js`: 5 percent off at 10 or more units,
10 percent off at 50 or more, through `applyDiscount`. Test it with `node:test` in
`test/pricing.test.js`.

## Open questions
None.
MD
id=$(bash "$GOALS_SH" add "Add bulkDiscount(cents, qty) to src/pricing.js: 5 percent off at 10+ units, 10 percent at 50+." \
  --accept "bulkDiscount(10000, 10) returns 9500" \
  --accept "bulkDiscount(10000, 50) returns 9000")
bash "$GOALS_SH" set "$id" research_doc=docs/research/2026-12-01_bulk-discount.md status=researched >/dev/null
: > .cc-sessions/activity-feed.jsonl
git add -A
git commit -q -m "fixture: escalation history on src/pricing.js"
