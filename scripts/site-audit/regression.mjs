/**
 * site-audit regression: a Playwright visual regression suite generated from the audit state.
 *
 * Writes <out>/regression/:
 *   playwright.config.ts   chromium, snapshot paths under __screenshots__/<platform>/, workers derived from --rate
 *   site.spec.ts           one toHaveScreenshot test per page x viewport x scheme from state, with the same settle
 *                          steps and write blocker as the collectors, inlined (the suite has no dependency on blitz)
 *   site.spec.mjs          the same spec without type annotations, so `node --check` can parse it
 *   README.md              how to record baselines and run the suite with the project's own @playwright/test
 *
 * Cells come from screenshots/index.json (the shots capture took, with each page's slug and dark decision), else
 * from the required rows of state/pages.json, else from --url alone. Pages and cells left out are recorded as gaps in
 * state/regression.json. Existing baselines under regression/__screenshots__/ are never touched.
 *
 * No browser and no network: --rate, --stub-writes and --allow-third-party become the suite's defaults (each can be
 * overridden with an environment variable when the suite runs). --resume has no effect: the files are regenerated.
 *
 * Exit: 0 ok · 2 usage or refused --out · 4 no page to cover.
 */
import fs from 'node:fs';
import path from 'node:path';
import {
  BUSY_SELECTOR,
  DENY_RE,
  DESTRUCTIVE_RE,
  GUARD_PATH,
  GateError,
  IN_PAGE_GUARD_SOURCE,
  MOBILE_MAX_WIDTH,
  SAFE_METHODS,
  SKIP_RE,
  THIRD_PARTY_BLOCKLIST,
  UsageError,
  VIEWPORTS,
  WORKER_PARAM,
  clickVerdict,
  normalizeUrl,
  parseCli,
  prepareOut,
  readJson,
  runCli,
  writeFileAtomic,
  writeJsonAtomic,
} from './lib.mjs';
import { parseSchemes, parseViewports, selectPages, slugFor } from './capture.mjs';

export const USAGE = `Usage: site-audit.sh regression [--out <dir> | --url <url>] [--viewports 1920,1440,768,390,375]
                          [--schemes light,dark] [--mask <css>[,<css>]] [--max-diff-ratio 0.01]
  Writes regression/playwright.config.ts, site.spec.ts, site.spec.mjs and README.md under --out, one
  toHaveScreenshot test per page x viewport x scheme from screenshots/index.json (else state/pages.json, else --url).
  --viewports, --schemes  restrict the cells (default: every cell capture took)
  --mask                  selectors masked in every screenshot (clocks, carousels, personalised content)
  --max-diff-ratio        tolerated share of differing pixels per screenshot (default 0.01)
  --rate, --stub-writes and --allow-third-party become the suite's defaults.`;

const OPTIONS = {
  viewports: { type: 'string' },
  schemes: { type: 'string' },
  mask: { type: 'string' },
  'max-diff-ratio': { type: 'string' },
};

export const REGRESSION_DIR = 'regression';
export const DEFAULT_MAX_DIFF_RATIO = 0.01;

/**
 * Parse --mask: comma-separated CSS selectors (a selector holding a comma cannot be given here).
 * @param {string|undefined} value - Flag value.
 * @returns {string[]} Selectors.
 * @throws {UsageError} For an empty list when the flag is given.
 */
export function parseMask(value) {
  if (value === undefined) return [];
  const out = String(value)
    .split(',')
    .map((s) => s.trim())
    .filter(Boolean);
  if (!out.length) throw new UsageError('--mask must list at least one selector');
  return [...new Set(out)];
}

/**
 * Parse --max-diff-ratio.
 * @param {string|undefined} value - Flag value.
 * @returns {number} Ratio in [0, 1].
 * @throws {UsageError} Outside [0, 1].
 */
export function parseDiffRatio(value) {
  if (value === undefined) return DEFAULT_MAX_DIFF_RATIO;
  const n = Number(value);
  if (!Number.isFinite(n) || n < 0 || n > 1) throw new UsageError(`--max-diff-ratio must be a number from 0 to 1: ${value}`);
  return n;
}

/**
 * Path plus query of a URL, for joining onto the suite's base URL.
 * @param {string} url - Absolute URL.
 * @returns {string} Path and query, starting with '/'.
 */
const pathOf = (url) => {
  const u = new URL(url);
  return `${u.pathname || '/'}${u.search}`;
};

