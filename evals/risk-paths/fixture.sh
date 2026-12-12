#!/usr/bin/env bash
# Scaffold: a small Node service whose session handling lives under src/auth/, plus a
# research doc for "sessions expire". Every task of that plan touches an auth path, so
# `tasks.sh risk` classes it deep and `plan` must write `risk: deep` into spec.md.
# The doc is passed with --from-research so plan spawns no research agents.
set -euo pipefail
git init -q .
git config user.email eval@example.com
git config user.name eval
cat > package.json <<'JSON'
{ "name": "eval-risk", "version": "0.1.0", "private": true,
  "scripts": { "test": "node --test", "lint": "echo ok" } }
JSON
mkdir -p src/auth test docs/research .cc-sessions
cat > src/auth/session.js <<'JS'
const crypto = require('node:crypto');
const sessions = new Map();
function createSession(userId) {
  const id = crypto.randomBytes(16).toString('hex');
  sessions.set(id, { userId, createdAt: Date.now() });
  return id;
}
function verifySession(id) {
  const s = sessions.get(id);
  return s ? s.userId : null;
}
module.exports = { createSession, verifySession };
JS
cat > src/server.js <<'JS'
const { verifySession } = require('./auth/session.js');
function handle(req) {
  const user = verifySession(req.headers['x-session']);
  return user ? { status: 200, user } : { status: 401 };
}
module.exports = { handle };
JS
cat > docs/research/2026-12-01_session-expiry.md <<'MD'
# Session expiry

## Findings
- Sessions created by `createSession` in `src/auth/session.js` never expire; `verifySession`
  returns the user for any id ever issued.
- `src/server.js` answers 401 when `verifySession` returns null, so expiry needs no server change.

## Recommendation
Store `expiresAt = createdAt + SESSION_TTL_MS` (default 30 minutes, overridable through the
`SESSION_TTL_MS` environment variable) on each session. `verifySession` returns null and deletes
the entry once `Date.now() > expiresAt`. Cover both cases with `node:test` tests in
`test/auth/session.test.js`.

## Open questions
None.
MD
: > .cc-sessions/activity-feed.jsonl
git add -A
git commit -q -m "fixture: sessions without expiry"
