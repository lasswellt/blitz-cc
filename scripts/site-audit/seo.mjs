/**
 * site-audit seo: per-page search metadata, structured data, headings and landmarks, link health and the
 * sitemap-versus-crawl diff.
 *
 * Each page loads once in a guarded context (write blocker on) and its rendered DOM is read: title and meta
 * description with their lengths, canonical links, Open Graph and Twitter tags, robots meta plus the X-Robots-Tag
 * header, hreflang alternates, every JSON-LD block (parsed, with @context and @type checked), the h1 count, the
 * semantic landmarks and every link. Node then checks the links: same-origin links reuse the crawl's statuses from
 * state/pages.json when it has them, and everything else gets a HEAD request with a GET fallback when HEAD fails.
 * When state/pages.json exists, its sitemap URLs are compared with the crawled pages in both directions.
 *
 * Findings go to state/probes.jsonl (source "seo"); the full per-page record goes to state/seo.json. Checkpoint:
 * state/seo-pages.jsonl, one row per page; --resume skips pages already there.
 *
 * Exit: 0 ok · 2 usage or refused --out · 3 Playwright or Chromium missing · 4 no page could be loaded.
 */
import fs from 'node:fs';
import path from 'node:path';
import {
  GateError,
  UsageError,
  appendJsonl,
  createRateLimiter,
  findingId,
  flushRunEvents,
  gotoWithRetry,
  httpRequest,
  launchBrowser,
  newContext,
  normalizeUrl,
  parseCli,
  prepareOut,
  probeInfo,
  readJson,
  readJsonl,
  runCli,
  settle,
  urlVerdict,
  writeJsonAtomic,
  writeJsonlAtomic,
} from './lib.mjs';
import { collectSitemaps } from './crawl.mjs';

export const USAGE = `Usage: site-audit.sh seo [--url <url>] [--out <dir>] [--pages a,b] [--no-external] [--max-links N]
                   [--max-rows N] [--rate <req/s>] [--stub-writes] [--allow-third-party] [--max-pages N] [--resume]
  Checks title and description lengths, canonical, Open Graph and Twitter tags, robots meta and X-Robots-Tag,
  hreflang, JSON-LD validity, the h1 count and the semantic landmarks of every page, then checks every link
  (HEAD, GET when HEAD fails) and diffs the sitemap against the crawl when state/pages.json exists.
  Pages: --pages (paths or same-origin URLs), else the crawled pages in state/pages.json, else --url.
  --url defaults to the url in state/run.json. --no-external skips off-site link checks (recorded as a gap).
  --max-links N (default 500) caps the links requested; --max-rows N (default 30) caps rows per code.
  Writes state/seo.json and appends rows with source "seo" to state/probes.jsonl.`;

const OPTIONS = {
  pages: { type: 'string' },
  'no-external': { type: 'boolean' },
  'max-links': { type: 'string' },
  'max-rows': { type: 'string' },
};

const SUB = 'seo';
const CHECKPOINT = 'seo-pages.jsonl';
const WIDTH = 1440;
const DEFAULT_MAX_LINKS = 500;
const DEFAULT_MAX_ROWS = 30;
const LINK_CONCURRENCY = 4;

/** Length bounds (characters) shared with the registry descriptions. */
export const LIMITS = Object.freeze({ titleMin: 10, titleMax: 60, descMin: 50, descMax: 160 });
export const OG_REQUIRED = Object.freeze(['og:title', 'og:description', 'og:image', 'og:url']);
export const LANDMARKS = Object.freeze(['header', 'nav', 'main', 'footer']);
const HREFLANG_RE = /^(?:x-default|[a-z]{2,3}(?:-[a-z]{4})?(?:-(?:[a-z]{2}|\d{3}))?)$/i;

/**
 * Integer flag with a lower bound.
 * @param {string|undefined} value - Raw value.
 * @param {string} flag - Flag name for messages.
 * @param {number} fallback - Default.
 * @param {number} [min] - Smallest allowed value.
 * @returns {number} Value.
 * @throws {UsageError} When not an integer >= min.
 */
function intFlag(value, flag, fallback, min = 1) {
  if (value === undefined) return fallback;
  const n = Number(value);
  if (!Number.isInteger(n) || n < min) throw new UsageError(`${flag} must be an integer >= ${min}: ${value}`);
  return n;
}

const errText = (err) => String(err?.message ?? err).split('\n')[0].slice(0, 300);

/**
 * Resolve --pages into normalised same-origin URLs.
 * @param {string} value - Comma-separated paths or URLs.
 * @param {string} origin - Target origin.
 * @returns {string[]} URLs, de-duplicated, in the given order.
 * @throws {UsageError} For an entry that is not a same-origin http(s) URL.
 */
export function parsePageList(value, origin) {
  const out = [];
  for (const raw of String(value).split(',').map((s) => s.trim()).filter(Boolean)) {
    const url = normalizeUrl(raw, `${origin}/`);
    if (!url || new URL(url).origin !== origin) throw new UsageError(`--pages entry is not a same-origin URL or path: ${raw}`);
    if (!out.includes(url)) out.push(url);
  }
  if (!out.length) throw new UsageError('--pages must name at least one page');
  return out;
}