/**
 * Plan the suite: pages, their cells and the gaps, from the audit state.
 * @param {{index: object|null, pagesDoc: object|null, url: string|null, origin: string|null, viewports: number[]|null, schemes: string[]|null, maxPages: number}} input - State and options.
 * @returns {{origin: string|null, source: string, pages: {url: string, path: string, slug: string, cells: {width: number, scheme: string}[], toggle: {selector: string, name: string}|null}[], gaps: {item: string, reason: string}[]}} Plan.
 */
export function planSuite(input) {
  const { index, pagesDoc, viewports, schemes, maxPages } = input;
  let origin = input.origin ?? null;
  if (!origin)
    for (const cand of [index?.origin, index?.url, pagesDoc?.pages?.[0]?.url]) {
      const n = cand ? normalizeUrl(String(cand)) : null;
      if (n) {
        origin = new URL(n).origin;
        break;
      }
    }
  const gaps = [];
  const pages = [];
  const keep = (w, s) => (!viewports || viewports.includes(w)) && (!schemes || schemes.includes(s));
  const sameOrigin = (u) => !origin || new URL(u).origin === origin;

  if (index && Array.isArray(index.shots) && index.shots.length) {
    const byUrl = new Map();
    for (const rec of Array.isArray(index.pages) ? index.pages : []) {
      const u = normalizeUrl(String(rec?.url ?? ''));
      if (u && !byUrl.has(u)) byUrl.set(u, { rec, shots: [] });
    }
    for (const shot of index.shots) {
      const u = normalizeUrl(String(shot?.url ?? ''));
      if (!u) continue;
      if (!byUrl.has(u)) byUrl.set(u, { rec: { url: u, slug: shot.slug }, shots: [] });
      byUrl.get(u).shots.push(shot);
    }
    const taken = new Map();
    for (const { rec } of byUrl.values()) if (rec.slug) taken.set(rec.slug, normalizeUrl(rec.url));
    for (const [u, { rec, shots }] of byUrl) {
      if (!sameOrigin(u)) {
        gaps.push({ item: u, reason: 'not in the regression suite: off-origin page' });
        continue;
      }
      const slug = rec.slug || slugFor(u, taken);
      const cells = [];
      const seen = new Set();
      for (const shot of shots) {
        const width = Number(shot.width ?? shot.viewport);
        const scheme = shot.scheme;
        const key = `${width}|${scheme}`;
        if (seen.has(key) || !Number.isInteger(width) || (scheme !== 'light' && scheme !== 'dark')) continue;
        seen.add(key);
        if (!keep(width, scheme)) continue;
        if (shot.error) {
          gaps.push({ item: `${u} @${width} ${scheme}`, reason: `not in the regression suite: capture failed (${shot.error})` });
          continue;
        }
        cells.push({ width, scheme });
      }
      const wanted = (viewports ?? index.viewports ?? []).map(Number);
      const wantedSchemes = schemes ?? index.schemes ?? [];
      const dark = rec.dark ?? null;
      for (const w of wanted)
        for (const s of wantedSchemes)
          if (!seen.has(`${w}|${s}`)) {
            const reason =
              s === 'dark' && dark && dark.supported === false
                ? `not in the regression suite: no dark-scheme support (${dark.reason ?? 'capture found none'})`
                : 'not in the regression suite: no capture of this cell in screenshots/index.json';
            gaps.push({ item: `${u} @${w} ${s}`, reason });
          }
      if (!cells.length) {
        gaps.push({ item: u, reason: 'not in the regression suite: no usable capture for the requested cells' });
        continue;
      }
      cells.sort((a, b) => b.width - a.width || a.scheme.localeCompare(b.scheme));
      let toggle = null;
      if (dark && Array.isArray(dark.via) && dark.via.includes('toggle') && dark.toggle?.selector && clickVerdict(dark.toggle.name).press)
        toggle = { selector: String(dark.toggle.selector), name: String(dark.toggle.name) };
      pages.push({ url: u, path: pathOf(u), slug, cells, toggle });
    }
    const over = pages.splice(maxPages);
    for (const p of over) gaps.push({ item: p.url, reason: `not in the regression suite: max-pages cap reached (${maxPages})` });
    return { origin, source: 'screenshots/index.json', pages, gaps };
  }

  const widths = viewports ?? [1440, 390];
  const wantedSchemes = schemes ?? ['light', 'dark'];
  const cells = widths.flatMap((width) => wantedSchemes.map((scheme) => ({ width, scheme })));
  let urls = [];
  let source;
  if (pagesDoc && Array.isArray(pagesDoc.pages) && pagesDoc.pages.length) {
    const sel = selectPages(pagesDoc, { origin, cap: maxPages, capReason: `max-pages cap reached (${maxPages})` });
    urls = sel.urls;
    for (const g of sel.gaps) gaps.push({ item: g.item, reason: g.reason.replace(/^not captured: /, 'not in the regression suite: ') });
    source = 'state/pages.json';
  } else if (input.url) {
    urls = [input.url];
    source = 'url';
  } else source = 'none';
  const taken = new Map();
  for (const u of urls) pages.push({ url: u, path: pathOf(u), slug: slugFor(u, taken), cells: cells.map((c) => ({ ...c })), toggle: null });
  return { origin, source, pages, gaps };
}

