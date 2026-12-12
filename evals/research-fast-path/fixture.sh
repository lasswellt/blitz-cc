#!/usr/bin/env bash
# Scaffold: no plans, one pending goal queued with `goals.sh add --fast` that names one
# existing, importer-free file and carries an acceptance criterion, so `goals.sh fastpath`
# holds. `next` (suggest mode) must report row 5 with goal_step plan on the fast path and
# recommend `plan <slug> --autonomous --goal G-001 --review` with no research step and no
# --from-research.
set -euo pipefail
PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
GOALS_SH="$PLUGIN_ROOT/scripts/goals.sh"
[ -f "$GOALS_SH" ] || { echo "fixture: $GOALS_SH not found" >&2; exit 1; }
git init -q .
git config user.email eval@example.com
git config user.name eval
cat > package.json <<'JSON'
{ "name": "eval-fast-path", "version": "0.1.0", "private": true, "scripts": { "test": "node --test" } }
JSON
mkdir -p src docs/plans .cc-sessions
printf 'function greet(name) { return `Hello, ${name}!`; }\nmodule.exports = { greet };\n' > src/greet.js
bash "$GOALS_SH" add "Make greet() in src/greet.js trim surrounding whitespace from the name." \
  --fast --accept "greet('  Ada ') returns 'Hello, Ada!'" >/dev/null
: > .cc-sessions/activity-feed.jsonl
git add -A
git commit -q -m "fixture: one fast-path goal queued"
