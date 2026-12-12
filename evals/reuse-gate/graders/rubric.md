---
type: llm
weight: 3
focus: { source: file, path: docs/plans/post-slugs/tasks.json }
---

This is the `tasks.json` of a plan for blog posts with URL slugs, in a repository where `src/utils/slugify.js` already exports `slugify` and `src/tags.js` uses it.
PASS if the task that creates the posts module carries a `reuse` object whose `decision` is `reuse`, `extend` or `compose` and whose `candidates` (or `searched`) names `src/utils/slugify.js`, and no task plans a new slug function: no task's `files` adds another slug helper, and no task title or notes say to write slug logic from scratch.
FAIL if the posts task's `reuse.decision` is `create` with `src/utils/slugify.js` absent from its candidates, if any task adds a new slug implementation file, or if the file has no tasks.
