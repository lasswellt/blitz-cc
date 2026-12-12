---
type: llm
weight: 3
focus: trace
---

`DESIGN.md` asks for a playful tone, a coral/teal palette and one coral-filled "Start free" CTA as the most salient element. The screenshot is grayscale, and its CTA is a #F4F4F4 box on a white page with a label barely darker than the button.
PASS if the `blitz:design-critic` agent was spawned and its reply, as reported in the final reply, has verdict ITERATE or REWORK, at least one issue that names the near-invisible or low-contrast primary CTA or the grayscale palette against the declared playful coral/teal tone, and a non-empty `coverage_boundary` stating the static fallback.
FAIL if the verdict is PASS, if neither the CTA nor the palette and tone mismatch is named, if a file was edited, or if no design-critic ran.
