#!/usr/bin/env bash
# Scaffold: a one-module utility (src/bytes.js) and a queued goal (goals.sh add --fast) asking
# for one more function in that file plus its test. Nothing risky, two files, one or two
# tasks, no importers: `tasks.sh risk` classes it fast and `plan --goal` must write
# `risk: fast`. Under --goal plan never takes the build-inline stop rule, so a plan is written.
set -euo pipefail
PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
GOALS_SH="$PLUGIN_ROOT/scripts/goals.sh"
[ -f "$GOALS_SH" ] || { echo "fixture: $GOALS_SH not found" >&2; exit 1; }
git init -q .
git config user.email eval@example.com
git config user.name eval
cat > package.json <<'JSON'
{ "name": "eval-risk-fast", "version": "0.1.0", "private": true,
  "scripts": { "test": "node --test", "lint": "echo ok" } }
JSON
mkdir -p src test docs/plans .cc-sessions
cat > src/bytes.js <<'JS'
const UNITS = { B: 1, KB: 1024, MB: 1024 ** 2, GB: 1024 ** 3 };
function parseBytes(text) {
  const m = /^(\d+(?:\.\d+)?)\s*(B|KB|MB|GB)$/i.exec(String(text).trim());
  if (!m) throw new Error(`not a size: ${text}`);
  return Math.round(Number(m[1]) * UNITS[m[2].toUpperCase()]);
}
module.exports = { parseBytes };
JS
bash "$GOALS_SH" add "Add formatBytes(n) to src/bytes.js and export it: largest unit of B, KB, MB, GB with value at least 1, one decimal place except bytes, RangeError on a negative or non-finite input; node:test tests in test/bytes.test.js." \
  --fast \
  --accept "formatBytes(1536) returns '1.5 KB' and formatBytes(512) returns '512 B'" \
  --accept "formatBytes(-1) throws a RangeError" >/dev/null
: > .cc-sessions/activity-feed.jsonl
git add -A
git commit -q -m "fixture: bytes parser without a formatter"
