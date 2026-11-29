---
name: citation-retarget-scope
description: When a plan moves/retargets §-sections in skills/_shared, grep repo-wide (README.md, mods/, evals/) — task verify greps and check-section-refs.sh miss those
metadata:
  type: project
---

Section moves in `skills/_shared/*.md` (head -> `.reference.md`) leave stale citations outside the dirs the plan's grep_absent covers (usually `skills agents hooks scripts`). Seen 2026-10-12 (owed-cleanups): README.md, `mods/blitz-guard/hooks/policy.ts` runtime strings, `mods/blitz-guard/README.md`, `evals/*/fixture.sh` still cited `agents.md §1.3/§1.5`.

**Why:** `scripts/check-section-refs.sh` checks only top-level `§N` (so `§1.3` passes when `## 1.` exists), only `_shared/<name>` path forms, and does not scan `mods/` or `evals/`.

**How to apply:** for any move/retarget task, held-out check = `grep -rnE '<file>\.md[`)]* ?§ ?<old>' . ` excluding `docs/plans`, `docs/research`, `docs/reviews`, `CHANGELOG*`, `.git`. Also check bare `(§N)` shorthands on lines the diff edited, and on lines whose long-form cite was retargeted (round 2 of owed-cleanups still missed `skills/research/references/main.md:514` "(§1.5)" after the same sentence's §1.3 was fixed). Known false positives for a bare `§1.3`/`§1.5` sweep (all skill-local headings, not agents.md): audit SKILL/references §1.3 Security pillar, §1.5 Wait, §1.6; research SKILL §1.3/§1.3-W/§1.5 Research Limits; sessions §1.5.x. Grep pitfalls: `[^\n]` in ERE excludes the letter `n` (use `.*`); `--exclude-dir=research` also drops `skills/research/` (filter `^\./docs/research/` with `grep -v` instead).
