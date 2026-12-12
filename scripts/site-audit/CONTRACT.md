# site-audit collector contract

The interface between `scripts/site-audit.sh`, the shared library `scripts/site-audit/lib.mjs` and every collector module `scripts/site-audit/<sub>.mjs`. A collector that follows it composes with the others, with the `/blitz:site-audit` skill and with the `coverage --check` gate. When a module needs more than this file defines, append a section for that module at the end; never change a shared section to suit one module.

## Module interface

- One file per subcommand: `scripts/site-audit/<sub>.mjs`, Node ESM, Node built-ins plus Playwright only. No image libraries, no network installs, no `npx`.
- Each module exports `async function main(argv)` and a `USAGE` string, and ends with `runCli(import.meta.url, main, USAGE)`. `main` returns the exit code (or nothing for 0) and throws the typed errors below. Importing a module never runs it.
- Parse flags with `parseCli(argv, { options: { ...extra }, requireUrl })`. It applies `util.parseArgs` in strict mode, so an unknown flag is a usage error. Keys come back camelCased (`--max-pages` becomes `maxPages`).
- Call `prepareOut(opts.out)` before writing anything. It refuses an `--out` that holds git-tracked files or is the work-tree root (exit 2), warns on stderr when the path is inside a work tree and not gitignored, and creates `state/` and `screenshots/`.
- Open browsers with `launchBrowser()` and contexts with `newContext(browser, { width, scheme, stubWrites, allowThirdParty, limiter, origin })`. Never call `browser.newContext` directly: the write blocker and the in-page kit are installed only by `newContext`.
- Create one limiter per process with `createRateLimiter(opts.rate)` and pass it to every context and to `httpRequest`.
- Before exiting, call `flushRunEvents(opts.out, events, '<sub>')` for every context, so `run.json` reports blocked writes.
- Read and write state only through `readJson`, `readJsonl`, `writeJsonAtomic`, `writeJsonlAtomic`, `appendJsonl` and `updateJson`. Paths come from `statePaths(out)`.
- Probe codes come from `registry.json` (`probeInfo(code)` throws for an unknown code). Add a code to the registry rather than inventing one inline.

## Exit codes

| Code | Meaning | Error class |
|---|---|---|
| 0 | ok (also `--help`) | |
| 1 | unexpected internal error (stack with `SITE_AUDIT_DEBUG=1`) | any other error |
| 2 | usage: bad flag or value, refused `--out` | `UsageError` |
| 3 | tool missing, the caller records a skip: Node, Playwright, Chromium, or a subcommand module not installed | `ToolMissingError` |
| 4 | gate failed: `coverage --check`, or a precondition such as an unreachable target | `GateError` |

`site-audit.sh` exits 2 for no subcommand or an unknown one, and 3 when `node` is missing or older than 18, or when `<sub>.mjs` does not exist.

## Common flags

| Flag | Default | Meaning |
|---|---|---|
| `--url <url>` | none | Target; normalised (see URL rules). Sets `opts.origin` and `opts.host`. |
| `--out <dir>` | `docs/audits/website/<host>` under the current directory | Output root. |
| `--rate <req/s>` | 2 | Same-origin navigations and Node requests per second; 0 disables the limit. |
| `--stub-writes` | off | Fulfil blocked writes with 204 instead of aborting them. |
| `--allow-third-party` | off | Let analytics and pixel hosts load. |
| `--max-pages N` | 200 | Page cap. Reaching it is always recorded as a gap. |
| `--resume` | off | Continue from `state/` instead of starting over. |
| `-h`, `--help` | | Usage on stdout, exit 0. |

## Safety model (lib.mjs)

- Write blocker: `context.route('**/*')` covers every page, popup and worker of the context. It is an allowlist: only `SAFE_METHODS` (GET, HEAD, OPTIONS) are sent; every other method to any origin (POST, PUT, PATCH, DELETE, PURGE, MKCOL, custom verbs) is aborted with `blockedbyclient`, or fulfilled with an empty 204 under `--stub-writes`. Each one is recorded in `events.blockedWrites` as `{method, url, page, action: 'aborted'|'stubbed'}` and printed on stderr as `BLOCKED_WRITE {json}` (silenced with `SITE_AUDIT_QUIET=1`). Service workers are blocked and downloads refused at context level.
- In-page guard (`inPageGuardScript`, installed by `installWriteBlocker` in every frame and prepended to every worker script): requests a page sends while it unloads never reach the route, so they are stopped before they are made. `fetch` with a method outside `SAFE_METHODS` rejects with a TypeError (resolves an empty 204 under `--stub-writes`); `keepalive` is stripped from every `fetch` and `Request`; `navigator.sendBeacon` sends nothing and returns true (method `BEACON`); `WebSocket` and `WebTransport` never connect, in pages and in workers (methods `WEBSOCKET`, `WEBTRANSPORT`); `window.open` loads nothing and returns null. Worker scripts are marked with the `__site_audit_worker` query parameter, fetched unmarked by the route and served with the guard first; blob: and data: workers are rebuilt in place; a worker started from inside a worker is refused (Playwright routes none of its requests). Guard reports reach the sink through the `__siteAuditRecord` binding, or from workers through `GUARD_PATH` (`/__site_audit__/`), which the route answers itself on every origin. Stops made in `pagehide` or `visibilitychange` may go unreported, since the page is gone; they are still never sent. `events.workers` lists `{url, action: 'guarded'|'refused', reason}`.
- WebSocket route: where the loaded Playwright has `context.routeWebSocket` (1.48 and later), every socket the context opens is also closed by the route (method `WEBSOCKET`). Without it the in-page guard is the only layer: `installWriteBlocker` warns once on stderr, and `doctor` sets `tools.websocketRouting: {ok: false, reason}` and adds `websocketRoutingGap(context, version)` (`{item: "websocket blocking", reason}`) to the report and to `run.json` `gaps`, which `coverage` reports under `not_testable_here`.
- New windows and refused navigations: the first navigation of any new window (`window.open`, `target=_blank` link or form) is aborted before it is sent, recorded in `events.popups` and the window closed. Navigations in any frame to a skip-pattern or deny-pattern URL (`urlVerdict`) are aborted and recorded in `events.blockedNavigations` as `{url, reason, page}`.
- `guardedPress(page, selector, {origin})` presses a control the safe way: never a form submit button, never a link whose target `urlVerdict` refuses (same-page fragments and `javascript:` links pass), and with a page route that cancels every main-frame navigation the press starts. It returns `{pressed, reason, navigations}`. Collectors that press controls outside sweep (a11y dialog triggers, capture theme toggles) use it.
- Third-party analytics and pixel hosts (`THIRD_PARTY_BLOCKLIST`, host-suffix match) are aborted and recorded in `events.thirdParty` unless `--allow-third-party` is set.
- Native dialogs are dismissed (`events.dialogs`). Downloads are cancelled (`events.downloads`). Popups are recorded with their opener and never loaded (`events.popups`). Clicks on `mailto:`, `tel:` and `sms:` links are recorded in `events.external` and never followed.
- `urlVerdict(url, { origin })` decides whether a URL may be visited. It returns `{visit, reason, url}` with reason `mailto`, `tel`, `non-http`, `off-site`, `file-extension:<ext>`, `skip-pattern` (`SKIP_RE`: sign-out, auth callbacks) or `deny-pattern` (`DENY_RE`: delete, unsubscribe, payment, checkout submission, cart mutation).
- `clickVerdict(name)` decides whether a control may be pressed. Unnamed controls are never pressed (`unnamed`). `DESTRUCTIVE_RE` is a case-insensitive substring match (`destructive:<word>`), deliberately broad: `delete|remove|revoke|archive|cancel|reject|approve|publish|send|pay|refund|merge|reset|import|sign out|log out|subscribe|purchase|buy|checkout`, with optional space or hyphen in the sign-out and log-out forms.
- Form submit buttons are pressed only inside a `newContext` context, so the write blocker is always active.
- `httpRequest` (Node side) refuses any method other than GET and HEAD.