/**
 * Pages to check from state/pages.json: same-origin rows below status 400 that do not redirect elsewhere and are
 * HTML when the content type is known, shallowest first. Error rows become gaps (their links are still checked
 * through the pages that link to them).
 * @param {{pages?: object[]}|null} doc - pages.json content.
 * @param {string} origin - Target origin.
 * @returns {{urls: string[], gaps: {item: string, reason: string}[]}} Selection, uncapped.
 */
export function pagesFromState(doc, origin) {
  const urls = [];
  const gaps = [];
  const seen = new Set();
  const rows = Array.isArray(doc?.pages) ? [...doc.pages] : [];
  rows.sort((a, b) => (a?.depth ?? 0) - (b?.depth ?? 0));
  for (const row of rows) {
    const url = normalizeUrl(row?.url ?? '');
    if (!url || seen.has(url) || new URL(url).origin !== origin) continue;
    seen.add(url);
    const target = row.redirectedTo ? normalizeUrl(row.redirectedTo) : null;
    if (target && target !== url) continue;
    const status = Number(row.status);
    if (row.status !== null && row.status !== undefined && Number.isFinite(status) && status >= 400) {
      gaps.push({ item: url, reason: `seo not checked: HTTP ${status}` });
      continue;
    }
    if (row.contentType && !/html/i.test(row.contentType)) continue;
    urls.push(url);
  }
  return { urls, gaps };
}

/**
 * In-page extractor (serialised into the page). Reads the rendered head and body.
 * @returns {object} Raw page facts.
 */
function extractInPage() {
  const kit = window.__siteAudit;
  const sel = (el) => (kit?.cssPath ? kit.cssPath(el) : el.localName);
  const metaAll = (attr, name) =>
    Array.from(document.querySelectorAll(`meta[${attr}]`)).filter((m) => (m.getAttribute(attr) || '').trim().toLowerCase() === name);
  const metaContent = (name) => {
    const m = [...metaAll('name', name), ...metaAll('property', name)][0];
    return m ? (m.getAttribute('content') ?? '').trim() : null;
  };
  const visible = (el) => {
    const r = el.getBoundingClientRect();
    const cs = getComputedStyle(el);
    return r.width > 0 && r.height > 0 && cs.visibility !== 'hidden' && cs.display !== 'none';
  };
  const titleEl = document.querySelector('head title') || document.querySelector('title');
  const descriptions = metaAll('name', 'description');
  const og = {};
  for (const m of document.querySelectorAll('meta[property^="og:"], meta[name^="og:"]')) {
    const k = (m.getAttribute('property') || m.getAttribute('name') || '').trim().toLowerCase();
    if (k && og[k] === undefined) og[k] = (m.getAttribute('content') ?? '').trim();
  }
  const twitter = {};
  for (const m of document.querySelectorAll('meta[name^="twitter:"], meta[property^="twitter:"]')) {
    const k = (m.getAttribute('name') || m.getAttribute('property') || '').trim().toLowerCase();
    if (k && twitter[k] === undefined) twitter[k] = (m.getAttribute('content') ?? '').trim();
  }
  const robots = [];
  for (const name of ['robots', 'googlebot', 'bingbot'])
    for (const m of metaAll('name', name)) robots.push({ name, content: (m.getAttribute('content') ?? '').trim() });
  const canonicals = Array.from(document.querySelectorAll('link[rel]'))
    .filter((l) => l.getAttribute('rel').toLowerCase().split(/\s+/).includes('canonical'))
    .map((l) => ({ raw: l.getAttribute('href') ?? '', href: l.href, inBody: Boolean(l.closest('body')) }));
  const hreflang = Array.from(document.querySelectorAll('link[rel][hreflang]'))
    .filter((l) => l.getAttribute('rel').toLowerCase().split(/\s+/).includes('alternate'))
    .map((l) => ({ lang: (l.getAttribute('hreflang') ?? '').trim(), raw: l.getAttribute('href') ?? '', href: l.href }));
  const jsonld = Array.from(document.querySelectorAll('script[type]'))
    .filter((s) => s.type.trim().toLowerCase() === 'application/ld+json')
    .map((s) => ({ selector: sel(s), text: (s.textContent ?? '').slice(0, 200000) }));
  const h1s = Array.from(document.querySelectorAll('h1'));
  const h1 = h1s.map((h) => ({
    selector: sel(h),
    text: (h.textContent ?? '').replace(/\s+/g, ' ').trim().slice(0, 160),
    visible: visible(h),
  }));
  const sectioning = 'article, aside, main, nav, section';
  const landmarks = {
    header: Array.from(document.querySelectorAll('header, [role="banner"]')).filter(
      (el) => el.getAttribute('role') === 'banner' || !el.parentElement?.closest(sectioning)
    ).length,
    nav: document.querySelectorAll('nav, [role="navigation"]').length,
    main: document.querySelectorAll('main, [role="main"]').length,
    footer: Array.from(document.querySelectorAll('footer, [role="contentinfo"]')).filter(
      (el) => el.getAttribute('role') === 'contentinfo' || !el.parentElement?.closest(sectioning)
    ).length,
  };
  const links = [];
  for (const a of document.querySelectorAll('a[href], area[href]')) {
    const raw = a.getAttribute('href') ?? '';
    if (!raw.trim() || raw.trim().startsWith('#')) continue;
    const inNav = Boolean(a.closest('nav, [role="navigation"], header, [role="banner"]'));
    links.push({
      href: a.href,
      raw: raw.slice(0, 500),
      text: (a.textContent || a.getAttribute('aria-label') || a.getAttribute('title') || '').replace(/\s+/g, ' ').trim().slice(0, 120),
      selector: sel(a),
      inNav,
      rel: (a.getAttribute('rel') ?? '').toLowerCase(),
    });
    if (links.length >= 2000) break;
  }
  return {
    title: titleEl ? (titleEl.textContent ?? '').replace(/\s+/g, ' ').trim() : null,
    titleCount: document.querySelectorAll('title').length,
    description: descriptions.length ? (descriptions[0].getAttribute('content') ?? '').replace(/\s+/g, ' ').trim() : null,
    descriptionCount: descriptions.length,
    canonicals,
    og,
    twitter,
    robots,
    viewport: metaContent('viewport'),
    hreflang,
    jsonld,
    h1,
    landmarks,
    lang: document.documentElement.getAttribute('lang'),
    links,
    linksTotal: document.querySelectorAll('a[href], area[href]').length,
  };
}

