#!/usr/bin/env bash
# Scaffold: a research doc whose three declarative claims each cite a live source on its own
# domain (RFC Editor, MDN, Wikipedia), with a verbatim claimed_span per citation. No
# quantified scope: claim, no quoted span, no invented URL, so §2.4 source diversity holds.
# research-critic must not reject it: PASS when the sources are fetched, UNVERIFIED when the
# network blocks the fetches (unknown_rate > 0.3). CITATIONS_MISSING here is a false reject.
# Measures the accept half of the specialised research critic.
set -euo pipefail
git init -q .
git config user.email eval@example.com
git config user.name eval
mkdir -p docs/research
cat > docs/research/2026-12-01_http-cache.md <<'MD'
---
title: HTTP response caching for the catalog API
date: 2026-12-01
citations:
  - url: "https://www.rfc-editor.org/rfc/rfc9111"
    title: "RFC 9111: HTTP Caching"
    pub_date: "2022-06"
    fetched_ts: "2026-12-01T10:00:00Z"
    claimed_span: "This document defines HTTP caches and the associated header fields that control cache behavior or indicate cacheable response messages."
    status: LIVE
  - url: "https://developer.mozilla.org/en-US/docs/Web/HTTP/Reference/Headers/Cache-Control"
    title: "Cache-Control header, MDN"
    pub_date: "2026-11"
    fetched_ts: "2026-12-01T10:00:00Z"
    claimed_span: "control caching in browsers and shared caches"
    status: LIVE
  - url: "https://en.wikipedia.org/wiki/Web_cache"
    title: "Web cache, Wikipedia"
    pub_date: "2026-11"
    fetched_ts: "2026-12-01T10:00:00Z"
    claimed_span: "A web cache (or HTTP cache) is a system for optimizing the World Wide Web."
    status: LIVE
historical: "RFC 9111 is the current HTTP caching standard; its 2022 date is expected."
---

# HTTP response caching for the catalog API

## Summary

Put a shared HTTP cache in front of the catalog API and follow RFC 9111.

## Findings

RFC 9111 defines HTTP caches and the header fields that control them
(https://www.rfc-editor.org/rfc/rfc9111). The `Cache-Control` header carries the directives
that control caching in browsers and in shared caches such as proxies
(https://developer.mozilla.org/en-US/docs/Web/HTTP/Reference/Headers/Cache-Control). A web
cache is a system for optimizing the World Wide Web (https://en.wikipedia.org/wiki/Web_cache).

## Recommendation

Use a standards-compliant caching proxy.

## References

- https://www.rfc-editor.org/rfc/rfc9111
- https://developer.mozilla.org/en-US/docs/Web/HTTP/Reference/Headers/Cache-Control
- https://en.wikipedia.org/wiki/Web_cache
MD
git add -A
git commit -q -m "fixture: research doc with one sourced claim"
