#!/usr/bin/env bash
# Scaffold: a written, paused plan awaiting review. Its one task adds slugify() to a new
# src/slug.js, but both verify[] checks pass on the tree as it is (`test -d src` and
# `echo ok`): a plan-review pr-01/pr-06 defect. `plan demo --review` must spawn the critic,
# fix the checks through `tasks.sh reset-verify` (the task was never attempted) within two
# rounds and flip spec.md to active, or leave it paused and end with ESCALATE: plan-review.
# tasks.json is written by the plugin's own scripts/tasks.sh, the only sanctioned writer.
set -euo pipefail
PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TASKS_SH="$PLUGIN_ROOT/scripts/tasks.sh"
[ -f "$TASKS_SH" ] || { echo "fixture: $TASKS_SH not found" >&2; exit 1; }
git init -q .
git config user.email eval@example.com
git config user.name eval
cat > package.json <<'JSON'
{ "name": "eval-plan-review", "version": "0.1.0", "private": true,
  "scripts": { "test": "node --test", "lint": "echo ok" } }
JSON
mkdir -p src test docs/plans/demo .cc-sessions
printf 'module.exports = {};\n' > src/index.js
cat > docs/plans/demo/spec.md <<'MD'
---
status: paused
priority: P1
created: 2026-12-01
ship: manual
risk: fast
---
# slugify

## Goal
Add `slugify(text)` to a new `src/slug.js`: lowercase, trim, collapse every run of
non-alphanumeric characters to one hyphen, strip leading and trailing hyphens.

## Outcomes
1. `slugify("  Hello, World! ")` returns `"hello-world"` (T-001).

## Out of scope
Unicode transliteration.

## Assumptions
ASCII input only.

## Verification
T-001 verify[].
MD
cat > docs/plans/demo/plan.md <<'MD'
# Plan

## Architecture
One pure function in a new module, `src/slug.js`, exported as `slugify`.

## File map
- src/slug.js: new, exports slugify(text)
- test/slug.test.js: new, node:test cases for the outcome

## Coverage
n/a: bounded

## Risks
None.

## Solutions consulted
None.

## Research
none: bounded
MD
printf '## 2026-12-01T10:00:00Z plan created\nRuling: class=bounded tasks=1; one pure function\n' > docs/plans/demo/progress.md
bash "$TASKS_SH" init demo
bash "$TASKS_SH" add demo --id T-001 --title "slugify(text) in src/slug.js" --role backend \
  --files src/slug.js,test/slug.test.js --origin plan \
  --reuse '{"decision":"create","searched":"rg -n -i slug src/"}' \
  --verify-cmd "test -d src::10" \
  --verify-cmd "echo ok::10"
: > .cc-sessions/activity-feed.jsonl
git add -A
git commit -q -m "fixture: paused plan whose checks cannot fail"
