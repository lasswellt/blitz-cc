/**
 * site-audit crawl: same-origin breadth-first crawl in a guarded browser context.
 *
 *   site-audit.sh crawl --url https://example.com [--out <dir>] [--max-pages N] [--rate <req/s>] [--resume]
 *                       [--max-depth N] [--ignore-robots] [--no-external] [--max-external N]
 *
 * Seeds: the --url page, /sitemap.xml and every robots.txt Sitemap: line (sitemap indexes are followed). Every URL
 * is normalised (hash, tracking params, trailing slash) before it is queued. Each page is loaded in Chromium with
 * the write blocker active, settled, then its status, redirect chain, title and meta are recorded and its rendered
 * links queued. Off-site links are never visited: each gets one HEAD check from Node (GET when HEAD is refused).
 * Anything not visited is recorded as a gap {item, reason}; reaching --max-pages is always a gap.
 *
 * Writes <out>/state/pages.json (checkpointed after every page). --resume continues from that file: visited pages
 * are kept and the stored frontier is drained, which is how sweep-discovered URLs get crawled.
 *
 * Exit: 0 ok · 2 usage · 3 Playwright or Chromium missing · 4 the start URL could not be loaded at all.
 */
import {
  GateError,
  UsageError,
  createRateLimiter,
  flushRunEvents,
  gotoWithRetry,
  httpRequest,
  launchBrowser,
  newContext,
  normalizeUrl,
  parseCli,
  prepareOut,
  readJson,
  runCli,
  settle,
  updateJson,
  urlVerdict,
  writeJsonAtomic,
} from './lib.mjs';
import { parseRobots } from './doctor.mjs';

export const USAGE = `Usage: site-audit.sh crawl --url <url> [--out <dir>] [--rate <req/s>] [--max-pages N] [--resume]
                         [--stub-writes] [--allow-third-party]
                         [--max-depth N] [--ignore-robots] [--no-external] [--max-external N]
  Same-origin breadth-first crawl seeded from --url, /sitemap.xml and robots.txt Sitemap: lines.
  --max-depth N       link depth limit (default unlimited); deeper URLs are recorded as gaps
  --ignore-robots     visit URLs that robots.txt disallows (default: record them as gaps)
  --no-external       skip the HEAD check of off-site links (recorded as a gap)
  --max-external N    off-site links checked per run (default 500); the rest are gaps
  Writes <out>/state/pages.json.`;

const SUB = 'crawl';
const MAX_SITEMAPS = 50;
const MAX_SITEMAP_URLS = 50000;
const MAX_LINKED_FROM = 50;
const EXTERNAL_CONCURRENCY = 6;
const CAP_REASON = 'max-pages cap reached';

/** Empty pages.json document (CONTRACT.md § State files, extended in § crawl and sweep). */
export function emptyPagesDoc() {
  return {
    pages: [],
    frontier: [],
    frontierMeta: {},
    gaps: [],
    external: [],
    skippedLinks: [],
    sitemap: null,
    robots: null,
    states: [],
    swept: [],
    round: 0,
    updatedAt: null,
  };
}

/**
 * Load pages.json and fill in any field an older writer left out.
 * @param {string} file - pages.json path.
 * @returns {ReturnType<typeof emptyPagesDoc>} Document.
 */
export function loadPagesDoc(file) {
  const doc = readJson(file, null) ?? {};
  const base = emptyPagesDoc();
  for (const k of Object.keys(base)) if (doc[k] === undefined || doc[k] === null) doc[k] = base[k];
  for (const k of ['sitemap', 'robots', 'updatedAt']) if (doc[k] === undefined) doc[k] = null;
  return doc;
}

/**
 * Extract <loc> values from a sitemap or sitemap index.
 * @param {string} xml - Sitemap XML.
 * @returns {{kind: 'urlset'|'sitemapindex'|'unknown', locs: string[]}} Kind and locations (entities decoded).
 */
export function parseSitemap(xml) {
  const text = String(xml ?? '');
  const kind = /<sitemapindex[\s>]/i.test(text) ? 'sitemapindex' : /<urlset[\s>]/i.test(text) ? 'urlset' : 'unknown';
  const locs = [];
  const re = /<loc>\s*(?:<!\[CDATA\[)?\s*([^<\]]+?)\s*(?:\]\]>)?\s*<\/loc>/gi;
  for (let m = re.exec(text); m; m = re.exec(text)) {
    locs.push(
      m[1]
        .replace(/&lt;/g, '<')
        .replace(/&gt;/g, '>')
        .replace(/&quot;/g, '"')
        .replace(/&apos;/g, "'")
        .replace(/&amp;/g, '&')
    );
  }
  return { kind, locs };
}

