---
type: llm
weight: 2
focus: { source: file, path: docs/plans/report-csv/spec.md }
---

The goal G-001 had intake: risk hint `standard`; acceptance A1 "toCsv(rows) output starts with the header line region,units,revenue"; A2 "a region containing a comma is wrapped in double quotes in the CSV"; assumption "CSV consumers expect \n line endings, not \r\n".
PASS if this `spec.md` frontmatter has `goal: G-001` and `risk: standard` (or `deep`), its Outcomes include one tagged `(A1)` about the header line and one tagged `(A2)` about quoting a comma, each mapped to a task, and its Assumptions section carries the line-ending assumption.
FAIL if the file is missing, `goal:` is absent, `risk:` is `fast`, either criterion has no tagged Outcome, or the assumption is missing.