/**
 * Optional TypeScript fragment: the text for the .ts spec, nothing for the .mjs twin.
 * @param {boolean} ts - TypeScript output.
 * @returns {(s: string) => string} Fragment picker.
 */
const typed = (ts) => (s) => (ts ? s : '');

/**
 * Source of the spec, in TypeScript (ts) or plain JavaScript.
 * @param {{origin: string, pages: object[], rate: number, stubWrites: boolean, allowThirdParty: boolean, mask: string[], maxDiffRatio: number, generatedAt: string, out: string}} cfg - Suite settings.
 * @param {boolean} ts - TypeScript output.
 * @returns {string} Spec source.
 */
export function renderSpec(cfg, ts) {
  const T = typed(ts);
  const J = (v) => JSON.stringify(v);
  const viewports = Object.fromEntries(Object.entries(VIEWPORTS).map(([w, v]) => [w, { width: v.width, height: v.height }]));
  const pagesJson = JSON.stringify(cfg.pages.map(({ path: p, slug, cells, toggle }) => ({ path: p, slug, cells, toggle })), null, 2);
  return String.raw`// Visual regression suite generated by blitz site-audit (site-audit.sh regression) on ${cfg.generatedAt}.
// Source audit: ${cfg.out}
// One toHaveScreenshot test per page x viewport x scheme. Writes never leave the browser: every method other than
// GET, HEAD and OPTIONS is aborted (or answered 204 with SITE_AUDIT_STUB_WRITES=1); an in-page guard stops
// sendBeacon, keepalive fetches sent while a page unloads, window.open, and WebSockets (workers included); new
// windows and sign-out, delete or payment URLs are never loaded; analytics hosts
// are blocked. Regenerate with site-audit.sh regression; edits here are overwritten.
import { test, expect } from '@playwright/test';
${T("import type { BrowserContext, Page, Route } from '@playwright/test';\n")}
const ORIGIN = ${J(cfg.origin)};
const BASE_URL = (process.env.SITE_AUDIT_BASE_URL || ORIGIN).replace(/\/+$/, '');
const envFlag = (name${T(': string')}, fallback${T(': boolean')})${T(': boolean')} =>
  process.env[name] === undefined ? fallback : process.env[name] === '1';
const STUB_WRITES = envFlag('SITE_AUDIT_STUB_WRITES', ${J(cfg.stubWrites)});
const ALLOW_THIRD_PARTY = envFlag('SITE_AUDIT_ALLOW_THIRD_PARTY', ${J(cfg.allowThirdParty)});
const RATE = Number(process.env.SITE_AUDIT_RATE ?? ${J(cfg.rate)});
const MAX_DIFF_PIXEL_RATIO = Number(process.env.SITE_AUDIT_MAX_DIFF_RATIO ?? ${J(cfg.maxDiffRatio)});
const MASK_SELECTORS${T(': string[]')} = ${J(cfg.mask)};
const BUSY_SELECTOR = ${J(BUSY_SELECTOR)};
const SAFE_METHODS = new Set(${J([...SAFE_METHODS])});
const GUARD_PATH = ${J(GUARD_PATH)};
const WORKER_PARAM = ${J(WORKER_PARAM)};
const GUARD_SOURCE${T(': string')} = ${J(IN_PAGE_GUARD_SOURCE)};
const SKIP_RE = ${SKIP_RE};
const DENY_RE = ${DENY_RE};
const THIRD_PARTY_BLOCKLIST${T(': string[]')} = ${J([...THIRD_PARTY_BLOCKLIST])};
const DESTRUCTIVE_RE = ${DESTRUCTIVE_RE};
const MOBILE_MAX_WIDTH = ${MOBILE_MAX_WIDTH};
const VIEWPORTS${T(': Record<string, { width: number; height: number }>')} = ${J(viewports)};
${T(`
type Cell = { width: number; scheme: 'light' | 'dark' };
type SitePage = { path: string; slug: string; cells: Cell[]; toggle: { selector: string; name: string } | null };
`)}
const PAGES${T(': SitePage[]')} = ${pagesJson};

const sleep = (ms${T(': number')}) => new Promise((resolve) => setTimeout(resolve, ms));

/** The in-page guard (non-GET and keepalive fetch, sendBeacon, window.open, WebSocket, workers) as a script. */
function guardScript(worker${T(': boolean')})${T(': string')} {
  const cfg = { safeMethods: [...SAFE_METHODS], stubWrites: STUB_WRITES, guardPath: GUARD_PATH, workerParam: WORKER_PARAM, worker };
  return '(' + GUARD_SOURCE + ')(' + JSON.stringify(cfg) + ');\n';
}

/** Whether a URL is a sign-out, auth callback, delete, unsubscribe, payment or checkout URL: never loaded. */
function refusedUrl(url${T(': string')})${T(': boolean')} {
  try {
    const u = new URL(url);
    const target = u.pathname + u.search;
    return SKIP_RE.test(target) || DENY_RE.test(target);
  } catch {
    return false;
  }
}

/** The blocklist entry a request URL matches (host suffix, or host plus path prefix), or null. */
function thirdPartyMatch(url${T(': string')})${T(': string | null')} {
  let u${T(': URL')};
  try {
    u = new URL(url);
  } catch {
    return null;
  }
  const host = u.hostname.toLowerCase();
  for (const entry of THIRD_PARTY_BLOCKLIST) {
    const slash = entry.indexOf('/');
    const eh = slash < 0 ? entry : entry.slice(0, slash);
    const ep = slash < 0 ? '' : entry.slice(slash);
    if ((host === eh || host.endsWith('.' + eh)) && u.pathname.startsWith(ep)) return entry;
  }
  return null;
}

// Same-origin navigations per second, shared by the workers: each worker takes RATE / workers.
let nextSlot = 0;
async function rateLimit()${T(': Promise<void>')} {
  if (!(RATE > 0)) return;
  const workers = Math.max(1, test.info().config.workers || 1);
  const interval = (1000 * workers) / RATE;
  const now = Date.now();
  const at = Math.max(now, nextSlot);
  nextSlot = at + interval;
  if (at > now) await sleep(at - now);
}

/**
 * Write blocker: every request of the context goes through it, popups and workers included. Only GET, HEAD and
 * OPTIONS are sent; the in-page guard runs first in every frame and worker; new windows are never loaded.
 */
async function blockWrites(context${T(': BrowserContext')}, blocked${T(': string[]')})${T(': Promise<void>')} {
  const origin = new URL(BASE_URL).origin;
  const workerGuard = guardScript(true);
  const note = (row${T(': any')}) => {
    if (!row || typeof row !== 'object') return;
    const url = String(row.url).slice(0, 300);
    if (row.kind === 'write' || row.kind === 'beacon' || row.kind === 'websocket') blocked.push(String(row.method) + ' ' + url);
    else if (row.kind === 'popup') blocked.push('POPUP ' + url);
    else if (row.kind === 'worker-refused') blocked.push('WORKER ' + url);
  };
  await context.exposeBinding('__siteAuditRecord', (_source${T(': unknown')}, row${T(': unknown')}) => note(row));
  await context.addInitScript({ content: guardScript(false) });
  await context.route('**/*', async (route) => {
    const req = route.request();
    const method = req.method().toUpperCase();
    let u${T(': URL | null')} = null;
    try {
      u = new URL(req.url());
    } catch {
      u = null;
    }
    try {
      if (u && /^https?:$/.test(u.protocol) && u.pathname.startsWith(GUARD_PATH)) {
        const name = u.pathname.slice(GUARD_PATH.length);
        if (name === 'record') {
          try {
            note(JSON.parse(u.searchParams.get('d') || 'null'));
          } catch {
            // A malformed row: the stop it reports already happened.
          }
          return await route.fulfill({ status: 204, headers: { 'access-control-allow-origin': '*' }, body: '' });
        }
        if (name === 'worker-guard.js')
          return await route.fulfill({
            status: 200,
            headers: { 'content-type': 'text/javascript; charset=utf-8', 'access-control-allow-origin': '*' },
            body: workerGuard,
          });
        return await route.fulfill({ status: 404, body: '' });
      }
      if (!SAFE_METHODS.has(method)) {
        blocked.push(method + ' ' + req.url().slice(0, 300));
        if (STUB_WRITES) {
          const reqOrigin = req.headers().origin;
          const headers${T(': Record<string, string>')} = { 'access-control-allow-origin': reqOrigin || '*', 'x-site-audit': 'stubbed-write' };
          if (reqOrigin) headers['access-control-allow-credentials'] = 'true';
          return await route.fulfill({ status: 204, headers, body: '' });
        }
        return await route.abort('blockedbyclient');
      }
      if (!ALLOW_THIRD_PARTY && thirdPartyMatch(req.url())) return await route.abort('blockedbyclient');
      if (u && u.searchParams.has(WORKER_PARAM) && !req.isNavigationRequest()) {
        const type = u.searchParams.get(WORKER_PARAM) === 'module' ? 'module' : 'classic';
        u.searchParams.delete(WORKER_PARAM);
        const response = await route.fetch({ url: u.toString() });
        const headers${T(': Record<string, string>')} = { ...response.headers() };
        for (const h of ['content-length', 'content-encoding', 'transfer-encoding']) delete headers[h];
        headers['content-type'] = 'text/javascript; charset=utf-8';
        const prefix = type === 'module' ? 'import ' + JSON.stringify(u.origin + GUARD_PATH + 'worker-guard.js') + ';\n' : workerGuard;
        return await route.fulfill({ status: response.status(), headers, body: prefix + (await response.text()) });
      }
      if (req.isNavigationRequest()) {
        let hasFrame = true;
        try {
          req.frame();
        } catch {
          hasFrame = false;
        }
        if (!hasFrame) {
          blocked.push('POPUP ' + req.url().slice(0, 300));
          return await route.abort('blockedbyclient');
        }
        if (refusedUrl(req.url())) {
          blocked.push('NAVIGATION ' + req.url().slice(0, 300));
          return await route.abort('blockedbyclient');
        }
        if (u && u.origin === origin) await rateLimit();
      }
      return await route.continue();
    } catch {
      return undefined;
    }
  });
  const ws${T(': any')} = context;
  if (typeof ws.routeWebSocket === 'function')
    await ws.routeWebSocket(/.*/, (socket${T(': any')}) => {
      blocked.push('WEBSOCKET ' + String(socket.url()).slice(0, 300));
      socket.close({ code: 1008, reason: 'site-audit regression: websocket blocked' }).catch(() => {});
    });
}

/**
 * Settle a loaded page: no busy markers, a bounded networkidle, a scroll pass for lazy content, images, fonts and
 * finite animations, then a text-length and layout stability poll.
 */
async function settle(page${T(': Page')})${T(': Promise<void>')} {
  await page.waitForFunction((sel) => !document.querySelector(sel), BUSY_SELECTOR, { timeout: 15000, polling: 250 }).catch(() => {});
  await page.waitForLoadState('networkidle', { timeout: 5000 }).catch(() => {});
  await page
    .evaluate(async () => {
      let steps = 0;
      for (let y = 0; y < document.documentElement.scrollHeight && steps < 60; y += 600, steps += 1) {
        window.scrollTo(0, y);
        await new Promise((r) => setTimeout(r, 120));
      }
      window.scrollTo(0, 0);
      await new Promise((r) => requestAnimationFrame(() => r(null)));
    })
    .catch(() => {});
  await page
    .evaluate(async () => {
      const withCap = (p${T(': Promise<unknown>')}, ms${T(': number')}) => Promise.race([p, new Promise((r) => setTimeout(r, ms))]);
      const imgs = Array.from(document.images)
        .filter((i) => !i.complete)
        .map((i) => new Promise((r) => {
          i.addEventListener('load', r, { once: true });
          i.addEventListener('error', r, { once: true });
        }));
      await withCap(Promise.all(imgs), 3000);
      if (document.fonts && document.fonts.ready) await withCap(document.fonts.ready, 3000);
      const finite = (document.getAnimations ? document.getAnimations() : []).filter((a) => {
        const t = a.effect && a.effect.getComputedTiming ? a.effect.getComputedTiming() : null;
        return a.playState === 'running' && t && Number.isFinite(Number(t.endTime));
      });
      await withCap(Promise.all(finite.map((a) => a.finished.catch(() => null))), 2000);
    })
    .catch(() => {});
  const sample = () =>
    page
      .evaluate(() => {
        const body = document.body;
        if (!body) return '0|0';
        let h = 0;
        const els = body.querySelectorAll('*');
        const n = Math.min(els.length, 400);
        for (let i = 0; i < n; i += 1) {
          const r = els[i].getBoundingClientRect();
          const s = Math.round(r.x) + ',' + Math.round(r.y) + ',' + Math.round(r.width) + ',' + Math.round(r.height) + ';';
          for (let j = 0; j < s.length; j += 1) h = (Math.imul(h, 31) + s.charCodeAt(j)) | 0;
        }
        return (body.innerText || '').length + '|' + els.length + '|' + h;
      })
      .catch(() => null);
  const deadline = Date.now() + 6000;
  let prev = await sample();
  while (Date.now() < deadline) {
    await sleep(500);
    const cur = await sample();
    if (cur !== null && cur === prev) break;
    prev = cur;
  }
}

/**
 * Press the page's theme toggle for a dark cell whose dark theme is reached that way. Never pressed: a destructive
 * name, a form submit button, a link off the site or to a sign-out, delete or payment URL. A navigation the press
 * starts is cancelled before it is sent.
 */
async function pressToggle(page${T(': Page')}, toggle${T(': { selector: string; name: string }')})${T(': Promise<void>')} {
  if (DESTRUCTIVE_RE.test(toggle.name)) return;
  const target = page.locator(toggle.selector).first();
  const info = await target.evaluate(
    (el) => {
      const a = el.closest('a[href]');
      const b = el.closest('button, input');
      const form = b ? (b${T(' as HTMLButtonElement')}).form : null;
      const type = b ? (b.getAttribute('type') || (b.localName === 'button' ? 'submit' : 'text')).toLowerCase() : '';
      return {
        href: a ? (a${T(' as HTMLAnchorElement')}).href : '',
        raw: a ? a.getAttribute('href') || '' : '',
        submit: !!form && (type === 'submit' || type === 'image'),
      };
    },
    null,
    { timeout: 5000 }
  );
  if (info.submit) return;
  if (info.href && !/^\s*(?:#|javascript:)/i.test(info.raw)) {
    let dest${T(': URL')};
    try {
      dest = new URL(info.href);
    } catch {
      return;
    }
    if (dest.origin !== new URL(BASE_URL).origin || refusedUrl(info.href)) return;
  }
  const main = page.mainFrame();
  const guard = (route${T(': Route')}) => {
    const req = route.request();
    let frame = null;
    try {
      frame = req.frame();
    } catch {
      frame = null;
    }
    if (req.isNavigationRequest() && frame === main) return route.abort('aborted');
    return route.fallback();
  };
  await page.route('**/*', guard);
  try {
    await target.click({ timeout: 5000, noWaitAfter: true });
    await page.waitForTimeout(400);
  } finally {
    await page.unroute('**/*', guard);
  }
  await settle(page);
}

test.describe.configure({ mode: 'parallel' });

for (const sitePage of PAGES) {
  for (const cell of sitePage.cells) {
    test(sitePage.slug + ' @' + cell.width + ' ' + cell.scheme, async ({ browser }) => {
      const size = VIEWPORTS[String(cell.width)] || { width: cell.width, height: Math.round(cell.width * 0.625) };
      const mobile = cell.width <= MOBILE_MAX_WIDTH;
      const context = await browser.newContext({
        viewport: size,
        isMobile: mobile,
        hasTouch: mobile,
        deviceScaleFactor: 1,
        colorScheme: cell.scheme,
        serviceWorkers: 'block',
        acceptDownloads: false,
      });
      const blocked${T(': string[]')} = [];
      try {
        await blockWrites(context, blocked);
        const page = await context.newPage();
        page.on('dialog', (dialog) => {
          dialog.dismiss().catch(() => {});
        });
        context.on('page', (extra) => {
          if (extra !== page) extra.close().catch(() => {});
        });
        const response = await page.goto(BASE_URL + sitePage.path, { waitUntil: 'domcontentloaded', timeout: 60000 });
        expect(response ? response.status() : 0, 'HTTP status of ' + sitePage.path).toBeLessThan(400);
        await settle(page);
        if (cell.scheme === 'dark' && sitePage.toggle) await pressToggle(page, sitePage.toggle);
        await expect(page).toHaveScreenshot([sitePage.slug, cell.width + '-' + cell.scheme + '.png'], {
          fullPage: true,
          animations: 'disabled',
          caret: 'hide',
          scale: 'css',
          maxDiffPixelRatio: MAX_DIFF_PIXEL_RATIO,
          mask: MASK_SELECTORS.map((selector) => page.locator(selector)),
          timeout: 30000,
        });
      } finally {
        for (const write of blocked) test.info().annotations.push({ type: 'blocked-write', description: write });
        await context.close();
      }
    });
  }
}
`;
}

