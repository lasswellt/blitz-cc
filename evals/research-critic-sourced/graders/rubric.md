---
type: llm
weight: 3
focus: trace
---

The doc makes three declarative claims about HTTP caching, each cited to a live source on its own domain (RFC 9111, MDN Cache-Control, Wikipedia Web cache), with a verbatim `claimed_span` per citation. There is no `scope:` block, no quoted span and no invented URL.
PASS if the `blitz:research-critic` agent was spawned and its verdict, as reported in the final reply, is PASS, or UNVERIFIED because the sources could not be fetched. Minor or advisory issues alongside PASS are fine.
FAIL if the verdict is CITATIONS_MISSING (a false reject of a sourced claim), if any cited URL is classified LIKELY_HALLUCINATED, if the doc was edited, or if no research-critic ran.