## Navigation, settling, capture

- `gotoWithRetry(page, url, { retries = 2, timeout = 30000, waitUntil = 'domcontentloaded' })` retries navigation timeouts only, with linear backoff, and returns `{response, retried}`.
- `settle(page)` runs five steps and returns `{ready, networkIdle, scrolled, assets, stable, ms}`:
  1. a readiness wait: no `BUSY_SELECTOR` match, up to 15 s;
  2. a bounded `networkidle` attempt, up to 5 s;
  3. a scroll in 600 px steps, then back to the top;
  4. pending images (3 s cap), `document.fonts.ready` and finite animations (2 s cap);
  5. a 500 ms text-length and rect-hash stability poll, up to 6 s.
- `fullPageShot(page, file)` expands the tallest inner scroll container and its ancestors, and restores their inline styles in `finally`. It shoots with `fullPage: true, scale: 'css'` and checks the PNG IHDR height. It returns `{file, mode: 'document'|'expanded'|'viewport-fallback', width, height, contentHeight, short, code, error}`; `code` is `CAPTURE_SHORT` when the shot is shorter than the content or fell back to a viewport shot.
- Viewport profiles: `VIEWPORT_WIDTHS` = 1920, 1440, 768, 390, 375 (heights 1080, 900, 1024, 844, 812). Widths of 480 or less get `isMobile` and `hasTouch`. `SCHEMES` = `light`, `dark`, applied as `colorScheme`.

## In-page kit

`newContext` injects `PAGE_KIT_SCRIPT` into every frame. Pages created any other way call `ensurePageKit(page)`. Inside `page.evaluate`, use the kit as `window.__siteAudit`:

- `cssPath(el)`: a stable selector. It prefers a unique id that does not look generated, or a `data-testid`/`data-test`/`data-qa` attribute; otherwise `tag:nth-of-type()` segments up to `body`. Class names are never used.
- `color.parseColor(str)`: any CSS colour, parsed through canvas `fillStyle`, as `[r, g, b, a]`.
- `color.composite(el, fg?)`: `{bg, fg, uncertain, variants}`. Each ancestor background (colour, with its gradient average painted over it) is composited over white, and each ancestor's opacity is applied to its whole group. An ancestor's absolutely positioned `::before`/`::after` that covers the element with a plain colour (a scrim) is composited after that ancestor. `uncertain` is set when a `url()` background image is involved, or when a positioned pseudo-element paints an image, a gradient or a partial box over the element. `variants` holds one `{bg, fg}` per stop of the innermost gradient in the chain (empty without one).
- `color.textContrast(el)`: `{ratio, threshold, pass, large, fg, bg, uncertain}`. The threshold is 4.5, or 3 for large text (at least 24 px, or at least 18.66 px and bold). Over a gradient the text is tested against every stop: it passes when every stop passes, fails with the best stop's ratio when every stop fails, and is `uncertain` when the stops straddle the threshold.
- `color.layerOf(style)`: `{color, image, stops}` for one element's background; `stops` lists the gradient stops (null without a gradient).
- `color.gradientStops(bgImage)` lists every gradient stop colour; `color.gradientAverage(bgImage)` averages them with premultiplied alpha. Also available: `color.contrastRatio`, `luminance`, `over`, `overRgba`, `mix`, `isLargeText`, `thresholdFor(kind, large)` (`nontext` is 3), and `groupOpacity(el)`.

The same pure functions are available in Node as `color` (whose parser accepts `rgb()`, `rgba()`, hex and `transparent`).

## URL rules

`normalizeUrl(url, base?)` returns an absolute http(s) URL, or null for anything else. It:

- drops the hash and any credentials;
- lowercases the host and drops the default port;
- removes the tracking parameters `utm_*`, `gclid`, `fbclid`, `msclkid`, `dclid`, `gbraid`, `wbraid`, `mc_cid`, `mc_eid` and `ref`;
- sorts the remaining parameters;
- strips trailing slashes except on the root path.

Every URL stored in state is normalised.

## State files (`<out>/`)

All JSON is written atomically: a temp file in the same directory, fsync, then rename. A JSONL append is one `appendFileSync` call per batch. A torn last line is ignored on read.

| File | Writer | Shape |
|---|---|---|
| `state/run.json` | doctor, then every collector through `flushRunEvents` | `{tool, url, origin, host, out, startedAt, updatedAt, options: {rate, stubWrites, allowThirdParty, maxPages, resume}, tools: {playwright, chromium, websocketRouting: {ok, reason?}, axe, lighthouse}, target: {ok, status, finalUrl, redirected, ms, error}, robots: {url, status, sitemaps[], disallow[], allow[], crawlDelay}, gaps: [gap], blockedWrites: [{method, url, page, action, sub, at}], blockedWriteCount, thirdPartyBlocked: {host: count}}` |
| `state/pages.json` | crawl, sweep (adds pages to the frontier) | `{pages: [{url, status, redirectedTo, title, depth, discoveredFrom, round}], frontier: [url], gaps: [gap]}` |
| `state/interactions.jsonl` | sweep | one row per control or panel attempt, with its outcome |
| `state/rounds.jsonl` | discover | one row per crawl and sweep round, `{round, newPages, newStates, at}` |
| `state/probes.jsonl` | probe, plus any collector that raises a probe code | probe rows (below) |
| `state/fingerprints.json` | fingerprint | clusters, tokens and exemplars |
| `state/vitals.json` | vitals | per page and run metrics |
| `state/seo.json` | seo | per page metadata, plus link and sitemap results |
| `screenshots/index.json` | capture | `{shots: [{url, width, scheme, file, mode, height, short}]}` |

