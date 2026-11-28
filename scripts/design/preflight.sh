#!/usr/bin/env bash
set -uo pipefail
# design-lane availability gate (DEP-1).
#
# Classifies the design pillar's two lanes and reports loudly so a run can
# NEVER return silent-green when the semantic (vendored impeccable) lane did
# not execute. The deterministic regex lane needs nothing external and always
# runs; the semantic lane needs impeccable resolved FROM THE TARGET PROJECT
# (the repo under review), pinned to $PIN.
#
# impeccable is never a dependency of the Blitz plugin itself. The registry rows
# run the `impeccable` binary found on PATH, with no package launcher; callers
# prepend the target project's node_modules/.bin to PATH so a project-local copy
# wins over a global one. It resolves from the target project first, then from a
# global install. On OK this script prints the resolved binary as `bin=`. Its
# optional puppeteer dependency is only for rendered-URL mode; the file-mode
# `detect` the rows use needs no browser. This script never installs anything.
#
# BLITZ_IMPECCABLE_GLOBAL_ROOT overrides the global node_modules directory
# (default: `npm root -g`); tests point it at an empty dir to stay hermetic.
#
# Usage:  scripts/design/preflight.sh [TARGET_DIR]   (default: $PWD)
# Output: one `DESIGN_LANE_STATUS …` line on stdout (machine-readable);
#         a `DESIGN_LANE_UNAVAILABLE: …` line on stderr when the semantic lane
#         is unavailable. Exit code is always 0; the caller decides gating.

PIN="2.3.2"
TARGET="${1:-$PWD}"
status_det="OK"          # blitz regex rows, always runnable
status_sem="UNKNOWN"     # vendored impeccable rows
reason=""

# Deterministic tier just needs grep (always present).
if ! command -v grep >/dev/null 2>&1; then
  echo "DESIGN_LANE_STATUS deterministic=UNAVAILABLE semantic=UNKNOWN reason=\"grep missing\""
  echo "DESIGN_DETERMINISTIC_UNAVAILABLE: grep not found" >&2
  exit 0
fi

# Semantic tier: impeccable must resolve to the exact pin, from the target
# project if it has its own copy (that is the one the PATH rule runs), else globally.
source=""
bin=""
if ! command -v node >/dev/null 2>&1; then
  status_sem="UNKNOWN"; reason="node not found; cannot resolve impeccable"
elif resolved=$(node -e "try{process.stdout.write(require(require.resolve('impeccable/package.json',{paths:[process.argv[1]]})).version)}catch(e){process.exit(1)}" "$TARGET" 2>/dev/null); then
  source="project"
  [ -f "$TARGET/node_modules/.bin/impeccable" ] && bin="$TARGET/node_modules/.bin/impeccable"
  if [ "$resolved" = "$PIN" ]; then
    status_sem="OK"
  else
    status_sem="VERSION_MISMATCH"
    reason="impeccable resolved ${resolved} in target project, expected ${PIN}; install impeccable ${PIN} in the target project per its own install instructions"
  fi
else
  groot="${BLITZ_IMPECCABLE_GLOBAL_ROOT-$(npm root -g 2>/dev/null)}"
  gver=""
  if [ -n "$groot" ] && [ -f "$groot/impeccable/package.json" ]; then
    gver=$(node -e "try{process.stdout.write(require(process.argv[1]).version)}catch(e){process.exit(1)}" "$groot/impeccable/package.json" 2>/dev/null || true)
  fi
  if [ -n "$gver" ]; then
    source="global"
    bin=$(command -v impeccable 2>/dev/null || true)
    if [ "$gver" = "$PIN" ]; then
      status_sem="OK"
    else
      status_sem="VERSION_MISMATCH"
      reason="impeccable resolved ${gver} globally, expected ${PIN}; install impeccable ${PIN} globally per its own install instructions"
    fi
  else
    status_sem="ABSENT"
    reason="impeccable ${PIN} not found in the target project or globally; install it per its own install instructions (project-local or global)"
  fi
fi

echo "DESIGN_LANE_STATUS deterministic=${status_det} semantic=${status_sem}${source:+ source=${source}}${bin:+ bin=${bin}}${reason:+ reason=\"$reason\"}"
if [ "$status_sem" != "OK" ]; then
  echo "DESIGN_LANE_UNAVAILABLE: semantic (vendored impeccable) lane skipped: ${reason}. Deterministic regex rows still ran." >&2
fi
exit 0