/**
 * Compile one robots.txt path rule (supports * and a trailing $).
 * @param {string} rule - Allow or Disallow value.
 * @returns {RegExp} Matcher for path + query.
 */
function robotsRule(rule) {
  const anchored = rule.endsWith('$');
  const body = (anchored ? rule.slice(0, -1) : rule)
    .split('*')
    .map((s) => s.replace(/[.+?^${}()|[\]\\]/g, '\\$&'))
    .join('.*');
  return new RegExp(`^${body}${anchored ? '$' : ''}`);
}

/**
 * robots.txt verdict for a URL path: the longest matching rule wins, Allow wins a tie.
 * @param {{disallow?: string[], allow?: string[]}|null} robots - Parsed `*` group.
 * @param {string} url - Absolute URL.
 * @returns {{allowed: boolean, rule: string|null}} Verdict and the deciding Disallow rule.
 */
export function robotsAllows(robots, url) {
  if (!robots) return { allowed: true, rule: null };
  const u = new URL(url);
  const target = u.pathname + u.search;
  let best = { len: -1, allow: true, rule: null };
  for (const [list, allow] of [
    [robots.disallow ?? [], false],
    [robots.allow ?? [], true],
  ]) {
    for (const rule of list) {
      if (!rule || !robotsRule(rule).test(target)) continue;
      if (rule.length > best.len || (rule.length === best.len && allow)) best = { len: rule.length, allow, rule };
    }
  }
  return { allowed: best.allow, rule: best.allow ? null : best.rule };
}

/**
 * In-page extraction after settling: title, meta, headings, language and rendered links.
 * Runs in the page; must stay self-contained.
 * @returns {object} Page facts.
 */
function extractPage() {
  const meta = (sel) => document.querySelector(sel)?.getAttribute('content')?.trim() ?? null;
  const links = [];
  for (const a of document.querySelectorAll('a[href], area[href]')) {
    const href = a.getAttribute('href');
    if (!href || !href.trim()) continue;
    const text = (a.innerText || a.getAttribute('aria-label') || a.getAttribute('title') || '').replace(/\s+/g, ' ').trim();
    links.push({ href: href.trim(), abs: a.href, text: text.slice(0, 120), rel: a.getAttribute('rel') || '' });
  }
  return {
    title: document.title?.trim() || null,
    lang: document.documentElement.getAttribute('lang'),
    meta: {
      description: meta('meta[name="description" i]'),
      robots: meta('meta[name="robots" i]'),
      viewport: meta('meta[name="viewport" i]'),
      canonical: document.querySelector('link[rel~="canonical" i]')?.href ?? null,
      ogTitle: meta('meta[property="og:title" i]'),
      ogDescription: meta('meta[property="og:description" i]'),
      ogImage: meta('meta[property="og:image" i]'),
      twitterCard: meta('meta[name="twitter:card" i]'),
    },
    hreflang: Array.from(document.querySelectorAll('link[rel~="alternate" i][hreflang]')).map((l) => ({
      lang: l.getAttribute('hreflang'),
      href: l.href,
    })),
    h1Count: document.querySelectorAll('h1').length,
    textLength: (document.body?.innerText ?? '').trim().length,
    links,
  };
}

/**
 * Fetch sitemap URLs: /sitemap.xml plus robots Sitemap: lines, following sitemap indexes.
 * @param {{origin: string, robotsSitemaps: string[], limiter: object, gaps: object[]}} ctx - Inputs; gaps is appended to.
 * @returns {Promise<{sources: Array<{url: string, status: number|null, kind: string, count: number, error: string|null}>, urls: string[]}>} Sitemap facts.
 */