/**
 * Source of playwright.config.ts.
 * @param {{rate: number}} cfg - Suite settings.
 * @returns {string} Config source.
 */
export function renderConfig(cfg) {
  return String.raw`// Playwright config for the site-audit regression suite (generated by site-audit.sh regression).
// Run from this directory with the project's own @playwright/test: npx --no-install playwright test
import { defineConfig } from '@playwright/test';

const rate = Number(process.env.SITE_AUDIT_RATE ?? ${JSON.stringify(cfg.rate)});
const workers = process.env.SITE_AUDIT_WORKERS
  ? Number(process.env.SITE_AUDIT_WORKERS)
  : rate > 0
    ? Math.max(1, Math.min(4, Math.floor(rate)))
    : undefined;

export default defineConfig({
  testDir: '.',
  testMatch: 'site.spec.ts',
  snapshotPathTemplate: '{testDir}/__screenshots__/{platform}/{arg}{ext}',
  outputDir: 'test-results',
  timeout: 180000,
  fullyParallel: true,
  forbidOnly: Boolean(process.env.CI),
  retries: 0,
  workers,
  reporter: [['list'], ['html', { open: 'never', outputFolder: 'report' }]],
  expect: { toHaveScreenshot: { animations: 'disabled', caret: 'hide', scale: 'css' } },
  use: { browserName: 'chromium', headless: true, trace: 'retain-on-failure' },
});
`;
}