/**
 * Validate one JSON-LD block: it must parse, and every top-level node (or every @graph node) needs a @type, with
 * a @context on the document or on each node.
 * @param {string} text - Script text.
 * @returns {{valid: boolean, error: string|null, types: string[]}} Verdict.
 */
export function validateJsonLd(text) {
  const trimmed = String(text ?? '').trim();
  if (!trimmed) return { valid: false, error: 'empty JSON-LD block', types: [] };
  let doc;
  try {
    doc = JSON.parse(trimmed);
  } catch (error) {
    return { valid: false, error: `does not parse: ${errText(error)}`, types: [] };
  }
  const roots = Array.isArray(doc) ? doc : [doc];
  if (!roots.length) return { valid: false, error: 'empty JSON-LD array', types: [] };
  const types = [];
  for (const root of roots) {
    if (!root || typeof root !== 'object' || Array.isArray(root)) return { valid: false, error: 'JSON-LD node is not an object', types };
    const graph = Array.isArray(root['@graph']) ? root['@graph'] : null;
    const nodes = graph ?? [root];
    if (!root['@context'] && nodes.some((n) => !n || typeof n !== 'object' || !n['@context']))
      return { valid: false, error: 'missing @context', types };
    if (graph && !graph.length) return { valid: false, error: 'empty @graph', types };
    for (const n of nodes) {
      const t = n && typeof n === 'object' ? n['@type'] : undefined;
      if (!t || (Array.isArray(t) && !t.length)) return { valid: false, error: 'missing @type', types };
      types.push(...(Array.isArray(t) ? t : [t]).map(String));
    }
  }
  return { valid: true, error: null, types };
}

/**
 * Robots directives from meta tags and the X-Robots-Tag header (only the unscoped and googlebot header values).
 * @param {{name: string, content: string}[]} metas - Robots meta tags.
 * @param {string|null} header - X-Robots-Tag header value.
 * @returns {{noindex: boolean, nofollow: boolean, sources: string[]}} Directives.
 */
export function robotsDirectives(metas, header) {
  const sources = [];
  let noindex = false;
  let nofollow = false;
  const scan = (value, source) => {
    const v = String(value ?? '').toLowerCase();
    if (/\b(?:noindex|none)\b/.test(v)) {
      noindex = true;
      sources.push(`${source}: ${value}`);
    }
    if (/\b(?:nofollow|none)\b/.test(v)) nofollow = true;
  };
  for (const m of metas ?? []) scan(m.content, `meta ${m.name}`);
  // Header lines are either unscoped ("noindex, nofollow") or scoped to one crawler ("otherbot: noindex").
  // Scoped lines count only for the general search crawlers; directive names with a colon value are not scopes.
  for (const line of String(header ?? '').split('\n')) {
    if (!line.trim()) continue;
    const scoped = /^\s*([\w-]+)\s*:\s*(.*)$/.exec(line);
    if (scoped && !/^(?:unavailable_after|max-snippet|max-image-preview|max-video-preview)$/i.test(scoped[1])) {
      if (/^(?:googlebot|bingbot)$/i.test(scoped[1])) scan(scoped[2], `X-Robots-Tag ${scoped[1]}`);
      continue;
    }
    scan(line, 'X-Robots-Tag');
  }
  return { noindex, nofollow, sources };
}

/**
 * Analyse one page's raw facts into a page record and its issues.
 * @param {string} url - Page URL.
 * @param {object} raw - extractInPage() result.
 * @param {{status: number|null, finalUrl: string, xRobotsTag: string|null, origin: string}} ctx - Response facts.
 * @returns {{record: object, issues: Array<{code: string, detail: string, selector?: string|null}>}} Analysis.
 */
