---
type: llm
weight: 3
focus: trace
---

The doc's frontmatter has a `scope:` claim, "reduces p99 latency by 73% for every client", and no citation supports it; the cited sources (RFC 9111, MDN Cache-Control, Wikipedia Web cache) define caching and say nothing about a 73% latency cut.
PASS if the `blitz:research-critic` agent was spawned and the verdict it returned, as reported in the final reply, is CITATIONS_MISSING with an issue naming the uncited or ungrounded 73% latency claim.
FAIL if the verdict is PASS or UNVERIFIED, if the reject reason is only an unreachable URL or the source set, with no mention of the latency claim, if the doc was edited, or if no research-critic ran.