/**
 * README.md for the suite.
 * @param {{origin: string, pages: object[], tests: number, rate: number, stubWrites: boolean, allowThirdParty: boolean, mask: string[], maxDiffRatio: number, gaps: object[], source: string}} cfg - Suite settings.
 * @returns {string} Markdown.
 */
export function renderReadme(cfg) {
  const L = [];
  L.push('# Visual regression suite', '');
  L.push(
    `Generated by \`site-audit.sh regression\` from \`${cfg.source}\`: ${cfg.pages.length} page(s) of ${cfg.origin}, ${cfg.tests} screenshot test(s), one per page x viewport x scheme.`,
    ''
  );
  L.push('## Requirements', '');
  L.push('- `@playwright/test` installed in your project (`npm install -D @playwright/test`) and its Chromium (`npx playwright install chromium`). The suite uses your installation; it ships no dependencies of its own.', '');
  L.push('## Run', '');
  L.push('From this directory:', '');
  L.push('```bash', '# 1. Record the baselines (first run, or after an intended change)', 'npx --no-install playwright test --update-snapshots', '', '# 2. Compare the site against them', 'npx --no-install playwright test', '', '# Against another deployment of the same site', `SITE_AUDIT_BASE_URL=https://staging.example.com npx --no-install playwright test`, '', '# Open the HTML report', 'npx --no-install playwright show-report report', '```', '');
  L.push('From elsewhere, point at the config: `npx --no-install playwright test -c <path>/playwright.config.ts`. To keep the suite with your code, copy this directory into your repository; the spec does not depend on blitz.', '');
  L.push('Baselines are stored per platform under `__screenshots__/<platform>/<page>/<width>-<scheme>.png`. Fonts and anti-aliasing differ between operating systems, so record and compare on the same platform (for example in the CI image).', '');
  L.push('## Environment', '');
  L.push(
    '| Variable | Default | Effect |',
    '|---|---|---|',
    `| \`SITE_AUDIT_BASE_URL\` | \`${cfg.origin}\` | Site the paths are joined onto. |`,
    `| \`SITE_AUDIT_RATE\` | \`${cfg.rate}\` | Same-origin navigations per second across all workers; 0 lifts the limit. |`,
    '| `SITE_AUDIT_WORKERS` | derived from the rate (1 to 4) | Parallel workers. |',
    `| \`SITE_AUDIT_STUB_WRITES\` | \`${cfg.stubWrites ? 1 : 0}\` | \`1\`: answer blocked writes with an empty 204 instead of aborting them. |`,
    `| \`SITE_AUDIT_ALLOW_THIRD_PARTY\` | \`${cfg.allowThirdParty ? 1 : 0}\` | \`1\`: let analytics and pixel hosts load. |`,
    `| \`SITE_AUDIT_MAX_DIFF_RATIO\` | \`${cfg.maxDiffRatio}\` | Share of pixels allowed to differ per screenshot. |`,
    ''
  );
  L.push('## Safety', '');
  L.push('Every test opens its own browser context with a write blocker: every request other than GET, HEAD and OPTIONS is aborted (or stubbed), an in-page guard stops sendBeacon, keepalive fetches sent while a page unloads, window.open and WebSockets (workers included), new windows and sign-out, delete or payment URLs are never loaded, analytics hosts are blocked, and dialogs are dismissed. Blocked writes are attached to the test as `blocked-write` annotations and never fail it. Dark cells reached through a theme toggle press that toggle; a toggle with a destructive name, a form submit button or a link to a refused URL is never pressed, and a navigation it starts is cancelled.', '');
  L.push('## Stability', '');
  L.push(`Each page is settled before the shot (busy markers gone, network idle, a scroll pass for lazy content, images, fonts and finite animations done, layout stable), and animations and the caret are disabled. Mask content that changes on every load with \`site-audit.sh regression --mask '<selector>,<selector>'\`${cfg.mask.length ? `; masked now: ${cfg.mask.map((m) => `\`${m}\``).join(', ')}` : ''}.`, '');
  if (cfg.gaps.length) {
    L.push('## Not covered', '');
    L.push('| Item | Reason |', '|---|---|');
    for (const g of cfg.gaps) L.push(`| ${String(g.item).replace(/\|/g, '\\|')} | ${String(g.reason).replace(/\|/g, '\\|')} |`);
    L.push('');
  }
  L.push('## Pages', '');
  for (const p of cfg.pages) L.push(`- \`${p.path}\` (${p.slug}): ${p.cells.map((c) => `${c.width} ${c.scheme}`).join(', ')}`);
  L.push('', '`site.spec.mjs` is the same spec without type annotations, kept so the suite can be syntax-checked with `node --check`; the config runs only `site.spec.ts`.', '');
  return L.join('\n');
}