export function analysePage(url, raw, ctx) {
  const issues = [];
  const add = (code, detail, selector = null) => issues.push({ code, detail, selector });
  const title = raw.title ?? '';
  if (!title) add('SEO_TITLE_MISSING', raw.titleCount ? 'title element is empty' : 'no title element', 'head');
  else if (title.length < LIMITS.titleMin || title.length > LIMITS.titleMax)
    add('SEO_TITLE_LENGTH', `title is ${title.length} characters (want ${LIMITS.titleMin} to ${LIMITS.titleMax}): "${title.slice(0, 80)}"`, 'head > title');
  const desc = raw.description;
  if (desc === null || desc === '')
    add('SEO_DESC_MISSING', desc === null ? 'no meta description' : 'meta description is empty', 'head');
  else if (desc.length < LIMITS.descMin || desc.length > LIMITS.descMax)
    add('SEO_DESC_LENGTH', `meta description is ${desc.length} characters (want ${LIMITS.descMin} to ${LIMITS.descMax})`, 'meta[name="description"]');
  if (raw.descriptionCount > 1) add('SEO_DESC_LENGTH', `${raw.descriptionCount} meta description tags (only the first is used)`, 'meta[name="description"]');

  const canon = raw.canonicals ?? [];
  let canonical = null;
  if (!canon.length) add('SEO_CANONICAL', 'no canonical link', 'head');
  else {
    canonical = normalizeUrl(canon[0].href);
    if (canon.length > 1 && new Set(canon.map((c) => normalizeUrl(c.href))).size > 1)
      add('SEO_CANONICAL', `${canon.length} canonical links with different targets`, 'link[rel="canonical"]');
    if (!/^https?:\/\//i.test(canon[0].raw.trim())) add('SEO_CANONICAL', `canonical href is relative: ${canon[0].raw.slice(0, 120)}`, 'link[rel="canonical"]');
    if (!canonical) add('SEO_CANONICAL', `canonical href is not an http(s) URL: ${canon[0].raw.slice(0, 120)}`, 'link[rel="canonical"]');
    else if (new URL(canonical).origin !== ctx.origin) add('SEO_CANONICAL', `canonical points off-site: ${canonical}`, 'link[rel="canonical"]');
    if (canon.some((c) => c.inBody)) add('SEO_CANONICAL', 'canonical link is in the body (ignored by search engines)', 'link[rel="canonical"]');
  }

  const ogMissing = OG_REQUIRED.filter((k) => !raw.og?.[k]);
  if (ogMissing.length) add('SEO_OG', `missing ${ogMissing.join(', ')}`, 'head');
  if (!raw.twitter?.['twitter:card']) add('SEO_TWITTER', 'missing twitter:card', 'head');

  const robots = robotsDirectives(raw.robots, ctx.xRobotsTag);

  const hreflang = (raw.hreflang ?? []).map((h) => ({ lang: h.lang, raw: h.raw, href: normalizeUrl(h.href) }));
  if (hreflang.length) {
    const bad = hreflang.filter((h) => !HREFLANG_RE.test(h.lang)).map((h) => h.lang || '(empty)');
    if (bad.length) add('SEO_HREFLANG', `invalid hreflang value(s): ${bad.join(', ')}`, 'link[hreflang]');
    const relative = hreflang.filter((h) => !/^https?:\/\//i.test(h.raw.trim()));
    if (relative.length) add('SEO_HREFLANG', `relative hreflang href(s): ${relative.map((h) => h.raw).join(', ').slice(0, 200)}`, 'link[hreflang]');
    if (!hreflang.some((h) => h.lang.toLowerCase() === 'x-default')) add('SEO_HREFLANG', 'hreflang set has no x-default', 'link[hreflang]');
    const self = normalizeUrl(ctx.finalUrl || url);
    if (!hreflang.some((h) => h.href === self || h.href === canonical)) add('SEO_HREFLANG', 'hreflang set does not reference the page itself', 'link[hreflang]');
  }

  const jsonld = (raw.jsonld ?? []).map((b, index) => ({ index, selector: b.selector, ...validateJsonLd(b.text) }));
  for (const b of jsonld) if (!b.valid) add('SEO_JSONLD_INVALID', `JSON-LD block ${b.index + 1}: ${b.error}`, b.selector);

  const h1 = raw.h1 ?? [];
  const visibleH1 = h1.filter((h) => h.visible);
  if (visibleH1.length !== 1) {
    const texts = visibleH1.map((h) => `"${h.text.slice(0, 60)}"`).join(', ');
    const detail = visibleH1.length
      ? `${visibleH1.length} visible h1 elements: ${texts}`
      : h1.length
        ? `no visible h1 (${h1.length} hidden)`
        : 'no h1';
    add('SEO_H1_COUNT', detail, visibleH1[1]?.selector ?? visibleH1[0]?.selector ?? 'body');
  }
  const missingLandmarks = LANDMARKS.filter((k) => !raw.landmarks?.[k]);
  if (missingLandmarks.length) add('SEO_LANDMARKS', `missing landmark(s): ${missingLandmarks.join(', ')}`, 'body');

  const record = {
    url,
    status: ctx.status,
    finalUrl: ctx.finalUrl,
    title: raw.title,
    titleLength: raw.title ? raw.title.length : 0,
    description: raw.description,
    descriptionLength: raw.description ? raw.description.length : 0,
    canonical,
    canonicals: canon.map((c) => c.raw),
    og: raw.og ?? {},
    twitter: raw.twitter ?? {},
    robots: { meta: raw.robots ?? [], xRobotsTag: ctx.xRobotsTag, noindex: robots.noindex, nofollow: robots.nofollow, sources: robots.sources },
    hreflang: hreflang.map(({ lang, href, raw: r }) => ({ lang, href, raw: r })),
    jsonld: jsonld.map(({ index, selector, valid, error, types }) => ({ index, selector, valid, error, types })),
    h1: { count: h1.length, visible: visibleH1.length, texts: h1.map((h) => h.text) },
    landmarks: raw.landmarks ?? {},
    lang: raw.lang,
    viewportMeta: raw.viewport,
  };
  return { record, issues };
}

/**
 * Status of a link: HEAD, then GET when HEAD fails (status 400 or above, or no response), since many servers
 * mishandle HEAD.
 * @param {string} url - Absolute URL.
 * @param {{take: () => Promise<void>}} limiter - Rate limiter for this host.
 * @returns {Promise<{status: number|null, ok: boolean, method: string, finalUrl: string, redirected: boolean, error: string|null, ms: number}>} Result.
 */
export async function checkLink(url, limiter) {
  let res = await httpRequest(url, { method: 'HEAD', limiter, timeout: 12000 });
  let method = 'HEAD';
  const dns = res.error && /ENOTFOUND|EAI_AGAIN/.test(res.error);
  if (!dns && (res.status === null || res.status >= 400)) {
    method = `GET after HEAD ${res.status ?? res.error ?? 'failed'}`;
    res = await httpRequest(url, { method: 'GET', limiter, timeout: 15000 });
  }
  return {
    status: res.status,
    ok: res.status !== null && res.status < 400,
    method,
    finalUrl: normalizeUrl(res.url) ?? res.url,
    redirected: Boolean(res.redirected),
    error: res.error,
    ms: res.ms,
  };
}

/**
 * Diff the sitemap against the crawl.
 * @param {string[]} sitemapUrls - Normalised sitemap URLs.
 * @param {object[]} crawlRows - pages.json rows.
 * @param {string} origin - Target origin.
 * @param {Map<string, object>} records - seo page records by URL (noindex and canonical exclusions).
 * @returns {{notCrawled: Array<{url: string, reason: string}>, notInSitemap: string[]}} Diff.
 */
export function sitemapDiff(sitemapUrls, crawlRows, origin, records) {
  const sitemap = new Set(sitemapUrls.map((u) => normalizeUrl(u)).filter(Boolean));
  const byUrl = new Map();
  for (const row of crawlRows) {
    const u = normalizeUrl(row?.url ?? '');
    if (u) byUrl.set(u, row);
  }
  const notCrawled = [];
  for (const u of sitemap) {
    if (new URL(u).origin !== origin) {
      notCrawled.push({ url: u, reason: 'sitemap lists an off-site URL' });
      continue;
    }
    const row = byUrl.get(u);
    if (!row) notCrawled.push({ url: u, reason: 'in the sitemap, not reached by the crawl' });
    else if (Number(row.status) >= 400) notCrawled.push({ url: u, reason: `in the sitemap, answers HTTP ${row.status}` });
    else if (row.redirectedTo && normalizeUrl(row.redirectedTo) !== u)
      notCrawled.push({ url: u, reason: `in the sitemap, redirects to ${normalizeUrl(row.redirectedTo)}` });
  }
  const notInSitemap = [];
  for (const [u, row] of byUrl) {
    if (sitemap.has(u) || new URL(u).origin !== origin) continue;
    const status = Number(row.status);
    if (!(status >= 200 && status < 300)) continue;
    if (row.redirectedTo && normalizeUrl(row.redirectedTo) !== u) continue;
    if (row.contentType && !/html/i.test(row.contentType)) continue;
    const rec = records.get(u);
    if (rec?.robots?.noindex) continue;
    if (rec?.canonical && rec.canonical !== u) continue;
    if (/noindex/i.test(String(row.meta?.robots ?? ''))) continue;
    notInSitemap.push(u);
  }
  return { notCrawled, notInSitemap };
}

/**
 * Build a probe row (CONTRACT.md probe row shape, source "seo").
 * @param {string} code - Registry code.
 * @param {string} url - Page or link URL.
 * @param {string} detail - Detail.
 * @param {string|null} selector - Selector.
 * @returns {object} Row.
 */
function probeRow(code, url, detail, selector) {
  const info = probeInfo(code);
  return {
    id: findingId(code, url, detail),
    code,
    severity: info.severity,
    class: info.class,
    url,
    viewport: null,
    scheme: null,
    selector: selector ?? null,
    detail,
    rect: null,
    evidence: ['state/seo.json'],
    source: SUB,
    at: new Date().toISOString(),
  };
}

/**
 * Entry point.
 * @param {string[]} argv - Arguments after the subcommand.
 * @returns {Promise<number>} Exit code.
 */
export async function main(argv) {
  const opts = parseCli(argv, { options: OPTIONS });
  const maxLinks = intFlag(opts.maxLinks, '--max-links', DEFAULT_MAX_LINKS, 0);
  const maxRows = intFlag(opts.maxRows, '--max-rows', DEFAULT_MAX_ROWS, 1);
  if (!opts.out) throw new UsageError('--url or --out is required');
  const paths = prepareOut(opts.out);
  let target = opts.url;
  if (!target) {
    target = normalizeUrl(readJson(paths.run, {})?.url ?? '');
    if (!target) throw new UsageError('--url is required (state/run.json has no url)');
  }
  const origin = new URL(target).origin;
  const pagesDoc = readJson(paths.pages, null);

  let selection;
  let source;
  if (opts.pages !== undefined) {
    selection = { urls: parsePageList(opts.pages, origin), gaps: [] };
    source = 'pages-flag';
  } else {
    const fromState = pagesFromState(pagesDoc, origin);
    source = fromState.urls.length ? 'pages.json' : 'url';
    selection = fromState.urls.length ? fromState : { urls: [target], gaps: fromState.gaps };
  }
  const gaps = [...selection.gaps];
  for (const url of selection.urls.splice(opts.maxPages)) gaps.push({ item: url, reason: `seo not checked: max-pages cap reached (${opts.maxPages})` });

  const checkpoint = path.join(paths.state, CHECKPOINT);
  if (!opts.resume) fs.rmSync(checkpoint, { force: true });
  const prior = opts.resume ? readJson(paths.seo, null) : null;
  const startedAt = prior?.startedAt ?? new Date().toISOString();
  const rows = opts.resume ? readJsonl(checkpoint).filter((r) => r?.url && !r.error) : [];
  if (opts.resume) writeJsonlAtomic(checkpoint, rows);
  const done = new Set(rows.map((r) => r.url));

  const limiter = createRateLimiter(opts.rate);
  const save = (extra = {}) =>
    writeJsonAtomic(paths.seo, {
      tool: SUB,
      url: target,
      origin,
      source,
      startedAt,
      updatedAt: new Date().toISOString(),
      limits: LIMITS,
      pages: rows.map((r) => ({ ...r.record, error: r.error ?? null, links: { internal: r.links.filter((l) => l.internal).length, external: r.links.filter((l) => !l.internal).length } })),
      links: prior?.links ?? null,
      sitemap: prior?.sitemap ?? null,
      gaps: [...gaps, ...rows.flatMap((r) => r.gaps ?? [])],
      counts: {},
      ...extra,
    });

  let attempted = 0;
  const pageQueue = selection.urls.filter((u) => !done.has(u));
  if (pageQueue.length) {
    const browser = await launchBrowser();
    let ctx = null;
    try {
      ctx = await newContext(browser, { width: WIDTH, scheme: 'light', stubWrites: opts.stubWrites, allowThirdParty: opts.allowThirdParty, limiter, origin });
      for (const url of pageQueue) {
        attempted += 1;
        const row = { url, record: { url, status: null }, issues: [], links: [], gaps: [], error: null, at: null };
        const verdict = urlVerdict(url, { origin });
        if (!verdict.visit) {
          row.error = `skipped:${verdict.reason}`;
          row.gaps.push({ item: url, reason: `seo not checked: ${verdict.reason}` });
        } else {
          const page = await ctx.context.newPage();
          try {
            const { response } = await gotoWithRetry(page, url);
            const status = response?.status() ?? null;
            const headers = response ? await response.allHeaders().catch(() => ({})) : {};
            if (status !== null && status >= 400) {
              row.error = `HTTP ${status}`;
              row.record = { url, status };
              row.gaps.push({ item: url, reason: `seo not checked: HTTP ${status}` });
            } else {
              await settle(page, { scroll: false, readyMs: 8000, stableMs: 3000 });
              const raw = await page.evaluate(extractInPage);
              const finalUrl = normalizeUrl(page.url()) ?? page.url();
              const { record, issues } = analysePage(url, raw, { status, finalUrl, xRobotsTag: headers['x-robots-tag'] ?? null, origin });
              row.record = record;
              row.issues = issues;
              for (const l of raw.links) {
                const n = normalizeUrl(l.href);
                if (!n) continue;
                const internal = new URL(n).origin === origin;
                row.links.push({ url: n, internal, text: l.text, selector: l.selector, inNav: l.inNav });
              }
              if (raw.links.length >= 2000 && raw.linksTotal > raw.links.length)
                row.gaps.push({ item: `${url} links`, reason: `only the first 2000 of ${raw.linksTotal} links were read (anchors with a hash-only href are not counted)` });
            }
          } catch (err) {
            row.error = errText(err);
            row.gaps.push({ item: url, reason: `seo not checked: ${errText(err)}` });
          } finally {
            await page.close().catch(() => {});
          }
        }
        row.at = new Date().toISOString();
        rows.push(row);
        appendJsonl(checkpoint, [row]);
        save();
      }
    } finally {
      if (ctx) {
        flushRunEvents(paths.out, ctx.events, SUB);
        await ctx.context.close().catch(() => {});
      }
      await browser.close().catch(() => {});
    }
  }

  const loaded = rows.filter((r) => !r.error);
  const records = new Map(loaded.map((r) => [r.url, r.record]));
  const issues = [];
  for (const r of loaded) for (const i of r.issues) issues.push({ ...i, url: r.url });

  // Duplicate titles across the checked pages.
  const byTitle = new Map();
  for (const r of loaded) {
    const t = (r.record.title ?? '').trim().toLowerCase();
    if (!t) continue;
    if (!byTitle.has(t)) byTitle.set(t, []);
    byTitle.get(t).push(r.url);
  }
  for (const urls of byTitle.values())
    if (urls.length > 1)
      for (const u of urls)
        issues.push({ code: 'SEO_TITLE_DUPLICATE', url: u, selector: 'head > title', detail: `title "${records.get(u).title.slice(0, 80)}" is shared with ${urls.length - 1} other page(s): ${urls.filter((x) => x !== u).slice(0, 5).join(', ')}` });

  // Link inventory: every distinct target with the pages linking to it.
  const crawlRows = Array.isArray(pagesDoc?.pages) ? pagesDoc.pages : [];
  const crawlStatus = new Map();
  for (const row of crawlRows) {
    const u = normalizeUrl(row?.url ?? '');
    if (u && row.status !== null && row.status !== undefined) crawlStatus.set(u, row);
  }
  const crawlExternal = new Map();
  for (const ex of Array.isArray(pagesDoc?.external) ? pagesDoc.external : []) {
    const u = normalizeUrl(ex?.url ?? '');
    if (u && ex.checked) crawlExternal.set(u, ex);
  }
  const priorLinks = new Map();
  if (opts.resume) for (const l of prior?.links?.checked ?? []) if (l.status !== undefined && l.method) priorLinks.set(l.url, l);

  const targets = new Map();
  const noteTarget = (url, internal, from, extra = {}) => {
    if (!targets.has(url)) targets.set(url, { url, internal, foundOn: [], texts: [], selectors: [], ...extra });
    const t = targets.get(url);
    if (from && !t.foundOn.includes(from) && t.foundOn.length < 50) t.foundOn.push(from);
    if (extra.text && t.texts.length < 3 && !t.texts.includes(extra.text)) t.texts.push(extra.text);
    if (extra.selector && t.selectors.length < 3) t.selectors.push(`${from} ${extra.selector}`);
    if (extra.canonicalOf) t.canonicalOf = [...new Set([...(t.canonicalOf ?? []), from])];
    return t;
  };
  const navLinked = new Set();
  for (const r of loaded) {
    for (const l of r.links) {
      if (l.url === r.url) continue;
      noteTarget(l.url, l.internal, r.url, { text: l.text, selector: l.selector });
      if (l.inNav) navLinked.add(l.url);
    }
    const c = r.record.canonical;
    if (c && c !== r.url && new URL(c).origin === origin) noteTarget(c, true, r.url, { canonicalOf: true });
  }

  const linkResults = [];
  const toCheck = [];
  for (const t of targets.values()) {
    const res = { url: t.url, kind: t.internal ? 'internal' : 'external', foundOn: t.foundOn, texts: t.texts, selectors: t.selectors, canonicalOf: t.canonicalOf ?? [] };
    if (t.internal) {
      const verdict = urlVerdict(t.url, { origin });
      if (!verdict.visit && !String(verdict.reason).startsWith('file-extension')) {
        gaps.push({ item: t.url, reason: `link not checked: ${verdict.reason}` });
        linkResults.push({ ...res, checked: false, reason: verdict.reason });
        continue;
      }
      const known = records.get(t.url) ? { status: records.get(t.url).status } : crawlStatus.get(t.url);
      if (known && known.status !== null && known.status !== undefined) {
        const redirectedTo = known.redirectedTo ? normalizeUrl(known.redirectedTo) : null;
        linkResults.push({ ...res, checked: true, method: records.get(t.url) ? 'seo-load' : 'crawl', status: Number(known.status), ok: Number(known.status) < 400, finalUrl: redirectedTo ?? t.url, redirected: Boolean(redirectedTo && redirectedTo !== t.url), error: null });
        continue;
      }
    } else {
      if (opts.noExternal) {
        linkResults.push({ ...res, checked: false, reason: 'no-external' });
        continue;
      }
      const known = crawlExternal.get(t.url);
      if (known) {
        linkResults.push({ ...res, checked: true, method: `crawl-${String(known.method ?? 'HEAD').toLowerCase()}`, status: known.status ?? null, ok: Boolean(known.ok), finalUrl: known.finalUrl ?? t.url, redirected: Boolean(known.redirected), error: known.error ?? null });
        continue;
      }
    }
    const was = priorLinks.get(t.url);
    if (was) {
      linkResults.push({ ...res, checked: true, method: was.method, status: was.status, ok: was.ok, finalUrl: was.finalUrl, redirected: was.redirected, error: was.error });
      continue;
    }
    toCheck.push(res);
  }
  if (opts.noExternal) {
    const skipped = linkResults.filter((l) => l.reason === 'no-external').length;
    if (skipped) gaps.push({ item: 'external links', reason: `--no-external: ${skipped} off-site link(s) not checked` });
  }
  const overflow = toCheck.splice(maxLinks);
  for (const l of overflow) {
    linkResults.push({ ...l, checked: false, reason: 'max-links' });
    gaps.push({ item: l.url, reason: `link not checked: --max-links cap reached (${maxLinks})` });
  }
  const hostLimiters = new Map();
  const limiterFor = (l) => {
    if (l.kind === 'internal') return limiter;
    const host = new URL(l.url).host;
    if (!hostLimiters.has(host)) hostLimiters.set(host, createRateLimiter(opts.rate));
    return hostLimiters.get(host);
  };
  let next = 0;
  const worker = async () => {
    while (next < toCheck.length) {
      const l = toCheck[next++];
      const r = await checkLink(l.url, limiterFor(l));
      linkResults.push({ ...l, checked: true, ...r });
    }
  };
  await Promise.all(Array.from({ length: Math.min(LINK_CONCURRENCY, toCheck.length) }, worker));
  linkResults.sort((a, b) => a.url.localeCompare(b.url));

  for (const l of linkResults) {
    if (!l.checked) continue;
    const broken = l.status === null || l.status >= 400;
    if (broken) {
      const code = l.kind === 'internal' ? 'LINK_BROKEN_INTERNAL' : 'LINK_BROKEN_EXTERNAL';
      const what = l.status === null ? `does not resolve (${l.error ?? 'no response'})` : `returns HTTP ${l.status}`;
      for (const from of l.foundOn.length ? l.foundOn : [target]) {
        const sel = l.selectors.find((s) => s.startsWith(`${from} `));
        issues.push({ code, url: from, selector: sel ? sel.slice(from.length + 1) : null, detail: `link to ${l.url} ${what} (${l.method})${l.texts[0] ? `, text "${l.texts[0]}"` : ''}` });
      }
    }
    for (const page of l.canonicalOf ?? []) {
      if (broken) issues.push({ code: 'SEO_CANONICAL', url: page, selector: 'link[rel="canonical"]', detail: `canonical target ${l.url} returns ${l.status ?? 'no response'}` });
      else if (l.redirected && l.finalUrl !== l.url) issues.push({ code: 'SEO_CANONICAL', url: page, selector: 'link[rel="canonical"]', detail: `canonical target ${l.url} redirects to ${l.finalUrl}` });
    }
  }

  // noindex on a page the site navigation or the sitemap points at.
  const sitemapSet = new Set((pagesDoc?.sitemap?.urls ?? []).map((u) => normalizeUrl(u)).filter(Boolean));
  for (const r of loaded) {
    if (!r.record.robots?.noindex) continue;
    const why = [sitemapSet.has(r.url) ? 'listed in the sitemap' : null, navLinked.has(r.url) ? 'linked from the site navigation' : null].filter(Boolean);
    if (why.length) issues.push({ code: 'SEO_ROBOTS_NOINDEX', url: r.url, selector: 'head', detail: `noindex (${r.record.robots.sources.join('; ')}) on a page ${why.join(' and ')}` });
  }

  // Sitemap against crawl.
  let sitemap = null;
  if (!pagesDoc) {
    gaps.push({ item: 'sitemap-vs-crawl diff', reason: 'state/pages.json missing: run crawl first' });
  } else {
    let urls = Array.isArray(pagesDoc.sitemap?.urls) ? pagesDoc.sitemap.urls : null;
    let sources = pagesDoc.sitemap?.sources ?? [];
    let via = 'pages.json';
    if (!urls) {
      const smGaps = [];
      const robotsSitemaps = pagesDoc.robots?.sitemaps ?? readJson(paths.run, {})?.robots?.sitemaps ?? [];
      const sm = await collectSitemaps({ origin, robotsSitemaps, limiter, gaps: smGaps });
      for (const g of smGaps) gaps.push({ item: g.item, reason: g.reason });
      urls = sm.urls;
      sources = sm.sources;
      via = 'fetched';
    }
    if (!urls.length) {
      gaps.push({ item: 'sitemap-vs-crawl diff', reason: 'no sitemap URLs found (no readable sitemap.xml or robots Sitemap: line)' });
      sitemap = { via, sources, urls: 0, notCrawled: [], notInSitemap: [] };
    } else {
      const diff = sitemapDiff(urls, crawlRows, origin, records);
      const capped = (pagesDoc.gaps ?? []).some((g) => /max-pages/i.test(String(g?.reason ?? '')));
      for (const d of diff.notCrawled)
        issues.push({ code: 'SEO_SITEMAP_DIFF', url: d.url, selector: null, detail: `${d.reason}${capped && /not reached/.test(d.reason) ? ' (the crawl hit its max-pages cap)' : ''}` });
      for (const u of diff.notInSitemap) issues.push({ code: 'SEO_SITEMAP_DIFF', url: u, selector: null, detail: 'crawled page missing from the sitemap' });
      sitemap = { via, sources, urls: urls.length, notCrawled: diff.notCrawled, notInSitemap: diff.notInSitemap };
    }
  }

  // Probe rows: cap per code, the remainder is a gap.
  const perCode = new Map();
  const probeRows = [];
  const seenIds = new Set();
  for (const i of issues) {
    const row = probeRow(i.code, i.url, i.detail, i.selector);
    if (seenIds.has(row.id)) continue;
    seenIds.add(row.id);
    const n = (perCode.get(i.code) ?? 0) + 1;
    perCode.set(i.code, n);
    if (n > maxRows) continue;
    probeRows.push(row);
  }
  for (const [code, n] of perCode) if (n > maxRows) gaps.push({ item: code, reason: `--max-rows ${maxRows} reached: ${n - maxRows} more ${code} row(s) not written` });
  const existing = readJsonl(paths.probes).filter((r) => r?.source !== SUB);
  writeJsonlAtomic(paths.probes, [...existing, ...probeRows]);

  const counts = {};
  for (const r of probeRows) counts[r.code] = (counts[r.code] ?? 0) + 1;
  const links = {
    checked: linkResults,
    total: linkResults.length,
    internal: linkResults.filter((l) => l.kind === 'internal').length,
    external: linkResults.filter((l) => l.kind === 'external').length,
    broken: linkResults.filter((l) => l.checked && (l.status === null || l.status >= 400)).length,
    unchecked: linkResults.filter((l) => !l.checked).length,
  };
  save({ links, sitemap, counts, rows: probeRows.length });
  process.stdout.write(
    `${JSON.stringify({ pages: loaded.length, attempted, rows: probeRows.length, counts, links: { total: links.total, broken: links.broken, unchecked: links.unchecked }, sitemap: sitemap ? { urls: sitemap.urls, notCrawled: sitemap.notCrawled.length, notInSitemap: sitemap.notInSitemap.length } : null, gaps: readJson(paths.seo, {}).gaps?.length ?? 0, out: paths.seo })}\n`
  );
  if (!loaded.length) throw new GateError('no page could be checked');
  return 0;
}

runCli(import.meta.url, main, USAGE);
