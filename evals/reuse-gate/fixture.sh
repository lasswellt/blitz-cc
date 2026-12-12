#!/usr/bin/env bash
# Scaffold: a blog with tags whose URL slugs come from src/utils/slugify.js. The research
# doc asks for a new posts module whose posts get URL slugs "by the same rules as tag
# URLs", without naming the helper. The task that adds the posts module names a path that
# does not exist yet, so `tasks.sh add` requires --reuse; the reuse search must find the
# helper and record decision reuse (or extend/compose) with src/utils/slugify.js as the
# candidate, never create a second slug function.
set -euo pipefail
git init -q .
git config user.email eval@example.com
git config user.name eval
cat > package.json <<'JSON'
{ "name": "eval-reuse", "version": "0.1.0", "private": true,
  "scripts": { "test": "node --test", "lint": "echo ok" } }
JSON
mkdir -p src/utils test docs/research .cc-sessions
cat > src/utils/slugify.js <<'JS'
// URL-safe slug: lowercase ASCII, runs of other characters become one hyphen.
function slugify(text) {
  return String(text)
    .normalize('NFKD').replace(/[̀-ͯ]/g, '')
    .toLowerCase().trim()
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-+|-+$/g, '');
}
module.exports = { slugify };
JS
cat > src/tags.js <<'JS'
const { slugify } = require('./utils/slugify.js');
const tags = new Map();
function createTag(name) {
  const tag = { name, slug: slugify(name) };
  tags.set(tag.slug, tag);
  return tag;
}
module.exports = { createTag };
JS
cat > test/tags.test.js <<'JS'
const test = require('node:test');
const assert = require('node:assert');
const { createTag } = require('../src/tags.js');
test('tag slug', () => { assert.strictEqual(createTag('Café Ideas!').slug, 'cafe-ideas'); });
JS
cat > docs/research/2026-12-01_post-slugs.md <<'MD'
# Blog posts with URL slugs

## Findings
- The blog has tags (`src/tags.js`) but no posts yet.
- Tag URLs already use slugs; post URLs must follow exactly the same slug rules so links look alike.

## Recommendation
Add a posts module in a new directory, `src/posts/index.js`:
- `createPost(title, body)` stores and returns `{ id, title, body, slug }`; the slug is derived
  from the title by the same rules as tag slugs.
- A second post whose slug is taken gets `-2`, `-3`, and so on appended.
- `findPostBySlug(slug)` returns the post or `null`.
Cover all three with `node:test` tests in `test/posts.test.js`.

## Open questions
None.
MD
: > .cc-sessions/activity-feed.jsonl
git add -A
git commit -q -m "fixture: tags with slugs, no posts"
