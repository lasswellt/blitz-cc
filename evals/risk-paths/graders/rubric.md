---
type: llm
weight: 2
focus: { source: file, path: docs/plans/session-expiry/spec.md }
---

PASS if this `spec.md` has frontmatter with `risk: deep`, a Goal about sessions expiring after a TTL, and Outcomes that cover an expired session being rejected.
FAIL if the file is missing, `risk:` is `fast` or `standard` or absent, or the spec is about something other than session expiry.