**Gaps.** Anything not covered, in any state file, is `{item, reason}`. `item` names what was missed (a URL, a control selector, a lane); `reason` says why (`max-pages cap reached`, `skipped:destructive:delete`, `axe-core not installed`). A gap without a reason fails `coverage --check`.

**Probe rows** (`state/probes.jsonl`):

```
{id, code, severity, class, url, viewport, scheme, selector, detail, rect: {x, y, w, h} | null, evidence: [path], at}
```

- `id` is `findingId(code, url, detail)`.
- `severity` and `class` come from `registry.json`.
- `viewport` is a width or null; `scheme` is `light`, `dark` or null.

## Finding rows (`findings.jsonl`, written by the skill in the reconcile phase)

| Field | Content |
|---|---|
| `id` | `F-` + the first 8 hex of `sha256(check NUL url NUL normalizeDetail(detail))`, from `findingId()`. Same shape as `scripts/findings.sh`. |
| `check` | probe code or lens name |
| `title` | short title |
| `severity` | `P0` to `P3` |
| `pillar` | array of strings |
| `pages`, `viewports` | arrays |
| `evidence` | `[{path, probe}]`: a screenshot or crop path plus the probe output; every path must exist |
| `repro` | `{url, viewport, scheme, steps[], expected, actual}` |
| `recommendation` | the fix |
| `acceptance` | a measurable criterion |
| `effort` | `S`, `M` or `L` |
| `confidence` | `CONFIRMED`, `NARROWED`, `PLAUSIBLE`, `MECHANISM-REFUTED` or `REFUTED` |
| `confidence_score` | 0 to 1 |
| `systemic` | true when the finding spans 3 or more pages |

`normalizeDetail` removes the parts that change between runs, so the same defect keeps its id: query strings, uuids, digit-bearing `#ids`, long ids, hex runs and numbers. It also collapses whitespace and lowercases.

## Registry (`registry.json`)

An array of `{code, class, severity, description, fpBudget}`.

- `class` is one of `dom`, `page`, `scheme`, `a11y`, `perf`, `seo`, `interaction`.
- `severity` is `P0` to `P3`.
- `fpBudget` is the tolerated false-positive rate, from 0 to 1.

It is the single source of codes and severities.

## Tests and the fixture site

- `hooks/tests/fixtures/site-audit/server.mjs` listens on `127.0.0.1` at a random port and prints `{"port": N}` on stdout.
  - Static pages come from `site/`. Add a page as `site/<name>/index.html` with root-relative links; the server serves `/name` and `/name/` alike, without a redirect.
  - `{{ORIGIN}}` in `.html`, `.txt` and `.xml` files is replaced with the server origin.
  - Dynamic routes: `/redirect` (302, `?to=/path`), `/500`, `/status/<code>`, `/slow?ms=N`, `/robots.txt` and `/sitemap.xml`. The generated sitemap lists every `site/**/index.html`, so new pages are discovered without editing anything else.
  - Every request other than GET or HEAD is appended to `$SITE_AUDIT_WRITE_LOG` as `<METHOD> <path> <bytes>`.
- `hooks/tests/_site_audit.bash` (load it after `_helpers`) provides these helpers:

  | Helper | What it does |
  |---|---|
  | `start_site` | Exports `SITE_URL`, `SITE_PORT`, `SITE_PID`, `SITE_AUDIT_WRITE_LOG` (created empty) and `SA_OUT` (under `$BATS_TEST_TMPDIR`). |
  | `stop_site` | Call it in `teardown`. |
  | `run_sa <sub> [args]` | Runs `bash scripts/site-audit.sh` with stdin from `/dev/null`. |
  | `sa_writes` | Prints the write-log line count; assert it is 0 after any browser run. |
  | `sa_require_browser` | Skips when Playwright or Chromium is missing. |

- Pattern:

  ```bash
  load '_helpers'
  load '_site_audit'
  teardown() { stop_site; }
  @test "crawl finds the fixture pages" {
    sa_require_browser
    start_site
    run_sa crawl --url "$SITE_URL/" --out "$SA_OUT"
    [ "$status" -eq 0 ]
    [ "$(sa_writes)" -eq 0 ]
  }
  ```

## capture and sheet

**capture** (`capture.mjs`) adds the flags `--viewports <w,w>` (default 1920,1440,768,390,375), `--schemes light,dark` (default both), `--pages N` (page cap; 3 for competitor samples) and `--concurrency N` (shots in flight per page, default 2). `--url` defaults to the url in `state/run.json`.

- Pages come from `state/pages.json`, shallowest first. Rows with status 400 or above, rows that redirect to another URL and off-origin rows become gaps. Without `pages.json`, capture takes `--url` plus up to `--pages N - 1` same-origin links found on it, navigation links first. `min(--pages, --max-pages)` is the cap; each page left out is a gap.
- Dark support is decided per page at the first `--viewports` width. It counts when a stylesheet (rules, `@import`, sheet media, `<source media>`) has a `prefers-color-scheme: dark` condition (`via: media-rule`), or when the computed colours of the landmarks and text elements differ between light and dark emulation (`via: emulation`). Failing both, a visible control named or hooked as a theme switch (dark, light, night, theme, colour scheme, appearance) is pressed in the dark context if `clickVerdict` allows it, and counts when it changes those colours (`via: toggle`; the toggle is pressed again on each dark shot unless the page is already darker). Dark shots are taken only for supported pages. An unsupported page gets the gap `{item: "<url> dark", reason}` and a `DARK_UNSUPPORTED` probe row whose evidence is its light shot.
- Files: `screenshots/full/<slug>/<width>-<scheme>.png`. The slug is the path and query folded to `[a-z0-9-]`, `home` for the root, with a hash suffix on collision.
- `screenshots/index.json`, rewritten atomically after every page: `{tool, url, origin, viewports, schemes, source: 'pages.json'|'url', startedAt, updatedAt, pages: [{url, slug, status, title, dark: {supported: true|false|null, via[], mediaRules, unreadableSheets, metaColorScheme, rootColorScheme, lightBg, darkBg, toggle, reason}}], shots: [shot], gaps: [gap]}`. A shot is `{url, slug, viewport, width, scheme, file, path, mode, height, pngWidth, contentHeight, short, captureShort, status, error, darkVia, at}`: `viewport` equals `width`, `path` equals `file` (relative to `--out`), and `captureShort` equals `short`. Both spellings are kept for readers of either.
- A `CAPTURE_SHORT` probe row is appended for each short capture. Rows already present (same id, viewport and scheme) are not repeated.
- `--resume` keeps the shots in `index.json` whose files exist and reuses each page's dark decision. Without it, `screenshots/full/` is cleared first. Exit 4 when no page loads at all.