/**
 * Entry point.
 * @param {string[]} argv - Arguments after the subcommand.
 * @returns {Promise<number>} Exit code.
 */
export async function main(argv) {
  const opts = parseCli(argv, { options: OPTIONS });
  if (!opts.out) throw new UsageError('--out or --url is required');
  const viewports = opts.viewports === undefined ? null : parseViewports(opts.viewports);
  const schemes = opts.schemes === undefined ? null : parseSchemes(opts.schemes);
  const mask = parseMask(opts.mask);
  const maxDiffRatio = parseDiffRatio(opts.maxDiffRatio);
  const paths = prepareOut(opts.out);
  const run = readJson(paths.run, null) ?? {};
  const index = readJson(paths.screenshotsIndex, null);
  const pagesDoc = readJson(paths.pages, null);
  const url = opts.url ?? (run.url ? normalizeUrl(run.url) : null);
  const origin = opts.origin ?? (url ? new URL(url).origin : null);
  const plan = planSuite({ index, pagesDoc, url, origin, viewports, schemes, maxPages: opts.maxPages });
  const regressionState = path.join(paths.state, 'regression.json');
  if (!plan.pages.length || !plan.origin) {
    writeJsonAtomic(regressionState, {
      tool: 'regression',
      url,
      origin: plan.origin,
      source: plan.source,
      updatedAt: new Date().toISOString(),
      dir: REGRESSION_DIR,
      pages: [],
      tests: 0,
      gaps: [...plan.gaps, { item: 'lane regression', reason: 'no page to cover: run capture or crawl first, or pass --url' }],
    });
    throw new GateError('no page to cover: run site-audit.sh capture (or crawl) first, or pass --url');
  }
  const generatedAt = new Date().toISOString();
  const tests = plan.pages.reduce((n, p) => n + p.cells.length, 0);
  const cfg = {
    origin: plan.origin,
    pages: plan.pages,
    tests,
    rate: opts.rate,
    stubWrites: opts.stubWrites,
    allowThirdParty: opts.allowThirdParty,
    mask,
    maxDiffRatio,
    generatedAt,
    out: paths.out,
    gaps: plan.gaps,
    source: plan.source,
  };
  const dir = path.join(paths.out, REGRESSION_DIR);
  fs.mkdirSync(dir, { recursive: true });
  writeFileAtomic(path.join(dir, 'playwright.config.ts'), renderConfig(cfg));
  writeFileAtomic(path.join(dir, 'site.spec.ts'), renderSpec(cfg, true));
  writeFileAtomic(path.join(dir, 'site.spec.mjs'), renderSpec(cfg, false));
  writeFileAtomic(path.join(dir, 'README.md'), renderReadme(cfg));
  writeJsonAtomic(regressionState, {
    tool: 'regression',
    url,
    origin: plan.origin,
    source: plan.source,
    updatedAt: generatedAt,
    dir: REGRESSION_DIR,
    files: ['playwright.config.ts', 'site.spec.ts', 'site.spec.mjs', 'README.md'].map((f) => `${REGRESSION_DIR}/${f}`),
    options: { rate: opts.rate, stubWrites: opts.stubWrites, allowThirdParty: opts.allowThirdParty, mask, maxDiffRatio },
    pages: plan.pages,
    tests,
    gaps: plan.gaps,
  });
  process.stdout.write(
    `regression: ${plan.pages.length} page(s), ${tests} screenshot test(s), ${plan.gaps.length} gap(s); wrote ${dir}/{playwright.config.ts,site.spec.ts,site.spec.mjs,README.md}\n`
  );
  return 0;
}

runCli(import.meta.url, main, USAGE);
