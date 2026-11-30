---
name: drift-scan-heldout
description: drift-scan.sh scans the enclosing git root, so held-out checks on hooks/tests/fixtures/drift must copy it into a fresh git repo first
metadata:
  type: project
---

`scripts/drift-scan.sh` walks git-tracked files of the enclosing repo, not cwd. Running it from `hooks/tests/fixtures/drift` scans all of blitz-cc (83 hits) and looks like an exclusion failure.

**Why:** a false held-out failure against T-006 nearly got reported on 2026-11-30.
**How to apply:** `cp -a hooks/tests/fixtures/drift/. $SCRATCH/repo && cd $SCRATCH/repo && git init -q && git add -A` before the scan (as drift-scan.bats does). Expected: 11 hits, none from dist/, tokens.css, packages/ui. Related: [[shared-tasks-json]].