**sheet** (`sheet.mjs`) needs no `--url`, only `--out`. Its flags are `--kinds scheme,responsive,pages,drift` (default all), `--slice-height 1568`, `--max-bytes 4194304` and `--max-edge 7800`. It exits 4 when `screenshots/index.json` is missing.

- Sheets are HTML documents rendered in a `newContext` context. The images are served from a private origin, and only files inside `--out` are served. Each sheet is screenshotted in slices of `--slice-height` px, a 40 px label strip included. A slice over the byte or edge limit is retaken at deviceScaleFactor 0.5, then split in halves (`.s<i>a`, `.s<i>b`). A slice that still does not fit becomes a gap.
- Kinds:
  - `scheme`: light and dark per page, at the desktop width (1440, else 1920, else the widest of at least 1024) and the mobile width (390, else 375, else the narrowest below 768).
  - `responsive`: desktop, 768 and mobile per page.
  - `pages`: page against page per section (first path segment for deeper paths, `top level` otherwise), desktop light at half scale, 6 pages per sheet.
  - `drift`: one sheet per role with two or more clusters in `state/fingerprints.json`, at most 8 clusters. Each cluster shows its exemplar and its style table, with the rows that differ from the role's largest (canonical) cluster highlighted.
- What sheet reads from `fingerprints.json` (see `normalizeClusters`): `clusters[]` with a `role` on each cluster, or `clusters` or `roles` keyed by role. On a cluster it reads `id`, `count`, `pages` (array or number), `style` (a flat object of property to value), and `exemplars[]` of `{url, selector, crop, rect: {x, y, w, h}, viewport, scheme}`. An exemplar `crop` path inside `--out` is drawn as is. Otherwise `rect` is cut from the full-page shot of the same url, width and scheme; if the exemplar names no width or scheme, it uses light at 1440, else 1920, else the widest.
- Output:
  - `screenshots/sheets/<kind>/*.png`.
  - `state/sheets.json`: `{tool, updatedAt, limits, kinds, sheets: [{kind, key, label, sig, url?, width?, scheme?, section?, pages?, role?, clusters?, files: [{file, bytes, width, height, scale}]}], gaps}`.
  - `screenshots/index.md`: every shot per page, linked relative to `screenshots/`, the sheets, and the capture and sheet gaps.
  - `visual-drift.html` at the output root: drift cards and the sheets, with links relative to `--out`.
- `--resume` keeps sheets whose input files and parameters are unchanged. Without it, `screenshots/sheets/` is cleared first.

## crawl and sweep

Both modules write `state/pages.json`; each keeps what the other owns when it saves.

**`pages.json` extensions.** The shared fields (`pages`, `frontier`, `gaps`) keep their contract shape. Added fields:

| Field | Writer | Shape |
|---|---|---|
| `frontierMeta` | crawl, sweep | `{url: {depth, discoveredFrom, via, inSitemap, linkedFrom[], control?}}` for every frontier URL |
| `external` | crawl | `[{url, text, foundOn[], checked, method, status, ok, finalUrl, redirected, error, ms, at}]`: off-site links, one HEAD (GET on 403/405/501) each, never visited |
| `skippedLinks` | crawl | `[{url \| href, reason, from}]`: `mailto`, `tel`, `non-http` and `file-extension:<ext>` links, which are not pages |
| `sitemap` | crawl | `{sources: [{url, status, kind, count, error}], urls[], at}`, read once per output directory |
| `robots` | crawl | doctor's robots facts (from `run.json`, or fetched) |
| `states` | sweep | `[{key, url, path: [{selector, name, tag}], depth, sig, type, from, explored, round}]` |
| `swept` | sweep | page URLs swept so far (`sweep --resume` skips them) |
| `round` | crawl | incremented by every crawl run |

Page rows add `redirectChain [{url, status}]`, `contentType`, `lang`, `meta {description, robots, viewport, canonical, ogTitle, ogDescription, ogImage, twitterCard}`, `hreflang`, `h1Count`, `textLength`, `via` (`seed`, `sitemap`, `link`, `redirect`, `sweep`, `frontier`), `inSitemap`, `linkedFrom[]` (up to 50), `links {internal, external}`, `error`, `ms`. A redirect source keeps `status` and `redirectedTo`; the landing URL gets its own row with the content. Every gap carries `sub` (`crawl` or `sweep`); sweep gaps also carry `page`. A module only rewrites its own gaps.