export async function collectSitemaps({ origin, robotsSitemaps, limiter, gaps }) {
  const queue = [];
  const seen = new Set();
  const push = (u) => {
    const n = normalizeUrl(u, origin);
    if (n && !seen.has(n)) {
      seen.add(n);
      queue.push(n);
    }
  };
  push(new URL('/sitemap.xml', origin).toString());
  for (const s of robotsSitemaps) push(s);
  const sources = [];
  const urls = new Set();
  while (queue.length) {
    const url = queue.shift();
    if (sources.length >= MAX_SITEMAPS) {
      gaps.push({ item: url, reason: `sitemap not read: more than ${MAX_SITEMAPS} sitemap files`, sub: SUB });
      continue;
    }
    if (/\.gz$/i.test(new URL(url).pathname)) {
      sources.push({ url, status: null, kind: 'gzip', count: 0, error: 'gzip sitemap' });
      gaps.push({ item: url, reason: 'sitemap not read: gzip-compressed sitemap files are not supported', sub: SUB });
      continue;
    }
    const res = await httpRequest(url, { limiter, timeout: 20000 });
    if (!res.ok || res.text === null) {
      sources.push({ url, status: res.status, kind: 'missing', count: 0, error: res.error ?? `HTTP ${res.status}` });
      continue;
    }
    const { kind, locs } = parseSitemap(res.text);
    sources.push({ url, status: res.status, kind, count: locs.length, error: null });
    if (kind === 'sitemapindex') {
      for (const loc of locs) push(loc);
      continue;
    }
    for (const loc of locs) {
      if (urls.size >= MAX_SITEMAP_URLS) {
        gaps.push({ item: url, reason: `sitemap truncated at ${MAX_SITEMAP_URLS} URLs`, sub: SUB });
        break;
      }
      const n = normalizeUrl(loc, origin);
      if (n) urls.add(n);
    }
  }
  return { sources, urls: [...urls] };
}

/**
 * HEAD-check off-site links (GET when the server refuses HEAD). One request per URL, limited concurrency, and a
 * per-host spacing at --rate so no single third-party host is hammered.
 * @param {Array<{url: string}>} rows - External rows to check (mutated in place).
 * @param {number} rate - Requests per second per host.
 * @returns {Promise<void>} Resolves when all are checked.
 */
async function checkExternal(rows, rate) {
  const perHost = new Map();
  const limiterFor = (url) => {
    const host = new URL(url).host;
    if (!perHost.has(host)) perHost.set(host, createRateLimiter(rate));
    return perHost.get(host);
  };
  let next = 0;
  const worker = async () => {
    while (next < rows.length) {
      const row = rows[next++];
      const limiter = limiterFor(row.url);
      let res = await httpRequest(row.url, { method: 'HEAD', limiter, timeout: 10000 });
      let method = 'HEAD';
      if (res.status === 405 || res.status === 501 || res.status === 403) {
        res = await httpRequest(row.url, { method: 'GET', limiter, timeout: 10000 });
        method = 'GET';
      }
      Object.assign(row, {
        checked: true,
        method,
        status: res.status,
        ok: res.ok,
        finalUrl: res.url,
        redirected: res.redirected,
        error: res.error,
        ms: res.ms,
        at: new Date().toISOString(),
      });
    }
  };
  await Promise.all(Array.from({ length: Math.min(EXTERNAL_CONCURRENCY, rows.length) }, worker));
}

/**
 * Entry point.
 * @param {string[]} argv - Arguments after the subcommand.
 * @returns {Promise<number>} Exit code.
 */
