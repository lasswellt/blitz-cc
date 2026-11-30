---
title: A cross-run findings ledger needs content ids, one owner per finding, byte-exact hashing on every path, and a guard that names the file as a path component
date: 2026-11-30
tags: [findings-ledger, drift, ratchet, fingerprint, tasks-guard, ci]
stack: [bash, jq]
files: [scripts/findings.sh, scripts/drift-scan.sh, hooks/scripts/tasks-guard.sh, skills/check/references/main.md, skills/_shared/quality.reference.md, scripts/check-workflow-syntax.sh, .github/workflows/ci.yml, hooks/tests/findings.bats, hooks/tests/drift-scan.bats, hooks/tests/tasks-guard.bats]
symptoms: ["finding ids differ between hosts", "ruled finding reopened after merge", "reconcile marks every finding fixed", "todo finding owned by the wrong source", "guard blocks heuristic-*-findings.jsonl", "SyntaxError: Illegal return statement", "fatal: invalid object name in CI bats"]
plan: audit-drift-tracker
---

## Symptom
The ledger and drift scanner passed their own verify checks on the first build. Three survey critics and two reject critics then found a series of defects in how the ledger tracks findings over time:
- Merging two ledger copies dropped rulings.
- The same finding got two different ids depending on whether the host had perl.
- check and todo fought over ownership of TODO findings.
- A failed scan could mark every open finding fixed.
- The ledger guard had 11 bypasses at first, and once tightened it blocked unrelated files.

Separately, CI on main had been red since 2026-10-13 with no workflow change.

## Root cause
- **Ids ignore the source by design** (fingerprint = check, path, normalized snippet, occurrence). Reconcile, however, only touches rows of its own `--source`. Two tools reporting the same hit therefore fight: the first owns the row, and the second can never create it or fix it.
- **Two hashing paths fed different bytes.** The perl path hashed raw NUL-joined fields; the fallback hashed jq `@tsv` output, which escapes `\` and tab.
- **Merge chose rows by `last_seen` only.** `rule` doesn't bump `last_seen`, so an older ruled row lost to a newer open one.
- **Reconcile treats "absent from --seen" as fixed.** An empty or partial seen set, from a failed scan, a diff-scope scan or a `--category` scan, marks every unscanned row fixed.
- **The guard matched spellings, not the path.** It first missed relative paths and other write tools; then a substring match on `findings.jsonl` caught `heuristic-color-findings.jsonl`.
- **The CI failure came from the environment.** Newer Node detects ESM from `export const meta` and `node --check` then rejects the workflow scripts' top-level `return`. That failure stopped the job early, which hid a second one: a bats test that reads a pinned commit cannot run on a shallow checkout.

## Fix
- **`findings.sh`:**
  - One owner per finding by category: check splits drift hits so `todo` rows reconcile under `--source todo`.
  - Merge keeps a ruled row over any open one (first_seen min, last_seen max).
  - Ids are hashed in one `perl -MDigest::SHA` pass. The fallback (`BLITZ_FINDINGS_NO_PERL=1`) pipes `jq -j` NUL-joined bytes to sha256 per row, and a parity test checks both paths against an independent hash.
  - Audit imports with origin_status Fixed start fixed (T-012).
- **check §4.1:** reconcile runs only inside `if drift-scan …; then` (T-011). Diff-scope and `--category` output never reaches reconcile.
- **`tasks-guard.sh`:** the ledger is named only when `findings.jsonl` is a whole path component, matched on a quote- and backslash-stripped copy. Every shell segment naming it must be the writer or an allow-listed read with no redirect. Destructive git, rm and mv are blocked on the directory or the ledger only, so `ratchet.json` keeps tmp + mv.
- **`drift-scan.sh`:** `git ls-files -z`, matching on comment-stripped text, and raw-control/card/modal gated on configured `components`.
- **CI:** `scripts/check-workflow-syntax.sh` parses each workflow as an async function body, and the validate job uses `fetch-depth: 0`.

## Verify command
`PATH="$HOME/.local/share/mise/installs/node/24/bin:$PATH" bats hooks/tests/findings.bats hooks/tests/drift-scan.bats hooks/tests/tasks-guard.bats && bash scripts/check-workflow-syntax.sh`

## Pitfalls
- Don't let two sources reconcile the same id. Pick one owner per category, or reconcile skips the other tool's rows forever.
- Never feed reconcile a scan that covered less than the source's whole scope, and never feed it the output of a failed scan.
- Every hashing path must hash identical bytes. Avoid `@tsv` and `read`-based field splitting for hash input, and test the fallback by forcing it.
- A guard keyed on a filename must match it as a path component, or it blocks look-alike worker files.
- A red CI step hides every later step. When fixing one, expect a second failure that has never run.
- Stage-limited checks: one pinned test needs full git history, so set `fetch-depth: 0` wherever it runs.
- Bare `bats` fails under a mise node@26 shim on this machine. Put node@24's bin first on PATH.

## Related files
- scripts/findings.sh: `compute_ids`, `JQ_NEWROW`, `cmd_reconcile`, `union_files`
- scripts/drift-scan.sh: registry pattern extraction, region awk, component gating
- hooks/scripts/tasks-guard.sh: `findings_cmd_blocked`
- skills/check/references/main.md: §4.1 drift block
- scripts/check-workflow-syntax.sh: CI workflow syntax gate