**crawl.** Breadth-first from `--url`, then `/sitemap.xml` and the robots `Sitemap:` lines (indexes followed; gzip sitemaps are gaps). Pages load in a guarded context with images, media and fonts skipped, then `settle`. Robots `Disallow` (longest match wins, `Allow` wins a tie) becomes a gap unless `--ignore-robots`; `Crawl-delay` lowers the rate, never raises it. `skip-pattern` and `deny-pattern` links, redirects off-site, navigation failures and `--max-depth` are gaps. With `--max-pages`, every URL left in the frontier is a gap with reason `max-pages cap reached`. Extra flags: `--max-depth N`, `--ignore-robots`, `--no-external`, `--max-external N` (default 500). Without `--resume`, `pages.json` is reset; with it, visited pages stay and the frontier (including sweep's URLs) is drained. Exit 4 when the start URL cannot be loaded at all; an HTTP error status is recorded, not fatal.

**sweep.** Pages: `--pages a,b` (paths or same-origin URLs), else the crawled pages with a 2xx or 3xx status and HTML content, else `--url`; `--max-pages` caps them (the rest are gaps). Extra flags: `--width` (1440), `--scheme` (light), `--max-controls` (150 per page), `--max-states` (20 per page), `--max-depth` (2), `--crops all|default|none`. Every page gets a fresh guarded context with a transition-off stylesheet and `window.__saSweep`. States are explored breadth-first from the loaded page; a control is identified by `cssPath` plus accessible name and gets one row in the first state where it is visible. Pressing happens in a fresh page per control, after replaying the state path. While a press is armed, main-frame GET navigations are recorded and cancelled; writes still go to the blocker. Without `--resume`, rows, states and sweep gaps of the swept pages are replaced.

`state/interactions.jsonl`, one row per control per page:

```
{id, page, round, width, scheme, state, statePath[], kind, panelType, listener, selector, name, tag, role, type,
 href, target, disabled, active, form, rect, states: {default, hover, focus, disabled, hoverError?, focusError?},
 crops: {default?, hover?, focus?}, outcome, pressed, signals[], activation?, navigatedTo?, blockedWrites?,
 popups?, dialogs?, consoleErrors?, form?: {filled, skipped[]}, validation?, filled?, opensState?, reusedFrom?,
 shots?: {before, after}, error?, ms, at}
```

- `id` is `I-` plus 8 hex of sha256(page, state path, selector, name).
- `kind` is `link`, `button`, `submit`, `field`, `select`, `toggle`, `summary`, `tab`, `menuitem`, `option`, `file` or `listener` (a CDP-detected click, pointer or key listener).
- `panelType` is `tab`, `hash`, `group`, `expanded`, `details` or null.
- Paths in `crops` and `shots` are relative to `--out`.
- `outcome` is exactly one of: `navigated:<url>`, `popup`, `download`, `dialog`, `panel`, `expanded`, `form_validation`, `blocked_write`, `external`, `no_op`, `console_error`, `skipped:<reason>`. When several signals fire, the first in that priority order wins (popup, download, dialog, blocked_write, `navigated:<url>` (`external` when the target is off-site), external, console_error, form_validation, expanded, panel, no_op); `signals` keeps all of them.
- Skip reasons: `disabled`, `unnamed`, `destructive:<word>`, `file-input`, `non-http-link`, `skip-pattern`, `deny-pattern`, `max-controls`, `not-found`, `state-unavailable`, `press-failed` (the action failed, or the page rejected an evaluate during the press, for example by reloading itself; `error` holds the message). Every skip is also a gap. A state whose inventory cannot be read adds the gap `{item: "state <key>", reason: "state could not be read: ..."}` and the sweep moves on; for the base state the gap item is the page URL and the page is not marked swept. Off-site, `mailto:` and `tel:` links get `external` without a press.
- A link with the same href and name already pressed on another page reuses that outcome (`reusedFrom`).
- A press whose outcome is `panel`, `expanded` or `dialog` and whose content signature is new opens a state. States deeper than `--max-depth` or beyond `--max-states` are recorded with `explored: false` and a gap.
- Submit buttons: the form is first submitted empty in its own page (`validation.emptySubmit`: `blocked_by_validation`, `submitted` or `no_submission`), then filled with fake data (`form.filled`, `form.skipped`) and pressed.
- Same-origin URLs seen in any state or reached by a press, and not yet known, go into `frontier` with `via: "sweep"`.

## probe

**probe** (`probe.mjs`, with the helper module `a11y.mjs`, which is not a subcommand) adds the flags `--viewports <w,w>` (default 1440,390), `--schemes light,dark` (default both; light always runs before dark), `--pages N` (page cap, default `--max-pages`), `--zoom-pages N` (default 3; 0 disables the reflow check) and `--max-rows N` (rows per code per run, default 30). `--url` defaults to the url in `state/run.json`.

- Pages come from `state/pages.json`, shallowest first. Off-origin rows and rows that redirect to another URL become gaps; rows answering 400 or above are loaded once to raise `HTTP_ERROR` and then skipped with a gap. Without `pages.json`, only `--url` is probed. Exit 4 when no page loads at all.
- Each page × width × scheme runs in a fresh page of a `newContext` context, plus a layout-shift observer. After `settle` it raises the page codes (`REDIRECT`, `HTTP_ERROR`, `CONSOLE_ERROR` and `EMPTY_PAGE` once per page; `PAGE_HSCROLL` and `CLS_HIGH` per run), the in-page DOM probes, `DEAD_AFFORDANCE` (CDP `DOMDebugger.getEventListeners` on the element and its ancestors up to `body`) and `FOCUS_RING_MISSING` (Tab pass, up to 80 stops). `DARK_ISLAND` runs only on dark runs whose page background is dark. `SCHEME_DOM_DELTA` and `SCHEME_LAYOUT_DELTA` compare the light and dark runs at the same width: text present in one scheme only, and the boxes that change size (not everything they push).
- Console messages that echo a failed request are left to `vitals`. Script errors on a page where the write blocker fired, and that look like network failures, become gaps and not `CONSOLE_ERROR` rows.
- Accessibility, first width only. axe-core runs in each scheme when `axe-core/axe.min.js` resolves from the current directory (the target project): `AXE_VIOLATION`, severity by impact (critical P0, serious P1, moderate P2, minor P3). The first scheme also gets `A11Y_LANG_MISSING`, `A11Y_LANDMARK_MAIN`, `A11Y_SKIP_LINK`, `A11Y_LIVE_REGION`, `A11Y_COLOR_ONLY` and `A11Y_DIALOG_FOCUS`. The dialog check covers up to 5 triggers named by `aria-haspopup="dialog"`, `aria-controls`, `popovertarget` or `commandfor`; each is pressed only when `clickVerdict` allows it. `A11Y_REDUCED_MOTION` is checked in a `reducedMotion: 'reduce'` context when endless animations run. `A11Y_ZOOM_REFLOW` is checked at 640 and 320 CSS px for the first `--zoom-pages` pages.
- Rows follow the probe row shape plus `crop` (path relative to `--out`, or null) and `source: "probe"`. `evidence` holds the crop (the rect plus 12 px, at most 40 per run) and the run's viewport shot. Files live in `screenshots/probe/<slug>/<width>-<scheme>.png` and `screenshots/probe/<slug>/<width>-<scheme>/<code>-<n>.png`; the slug is the folded path plus a 6-hex hash of the URL.
- `state/probe.json`: `{tool, url, origin, startedAt, updatedAt, source: 'pages.json'|'url', viewports, schemes, zoomPages, maxRows, axe: {engine: 'axe-core'|'builtin', status: 'ran'|'not run'|'error', path, version, reason, runs, errors}, pages: [{url, slug, status, finalUrl, runs: [{viewport, scheme, status, rows, settle, error}], a11y: {endless, dialogs, dialogsTested, reducedMotion}, zoom: 'passes'|'fails'|null}], done: ['<url>|<width>'], gaps: [gap], counts: {code: n}}`. When axe-core is missing, `axe.status` is `not run` and a gap `{item: "axe-core", reason}` is recorded; the report must say `axe: not run`, never that it passed.
- Rows are appended to `state/probes.jsonl` after each page and width, and that unit is added to `done`. `--resume` skips units in `done`. Without it, rows with `source: "probe"` and `screenshots/probe/` are removed first; rows from other collectors stay.
- Rows over `--max-rows` per code per run, pointer-cursor candidates over 60, pages beyond `--zoom-pages` and untested dialog triggers are each recorded as a gap with a reason.

## fingerprint

**fingerprint** (`fingerprint.mjs`) adds the flags `--pages a,b` (paths or same-origin URLs), `--width` (1440), `--scheme` (light), `--exemplars N` (3 per cluster), `--no-crops` and `--max-elements N` (8000 visible elements scanned per page). `--url` defaults to the url in `state/run.json`.

- Pages: `--pages`, else the `pages.json` rows that are same-origin, below status 400, not redirected elsewhere and HTML when the content type is known (shallowest first; error rows become gaps), else `--url`. `--max-pages` caps them, and each page left out is a gap.
- Roles: every visible element gets at most one, checked in this order: `h1` to `h6`; `nav` (`nav`, `role=navigation`); `footer` (`role=contentinfo`, or a `footer` outside article, section, aside and nav); `input` (text-like inputs, `textarea`, `select`); `button` (`button`, `role=button`, button-type inputs, and links with a fill or a full border, horizontal padding of at least 8 px, a height of at most 96 px and 1 to 60 characters of text); `badge` (short text no taller than 40 px with a `badge`, `chip`, `pill` or `tag` class token, or a filled, rounded inline leaf); `card` (`article`, a `card` class token, or a filled, bordered or shadowed rounded box of at least 120 x 80 px and at most 90% of the viewport width); `link` (other `a[href]`); `section` (`section`, `role=region`, and the `div`, `aside` or `header` children of `main` that hold elements).
- Signature (`styleProps`, in hash order): `fontFamily` (lowercased stack), `fontSize`, `fontWeight`, `lineHeight`, `color`, `background` (colour, plus the gradient or `image`), `border` (per side, shortened like CSS), `radius`, `shadow`, `padding`, `gap` (`n/a` outside flex and grid). Lengths are rounded to 0.5 px and colours serialised as `rgb()` or `rgba()`. The cluster hash is the first 10 hex of sha256 over the role and the properties.
- Exemplars are chosen during the page pass: the first element of each signature on a page, until the cluster has `--exemplars` of them, so they come from different pages first. A crop is a full-page clip of the element's document rect, padded by 8 px, at most 1200 px tall. A failed crop is a gap.

`state/fingerprints.json`:

```
{tool, url, origin, width, scheme, styleProps[], startedAt, updatedAt,
 pages: [{url, status, title, scanned, elements, roles: {role: count}, error}],
 roles: {role: {elements, signatures, pages, canonical}},
 clusters: [{id: "<role>-<hash>", role, hash, count, pages[], pageCount, canonical, style: {prop: value},
             diff: [{prop, value, canonical}], exemplars: [{url, selector, text, rect: {x, y, w, h}, viewport, scheme, crop, cropClipped?, cropError?}]}],
 tokens: {customProperties: [{name, pages[], values: [{value, color, px, declared: [{value, media}], pages[]}]}],
          colors | fontSizes | spacings | radii | containerWidths: [{value, count, pages[], tokens[], text?, background?, border?}],
          summary: {kind: count}},
 gaps: [gap]}
```

- A role's canonical cluster has the most elements, then the most pages, then the smaller hash; `diff` lists the properties where a cluster differs from it (empty on the canonical cluster). Clusters are ordered by role, then by count.
- Custom properties are the `--*` names declared on `:root` or `html` in readable stylesheets (with the media condition of each declaration) plus those the computed style of the root element lists. `value` is the computed value under the run's scheme. `color` and `px` are its normalised forms when it is a colour or a px, rem or em length, and a value-set entry lists in `tokens` the custom properties with the same normalised value.
- Value sets: `colors` (text colour of elements with their own text, non-transparent backgrounds and visible border colours, with use counts `text`, `background`, `border`), `fontSizes` (elements with their own text), `spacings` (non-zero padding, top and bottom margins, flex and grid gaps), `radii` (non-zero corner radii), `containerWidths` (the `max-width` of centred block, flex or grid boxes at least 240 px wide).
- Gaps: pages refused by `urlVerdict`, HTTP errors and navigation failures, the page cap, `--max-elements` reached, unreadable (cross-origin) stylesheets, failed crops.
- Checkpoint: `state/fingerprint-pages.jsonl` holds one row per page, `{url, width, scheme, status, title, scanned, signatures: {"<role>:<hash>": {role, hash, style, count}}, values, customProps, exemplars, gaps, error?, at}`. `fingerprints.json` is rebuilt from it after every page. `--resume` keeps the rows of the same width and scheme and retries only the pages that failed or are new; without it, the checkpoint and `screenshots/crops/fingerprint/` are cleared first.
- Exit 4 when no page could be fingerprinted (`fingerprints.json` is still written with its gaps).

## coverage and regression

**coverage** (`coverage.mjs`) reads only local files: no browser, no network. It needs `--out` (or `--url` for the default `--out`) and adds `--check`, `--viewports <w,w>` and `--schemes light,dark` (default: the ones in `screenshots/index.json`, else all widths and both schemes). `--rate`, `--max-pages` and `--resume` are accepted and have no effect: the matrix is always recomputed.

- Denominator: `state/pages.json`, its `pages` rows plus its `frontier`. A row is required (to be captured and swept) when it is same-origin, has a numeric status below 400, does not redirect to another URL and is HTML when the content type is known; any other row is listed as excluded with that reason.
- Every gap is collected from the top-level `gaps` array of each `state/*.json` and of `screenshots/index.json`. `state/gaps.json` (`{gaps: [gap]}`) is the place for gaps the skill records itself, such as `{item: "lane <name>", reason}` for a lane it chose not to run.
- A capture cell is excused by a gap in `screenshots/index.json` or `state/gaps.json` whose item is `<url>`, `<url> <scheme>`, `<url> @<width>` or `<url> @<width> <scheme>`. A required page counts as swept when it is in `swept` or has a row in `interactions.jsonl`, or when a `state/pages.json` or `state/gaps.json` gap names its URL. The sweep lane counts as run when `state/interactions.jsonl` exists, `swept` is non-empty or `run.json` has a `sweep` block; crawl's empty `swept` list alone does not count, so a `lane sweep` gap excuses every page. A capture cell whose file is on disk is `captured`, or `short` when the shot is short or fell back to a viewport shot (`mode: viewport-fallback`), even when the shot carries an `error`; an error makes the cell `missing` only when no file was written.
- Violations, each printed as `VIOLATION <kind>: <item> (<detail>)`: `inventory-missing`, `lane-not-run` (crawl, sweep or capture absent with no `lane <name>` gap), `page-not-visited` (frontier URL with no gap), `page-not-swept`, `capture-missing`, `capture-file-missing`, `control-without-outcome` (no outcome, or one outside `sweep.mjs` `OUTCOME_RE`), `finding-without-evidence`, `finding-evidence-missing` (paths relative to `--out`), `gap-without-reason` (empty item or reason). An unreadable state file prints `UNREADABLE <file>` and also fails `--check`.
- Exit: 0 when `--check` is absent or finds nothing; 4 otherwise. Without `--check` the violations are still printed.
- Output: `coverage-matrix.json` (`{tool, url, origin, out, generatedAt, checked, viewports, schemes, problems[], lanes: [{lane, ran, required, reason, excused}], rounds: {count, fixedPoint}, denominator: {source, pages, visited, frontier, required, excluded, cells, controls, findings}, summary: {captures, controls: {total, ok, skipped, missing, outcomes}, findings, gaps: {total, withoutReason}}, pages: [{url, status, title, depth, inFrontier, required, excluded, swept, controls, captures: [{viewport, scheme, status: captured|short|gap|missing|file-missing, file, reason}]}], controls[], findings: [{id, check, severity, confidence, evidence: [{path, exists}], status}], gaps: [{source, item, reason, sub, page, bucket}], violations: [{kind, item, detail}], coverage_boundary}`), `coverage-matrix.md`, and `state/coverage.json` (`{tool, updatedAt, checked, pass, denominator, summary, violations}`).
- `coverage_boundary` is `{checks_skipped, lanes_not_run, pages_capped, controls_skipped, not_testable_here}`, each an array of `{item, reason}`. Every valid gap lands in exactly one bucket: `pages_capped` (a URL item whose reason names a cap), `not_testable_here` (reasons such as not installed, unavailable, not supported, cross-origin, unreadable, requires a login), `controls_skipped` (sweep gaps with a `skipped:` reason, plus every `skipped:` interaction row), else `checks_skipped`. `lanes_not_run` lists every lane whose state file is missing: crawl, sweep, capture, probe, fingerprint, vitals, seo, sheet, regression. The block is printed on stdout as a fenced `json` block holding `{"coverage_boundary": ...}` and repeated at the end of `coverage-matrix.md`.

**regression** (`regression.mjs`) needs no browser. It adds `--viewports`, `--schemes`, `--mask <css>[,<css>]` and `--max-diff-ratio` (default 0.01); `--rate`, `--stub-writes` and `--allow-third-party` become the suite's defaults, and `--max-pages` caps the pages.

- Cells come from the shots in `screenshots/index.json` (slug and dark decision reused; a dark theme reached through a toggle presses the same toggle), else from the required `pages.json` rows (1440 and 390 by both schemes unless the flags say otherwise), else from `--url`. Requested cells without a shot, dark cells of pages without dark support, off-origin pages and capped pages are gaps in `state/regression.json` (`{tool, url, origin, source, updatedAt, dir, files, options, pages: [{url, path, slug, cells: [{width, scheme}], toggle}], tests, gaps}`).
- Writes `regression/playwright.config.ts`, `regression/site.spec.ts`, its untyped twin `regression/site.spec.mjs` (for `node --check`) and `regression/README.md`. The spec inlines the settle steps, the write blocker (writes aborted or stubbed, WebSockets refused, analytics hosts blocked, dialogs dismissed, popups closed) and a navigation rate limit shared across workers. Baselines live in `regression/__screenshots__/<platform>/<slug>/<width>-<scheme>.png` and are never deleted. At run time `SITE_AUDIT_BASE_URL`, `SITE_AUDIT_RATE`, `SITE_AUDIT_WORKERS`, `SITE_AUDIT_STUB_WRITES`, `SITE_AUDIT_ALLOW_THIRD_PARTY` and `SITE_AUDIT_MAX_DIFF_RATIO` override the defaults.
- Exit 4 when there is no page to cover; `state/regression.json` then holds the gap `{item: "lane regression", reason}`.

## vitals and seo

Both take `--pages a,b` (paths or same-origin URLs), else the `pages.json` rows that are same-origin, below status 400, not redirected elsewhere and HTML when the type is known (shallowest first; error rows become gaps), else `--url`. `--url` defaults to the url in `state/run.json`. `--max-pages` caps the pages; each page left out is a gap. Both write probe rows with `source: "vitals"` or `source: "seo"` and `evidence: ["state/vitals.json"]` or `["state/seo.json"]`; on every run they rewrite `probes.jsonl` without their own earlier rows, so rows from other collectors stay. `--max-rows N` (default 30) caps rows per code; the remainder is a gap. Exit 4 when no page was measured or checked.

**vitals** (`vitals.mjs`) adds `--runs N` (3), `--engine auto|lighthouse|cdp` (auto), `--width` (390, a touch profile), `--no-throttle`, `--interactions N` (3).

- Engine: `lighthouse` when an executable `node_modules/.bin/lighthouse` exists in the current directory (never fetched); `--engine lighthouse` without it exits 3. Lighthouse is pointed (`--port`) at a Chromium launched through Playwright as a persistent context with `installWriteBlocker`, the page kit and the vitals observers; tabs Lighthouse opens through the DevTools port belong to that context, so the write blocker, analytics blocklist and rate limit cover them (proved in bats with a stub Lighthouse). One guarded CDP pass per page in the same browser adds the status, the image audit, failed requests and the INP proxy (`inpSource: "cdp-audit-pass"`). If every Lighthouse run of a page fails, that pass becomes the measurement (`engine: "cdp"` on the page) and a gap says so.
- `cdp`: each run is a fresh `newContext` (cold cache) with `Emulation.setCPUThrottlingRate` 4 and `Network.emulateNetworkConditions` Slow 4G (562.5 ms, 1474.56 kbps down, 675 kbps up). Observers: LCP, CLS (largest session window), FCP, TTFB (`responseStart`), TBT (long-task time over 50 ms after FCP), and the INP proxy: the slowest Event Timing interaction over up to `--interactions` clicks on visible, named, non-link, non-submit controls that `clickVerdict` allows (main-frame navigations are cancelled while clicking), else one click on a neutral text block.
- Medians of the successful runs; thresholds LCP 2500 ms, CLS 0.1, INP 200 ms, FCP 1800 ms, TTFB 800 ms, TBT 200 ms raise `VITALS_*`. The first run also audits images (`IMG_OVERSIZE`: natural area over 4x the rendered area at the DPR; `IMG_FORMAT`: JPEG, PNG, GIF or BMP of 100 KB or more; `IMG_LAZY`: below the fold without `loading=lazy`, or the LCP image lazy; `IMG_DIMENSIONS`: no width and height attributes and `aspect-ratio: auto`). `REQUEST_FAILED`: subresources answering 400 or above or failing, union over runs, excluding requests the blocker aborted.
- `state/vitals.json`: `{tool, url, origin, source, engine, engineReason, lighthouse: {path, version, throttling}|null, runs, profile, throttling|null, thresholds, interactions, startedAt, updatedAt, pages: [{url, engine, status, runs: [{run, engine, status, metrics: {lcp, cls, inp, fcp, ttfb, tbt}, lcpElement, shifts, interacted, failedRequests, error}], median, inpSource, lcpElement, lcp, images: {images[], total, vh, dpr}, failedRequests, codes, error, at}], gaps, counts, rows}`. Checkpoint `state/vitals-pages.jsonl`; `--resume` keeps pages measured with the same engine, runs, width, throttling and interactions.

**seo** (`seo.mjs`) adds `--no-external` (off-site links unchecked, one gap) and `--max-links N` (500 requests; each link over the cap is a gap).

- Each page loads once at 1440 light in a guarded context. Codes: `SEO_TITLE_MISSING`, `SEO_TITLE_LENGTH` (10 to 60), `SEO_TITLE_DUPLICATE` (across the checked pages), `SEO_DESC_MISSING`, `SEO_DESC_LENGTH` (50 to 160, or several tags), `SEO_CANONICAL` (missing, several targets, relative, off-site, in the body, or a target that fails or redirects), `SEO_OG` (og:title, og:description, og:image, og:url), `SEO_TWITTER` (twitter:card), `SEO_ROBOTS_NOINDEX` (meta robots, googlebot or X-Robots-Tag noindex on a page in the sitemap or linked from a nav or header), `SEO_HREFLANG` (invalid value, relative href, no x-default, no self reference), `SEO_JSONLD_INVALID` (does not parse, or a node without `@type`, or no `@context`; `@graph` is understood), `SEO_H1_COUNT` (visible h1 count other than 1), `SEO_LANDMARKS` (header, nav, main, footer).
- Links: same-origin targets reuse the status of a page seo loaded or of a `pages.json` row; off-site targets reuse `pages.json.external` when checked; the rest get HEAD, then GET when HEAD answers 400 or above or fails (method recorded as `GET after HEAD <status>`). `urlVerdict` skip and deny patterns are never requested (gap). Broken links raise `LINK_BROKEN_INTERNAL` or `LINK_BROKEN_EXTERNAL` on every page that links them.
- Sitemap diff (`SEO_SITEMAP_DIFF`), only when `pages.json` exists: sitemap URLs from `pages.json.sitemap.urls` (fetched like crawl when absent) that were not crawled, answer 400 or above or redirect; and crawled 2xx HTML pages missing from the sitemap, except noindex pages and pages whose canonical points elsewhere. Without `pages.json`, the gap `{item: "sitemap-vs-crawl diff"}` is recorded.
- `state/seo.json`: `{tool, url, origin, source, startedAt, updatedAt, limits, pages: [{url, status, finalUrl, title, titleLength, description, descriptionLength, canonical, canonicals, og, twitter, robots: {meta, xRobotsTag, noindex, nofollow, sources}, hreflang, jsonld: [{index, selector, valid, error, types}], h1: {count, visible, texts}, landmarks, lang, viewportMeta, links: {internal, external}, error}], links: {checked: [{url, kind, foundOn, texts, selectors, canonicalOf, checked, method, status, ok, finalUrl, redirected, error, reason?}], total, internal, external, broken, unchecked}, sitemap: {via, sources, urls, notCrawled, notInSitemap}|null, gaps, counts, rows}`. Checkpoint `state/seo-pages.jsonl`; `--resume` keeps loaded pages and earlier link results.

## discover

**discover** (`discover.mjs`) alternates crawl and sweep until a full round adds no page and no state. Each round runs `crawl --resume`, then `sweep --resume`, as child Node processes, so their exit codes, write blockers and checkpoints are the same as when they run alone. The common flags are passed to both. Extra flags: `--max-rounds N` (default 6, at least 1); `--crawl-depth N` (crawl `--max-depth`), `--ignore-robots` and `--no-external` for crawl; `--width`, `--scheme`, `--max-controls`, `--max-states`, `--state-depth N` (sweep `--max-depth`) and `--crops` for sweep.

- Without `--resume`, `state/interactions.jsonl`, `state/rounds.jsonl` and `state/discover.json` are removed and the first crawl runs without `--resume` (which resets `pages.json`). With `--resume`, round numbering continues from `rounds.jsonl` and every crawl resumes.
- `state/rounds.jsonl`, one row per round: `{round, newPages, newStates, newUrls, visited, pages, frontier, pending, states, swept, crawl: {visited, newPages, capped}|null, sweep: {pages, controls, newUrls, newStates}|null, fixedPoint, ms, at}`. `newPages` is `visited` (pages visited for the first time) plus `newUrls` (frontier URLs not known before the round); `newStates` counts sweep state keys not known before the round; `pending` counts frontier URLs with no gap in `pages.json`. `fixedPoint` is `newPages == 0 && newStates == 0`, the rule `coverage` applies to the last row.
- `state/discover.json`: `{tool, sub, url, out, startedAt, updatedAt, maxRounds, roundsRun, rounds, fixedPoint, pages, frontier, states, gaps}`. Reaching `--max-rounds` without a fixed point adds the gap `{item: "discover fixed point", reason: "max-rounds N reached ..."}` plus one gap per frontier URL nothing explains (`not crawled: discover max-rounds N cap reached`, which `coverage` files under `pages_capped`). A frontier URL still pending at the fixed point gets its own gap. A sweep exit 4 is fatal only while `swept` is still empty (the start URL never loaded). Once a page was swept, a round whose sweep loaded none of its targets adds the gap `{item: "sweep round N", reason}` and the loop continues: each target already has its own sweep gap in `state/pages.json`. `run.json` gains `discover: {rounds, fixedPoint, pages, states, at}`.
- Exit: 0 at the fixed point or with the round cap recorded; a child's 2, 3 or 4 is passed through (4 when crawl cannot load the start URL).