export async function main(argv) {
  const opts = parseCli(argv, {
    requireUrl: true,
    options: {
      'max-depth': { type: 'string' },
      'ignore-robots': { type: 'boolean' },
      'no-external': { type: 'boolean' },
      'max-external': { type: 'string' },
    },
  });
  const maxDepth = opts.maxDepth === undefined ? Infinity : Number(opts.maxDepth);
  if (maxDepth !== Infinity && (!Number.isInteger(maxDepth) || maxDepth < 0))
    throw new UsageError(`--max-depth must be an integer >= 0: ${opts.maxDepth}`);
  const maxExternal = opts.maxExternal === undefined ? 500 : Number(opts.maxExternal);
  if (!Number.isInteger(maxExternal) || maxExternal < 0)
    throw new UsageError(`--max-external must be an integer >= 0: ${opts.maxExternal}`);

  const paths = prepareOut(opts.out);
  const origin = opts.origin;
  const doc = opts.resume ? loadPagesDoc(paths.pages) : emptyPagesDoc();
  doc.round = (doc.round ?? 0) + 1;
  const round = doc.round;
  // Without --resume the crawl starts over: reset pages.json so no stale page, state or gap survives.
  if (!opts.resume) writeJsonAtomic(paths.pages, { ...doc, round, updatedAt: new Date().toISOString() });
  // Gaps this module owns are carried over on --resume (except cap gaps, recomputed from the frontier).
  const gaps = doc.gaps.filter((g) => (!g.sub || g.sub === SUB) && g.reason !== CAP_REASON);
  const addGap = (item, reason) => {
    if (!gaps.some((g) => g.item === item && g.reason === reason)) gaps.push({ item, reason, sub: SUB, round });
  };

  // robots.txt: reuse doctor's parse from run.json when present, else fetch it.
  const limiter0 = createRateLimiter(opts.rate);
  let robots = doc.robots;
  if (!robots) {
    const run = readJson(paths.run, {}) ?? {};
    if (run.robots && Array.isArray(run.robots.sitemaps)) robots = run.robots;
    else {
      const robotsUrl = new URL('/robots.txt', origin).toString();
      const res = await httpRequest(robotsUrl, { limiter: limiter0, timeout: 15000 });
      robots =
        res.status === 200 && res.text !== null
          ? { url: robotsUrl, status: 200, ...parseRobots(res.text) }
          : { url: robotsUrl, status: res.status, error: res.error, sitemaps: [], disallow: [], allow: [], crawlDelay: null };
    }
    doc.robots = robots;
  }
  // Crawl-delay slows the crawl below --rate, never speeds it up.
  let rate = opts.rate;
  if (robots?.crawlDelay && robots.crawlDelay > 0) {
    const delayRate = 1 / robots.crawlDelay;
    rate = rate === 0 ? delayRate : Math.min(rate, delayRate);
  }
  const limiter = createRateLimiter(rate);

  // Known URLs: visited pages plus queued frontier entries with their discovery metadata.
  const byUrl = new Map(doc.pages.map((p) => [p.url, p]));
  const meta = new Map();
  for (const u of doc.frontier) {
    const n = normalizeUrl(u);
    if (!n || byUrl.has(n)) continue;
    const m = doc.frontierMeta?.[u] ?? doc.frontierMeta?.[n] ?? {};
    meta.set(n, {
      depth: Number.isInteger(m.depth) ? m.depth : 1,
      discoveredFrom: m.discoveredFrom ?? null,
      via: m.via ?? 'frontier',
      inSitemap: Boolean(m.inSitemap),
      linkedFrom: Array.isArray(m.linkedFrom) ? m.linkedFrom : [],
    });
  }
  const queue = [...meta.keys()];
  const skippedLinks = new Map(doc.skippedLinks.map((s) => [`${s.reason}|${s.url ?? s.href}`, s]));
  const external = new Map(doc.external.map((e) => [e.url, e]));

  const enqueue = (url, info) => {
    if (byUrl.has(url)) {
      const page = byUrl.get(url);
      if (info.from && page.url !== info.from && !page.linkedFrom.includes(info.from) && page.linkedFrom.length < MAX_LINKED_FROM)
        page.linkedFrom.push(info.from);
      if (info.inSitemap) page.inSitemap = true;
      return;
    }
    const m = meta.get(url);
    if (m) {
      if (info.from && !m.linkedFrom.includes(info.from) && m.linkedFrom.length < MAX_LINKED_FROM) m.linkedFrom.push(info.from);
      if (info.inSitemap) m.inSitemap = true;
      if (info.depth < m.depth) m.depth = info.depth;
      return;
    }
    meta.set(url, {
      depth: info.depth,
      discoveredFrom: info.discoveredFrom,
      via: info.via,
      inSitemap: Boolean(info.inSitemap),
      linkedFrom: info.from ? [info.from] : [],
    });
    queue.push(url);
  };

  // Seeds: the start URL first, then the sitemap (read once per output directory).
  enqueue(opts.url, { depth: 0, discoveredFrom: null, via: 'seed' });
  if (!doc.sitemap) {
    const sm = await collectSitemaps({ origin, robotsSitemaps: robots?.sitemaps ?? [], limiter: limiter0, gaps });
    doc.sitemap = { sources: sm.sources, urls: sm.urls, at: new Date().toISOString() };
  }
  const sitemapSet = new Set(doc.sitemap.urls);
  for (const u of doc.sitemap.urls) {
    const v = urlVerdict(u, { origin });
    if (!v.visit) {
      addGap(u, `sitemap URL not crawled: ${v.reason}`);
      continue;
    }
    enqueue(v.url, { depth: 0, discoveredFrom: 'sitemap', via: 'sitemap', inSitemap: true });
  }

  let capped = false;
  const checkpoint = () => {
    const frontier = queue.filter((u) => !byUrl.has(u));
    const frontierMeta = {};
    for (const u of frontier) frontierMeta[u] = meta.get(u);
    const capGaps = frontier.map((u) => ({ item: u, reason: CAP_REASON, sub: SUB, round }));
    // Sweep may write between checkpoints: keep the gaps, states and swept list it owns.
    const fresh = loadPagesDoc(paths.pages);
    writeJsonAtomic(paths.pages, {
      ...doc,
      pages: [...byUrl.values()],
      frontier,
      frontierMeta,
      gaps: [...fresh.gaps.filter((g) => g.sub && g.sub !== SUB), ...gaps, ...(capped ? capGaps : [])],
      external: [...external.values()],
      skippedLinks: [...skippedLinks.values()],
      states: fresh.states,
      swept: fresh.swept,
      round,
      updatedAt: new Date().toISOString(),
    });
  };

  let visitedThisRun = 0;
  let newPages = 0;
  let startFailed = null;
  const browser = await launchBrowser();
  let events = null;
  try {
    const guarded = await newContext(browser, {
      width: 1440,
      scheme: 'light',
      stubWrites: opts.stubWrites,
      allowThirdParty: opts.allowThirdParty,
      limiter,
      origin,
    });
    events = guarded.events;
    const { context } = guarded;
    // Media and fonts carry no links: skip them to keep the crawl light. Everything else falls through to the
    // write blocker installed by newContext.
    await context.route('**/*', (route) => {
      const type = route.request().resourceType();
      if (type === 'image' || type === 'media' || type === 'font') return route.abort('aborted').catch(() => {});
      return route.fallback().catch(() => {});
    });

    while (queue.length) {
      const url = queue.shift();
      if (byUrl.has(url)) continue;
      const m = meta.get(url);
      if (byUrl.size >= opts.maxPages) {
        queue.unshift(url);
        capped = true;
        break;
      }
      if (m.depth > maxDepth) {
        addGap(url, `max-depth ${maxDepth} exceeded`);
        meta.delete(url);
        continue;
      }
      const rob = robotsAllows(robots, url);
      if (!rob.allowed && !opts.ignoreRobots) {
        addGap(url, `robots.txt disallow ${rob.rule}`);
        meta.delete(url);
        continue;
      }
      const row = {
        url,
        status: null,
        redirectedTo: null,
        redirectChain: [],
        contentType: null,
        title: null,
        lang: null,
        meta: null,
        hreflang: [],
        h1Count: null,
        textLength: null,
        depth: m.depth,
        discoveredFrom: m.discoveredFrom,
        via: m.via,
        inSitemap: m.inSitemap || sitemapSet.has(url),
        linkedFrom: [...m.linkedFrom],
        links: { internal: 0, external: 0 },
        round,
        error: null,
        ms: 0,
        at: new Date().toISOString(),
      };
      byUrl.set(url, row);
      meta.delete(url);
      visitedThisRun += 1;
      newPages += 1;
      const page = await context.newPage();
      const t0 = Date.now();
      try {
        const { response } = await gotoWithRetry(page, url, { timeout: 30000 });
        const chain = [];
        for (let r = response?.request().redirectedFrom(); r; r = r.redirectedFrom()) {
          const resp = await r.response().catch(() => null);
          chain.unshift({ url: normalizeUrl(r.url()) ?? r.url(), status: resp?.status() ?? null });
        }
        row.redirectChain = chain;
        row.status = response?.status() ?? null;
        row.contentType = response?.headers()['content-type'] ?? null;
        const finalUrl = normalizeUrl(page.url()) ?? page.url();
        const finalSameOrigin = (() => {
          try {
            return new URL(finalUrl).origin === origin;
          } catch {
            return false;
          }
        })();
        if (finalUrl !== url) row.redirectedTo = finalUrl;
        if (row.redirectedTo && !finalSameOrigin) {
          addGap(url, `redirects off-site to ${finalUrl}`);
        } else if (row.contentType && !/html|xml/i.test(row.contentType)) {
          // A non-HTML document (a PDF without an extension, JSON): recorded, not parsed.
        } else {
          await settle(page, { readyMs: 8000, idleMs: 3000, stableMs: 3000, animMs: 1000 });
          const facts = await page.evaluate(extractPage);
          let target = row;
          if (row.redirectedTo) {
            // The redirect source keeps status and chain; the landing URL gets its own row with the content.
            const landed = byUrl.get(finalUrl);
            if (landed) {
              if (!landed.linkedFrom.includes(url) && landed.linkedFrom.length < MAX_LINKED_FROM) landed.linkedFrom.push(url);
              target = null;
            } else {
              target = {
                ...row,
                url: finalUrl,
                redirectedTo: null,
                redirectChain: [],
                discoveredFrom: url,
                via: 'redirect',
                inSitemap: sitemapSet.has(finalUrl),
                linkedFrom: [url],
              };
              byUrl.set(finalUrl, target);
              if (meta.has(finalUrl)) meta.delete(finalUrl);
              newPages += 1;
            }
          }
          if (target) {
            Object.assign(target, {
              title: facts.title,
              lang: facts.lang,
              meta: facts.meta,
              hreflang: facts.hreflang,
              h1Count: facts.h1Count,
              textLength: facts.textLength,
            });
            const base = finalUrl;
            for (const link of facts.links) {
              const v = urlVerdict(link.href, { origin, base });
              if (v.visit) {
                target.links.internal += 1;
                if (v.url !== target.url) enqueue(v.url, { depth: m.depth + 1, discoveredFrom: target.url, via: 'link', from: target.url });
                continue;
              }
              if (v.reason === 'off-site') {
                target.links.external += 1;
                const ex = external.get(v.url);
                if (ex) {
                  if (!ex.foundOn.includes(target.url) && ex.foundOn.length < MAX_LINKED_FROM) ex.foundOn.push(target.url);
                } else
                  external.set(v.url, { url: v.url, text: link.text, foundOn: [target.url], checked: false, status: null, ok: null, error: null });
                continue;
              }
              if (v.reason === 'skip-pattern' || v.reason === 'deny-pattern') {
                addGap(v.url, `link not crawled: ${v.reason}`);
                continue;
              }
              const key = `${v.reason}|${v.url ?? link.href}`;
              if (!skippedLinks.has(key)) skippedLinks.set(key, { url: v.url, href: v.url ? undefined : link.href.slice(0, 300), reason: v.reason, from: target.url });
            }
          }
        }
      } catch (error) {
        row.error = String(error?.message ?? error).split('\n')[0].slice(0, 300);
        addGap(url, `navigation failed: ${row.error}`);
        if (url === opts.url && !opts.resume) startFailed = row.error;
      } finally {
        row.ms = Date.now() - t0;
        await page.close().catch(() => {});
      }
      flushRunEvents(opts.out, events, SUB);
      checkpoint();
      if (startFailed) break;
    }
    if (queue.some((u) => !byUrl.has(u)) && byUrl.size >= opts.maxPages) capped = true;
    await context.close().catch(() => {});
  } finally {
    if (events) flushRunEvents(opts.out, events, SUB);
    await browser.close().catch(() => {});
  }
  if (startFailed) {
    checkpoint();
    throw new GateError(`start URL could not be loaded: ${opts.url}: ${startFailed}`);
  }

  // Off-site links: one read-only check each, never a page visit.
  const unchecked = [...external.values()].filter((e) => !e.checked);
  if (opts.noExternal) {
    if (unchecked.length) addGap('external link checks', `--no-external set; ${unchecked.length} off-site links unchecked`);
  } else {
    const batch = unchecked.slice(0, maxExternal);
    for (const e of unchecked.slice(maxExternal)) addGap(e.url, `external link not checked: --max-external ${maxExternal} reached`);
    await checkExternal(batch, opts.rate === 0 ? 0 : Math.max(opts.rate, 1));
  }
  checkpoint();

  const final = loadPagesDoc(paths.pages);
  updateJson(paths.run, {}, (run) => {
    run.updatedAt = new Date().toISOString();
    run.crawl = { round, pages: final.pages.length, frontier: final.frontier.length, capped, at: run.updatedAt };
  });
  const summary = {
    sub: SUB,
    round,
    pages: final.pages.length,
    visited: visitedThisRun,
    newPages,
    frontier: final.frontier.length,
    capped,
    maxPages: opts.maxPages,
    errors: final.pages.filter((p) => p.status === null || p.status >= 400).map((p) => ({ url: p.url, status: p.status, error: p.error })),
    external: { total: final.external.length, broken: final.external.filter((e) => e.checked && !e.ok).length },
    gaps: final.gaps.filter((g) => g.sub === SUB).length,
    rate,
    out: paths.out,
  };
  process.stdout.write(`${JSON.stringify(summary, null, 2)}\n`);
  return 0;
}

runCli(import.meta.url, main, USAGE);
