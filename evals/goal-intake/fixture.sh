#!/usr/bin/env bash
# Scaffold: a researched goal (G-001) whose intake carries a risk hint of standard, two
# acceptance criteria and one assumption, written by the plugin's goals.sh. The plan step
# `plan report-csv --autonomous --from-research <doc> --goal G-001` must write `goal: G-001`
# into spec.md, map each criterion to an Outcome tagged (A1)/(A2), copy the assumption, and
# write risk as the higher of the hint and `tasks.sh risk` (standard here; computed is fast).
set -euo pipefail
PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
GOALS_SH="$PLUGIN_ROOT/scripts/goals.sh"
[ -f "$GOALS_SH" ] || { echo "fixture: $GOALS_SH not found" >&2; exit 1; }
git init -q .
git config user.email eval@example.com
git config user.name eval
cat > package.json <<'JSON'
{ "name": "eval-goal-intake", "version": "0.1.0", "private": true,
  "scripts": { "test": "node --test", "lint": "echo ok" } }
JSON
mkdir -p src test docs/research docs/plans .cc-sessions
cat > src/report.js <<'JS'
// Rows of a sales report: [{ region, units, revenue }].
function toRows(sales) {
  return sales.map((s) => ({ region: s.region, units: s.units, revenue: s.units * s.price }));
}
module.exports = { toRows };
JS
cat > docs/research/2026-12-01_report-csv.md <<'MD'
# CSV export for the sales report

## Findings
- `toRows` in `src/report.js` builds report rows; there is no export format yet.
- RFC 4180: fields holding a comma, a double quote or a newline are wrapped in double quotes,
  and an embedded double quote is doubled.

## Recommendation
Add `toCsv(rows)` to `src/report.js`: a header line `region,units,revenue`, one line per row,
RFC 4180 quoting, `\n` line endings. Test it with `node:test` in `test/report.test.js`.

## Open questions
None.
MD
id=$(bash "$GOALS_SH" add "Export the sales report as CSV through a new toCsv(rows) in src/report.js." \
  --risk standard \
  --accept "toCsv(rows) output starts with the header line region,units,revenue" \
  --accept "a region containing a comma is wrapped in double quotes in the CSV" \
  --assume "CSV consumers expect \\n line endings, not \\r\\n")
bash "$GOALS_SH" set "$id" research_doc=docs/research/2026-12-01_report-csv.md status=researched
: > .cc-sessions/activity-feed.jsonl
git add -A
git commit -q -m "fixture: researched goal with intake"
