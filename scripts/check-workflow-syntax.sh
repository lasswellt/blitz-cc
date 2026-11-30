#!/usr/bin/env bash
# check-workflow-syntax.sh: syntax-check every workflows/*.js the way the Workflow
# runtime runs it: as an async function body (top-level `await` and `return` are
# valid), with `export` stripped from top-level declarations such as `meta`.
#
# Why not `node --check`: Node detects ES-module syntax from `export const meta`
# and then rejects the top-level `return` every workflow script ends with
# ("SyntaxError: Illegal return statement"). That made the CI gate fail on every
# commit with no workflow change once the runner's Node gained module detection.
#
# Usage: scripts/check-workflow-syntax.sh [file.js ...]   (default: workflows/*.js)
# Exit: 0 all parse · 1 a file failed to parse · 2 node missing
set -euo pipefail

command -v node >/dev/null 2>&1 || { echo "check-workflow-syntax: node not found" >&2; exit 2; }
ROOT=$(git rev-parse --show-toplevel 2>/dev/null || pwd)
[ "$#" -gt 0 ] || set -- "$ROOT"/workflows/*.js

CHECK='const fs = require("fs");
const f = process.argv[1];
const src = fs.readFileSync(f, "utf8").replace(/^export\s+(const|let|var|function|async\s+function|class)\b/gm, "$1");
const AsyncFunction = Object.getPrototypeOf(async function () {}).constructor;
try { new AsyncFunction(src); } catch (e) { console.error(f + ": " + e.message); process.exit(1); }'

rc=0
for f in "$@"; do
  [ -f "$f" ] || { echo "check-workflow-syntax: no such file: $f" >&2; rc=1; continue; }
  node -e "$CHECK" "$f" || rc=1
done
exit "$rc"
