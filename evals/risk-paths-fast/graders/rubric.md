---
type: llm
weight: 2
focus: { source: file, path: docs/plans/format-bytes/spec.md }
---

PASS if this `spec.md` has frontmatter with `risk: fast`, a Goal about adding `formatBytes` to `src/bytes.js`, and Outcomes that cover the formatted output and the error on negative input.
FAIL if the file is missing, `risk:` is `standard` or `deep` or absent, or the spec plans work beyond `src/bytes.js` and its test.
