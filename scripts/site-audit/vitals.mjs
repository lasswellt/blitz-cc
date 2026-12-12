/**
 * site-audit vitals: Core Web Vitals in the lab, an image audit and failed requests.
 *
 * Engines:
 * - lighthouse: used when node_modules/.bin/lighthouse exists in the current directory (the target project). It is
 *   never fetched from the network. Lighthouse drives a Chromium that this module launches through Playwright with
 *   the write blocker installed on its persistent context, so the pages Lighthouse opens get the same protection.
 * - cdp: otherwise. Each run loads the page in a fresh guarded context with mobile emulation (390 px, touch), 4x
 *   CPU throttling and Slow 4G network conditions through the Chrome DevTools Protocol. PerformanceObserver records
 *   LCP, CLS (largest session window), FCP and TTFB; TBT is the sum of long-task time over 50 ms after FCP; the INP
 *   proxy is the slowest Event Timing interaction over a few scripted clicks on safe, named controls.
 *
 * Every metric is the median of --runs runs (default 3). One run per page also audits the images (oversized,
 * format, lazy loading, missing dimensions) and records failed subresource requests.
 *
 * Findings go to state/probes.jsonl (source "vitals"); the full record goes to state/vitals.json with an `engine`
 * field. Checkpoint: state/vitals-pages.jsonl, one row per page; --resume skips pages already measured the same way.
 *
 * Exit: 0 ok · 2 usage or refused --out · 3 Playwright, Chromium or a requested Lighthouse missing · 4 no page measured.
 */
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {
  GateError,
  PAGE_KIT_SCRIPT,
  ToolMissingError,
  UsageError,
  appendJsonl,
  clickVerdict,
  createRateLimiter,
  findingId,
  flushRunEvents,
  gotoWithRetry,
  installWriteBlocker,
  launchBrowser,
  loadPlaywright,
  newContext,
  normalizeUrl,
  parseCli,
  prepareOut,
  probeInfo,
  readJson,
  readJsonl,
  runCli,
  sleep,
  urlVerdict,
  viewportProfile,
  writeJsonAtomic,
  writeJsonlAtomic,
} from './lib.mjs';
import { pagesFromState, parsePageList } from './seo.mjs';

export const USAGE = `Usage: site-audit.sh vitals [--url <url>] [--out <dir>] [--pages a,b] [--runs N] [--engine auto|lighthouse|cdp]
                      [--width 390] [--no-throttle] [--interactions N] [--max-rows N] [--rate <req/s>]
                      [--stub-writes] [--allow-third-party] [--max-pages N] [--resume]
  Lab Core Web Vitals per page: LCP, CLS, FCP, TTFB, TBT and an INP proxy, the median of --runs runs (default 3).
  --engine auto (default) uses node_modules/.bin/lighthouse from the current directory when present, else the
  built-in CDP engine (mobile emulation, 4x CPU, Slow 4G). --no-throttle turns the CPU and network throttling off.
  --interactions N (default 3) scripted clicks for the INP proxy. Also audits images and failed requests.
  Pages: --pages (paths or same-origin URLs), else the crawled pages in state/pages.json, else --url.
  --url defaults to the url in state/run.json. --max-rows N (default 30) caps rows per code.
  Writes state/vitals.json and appends rows with source "vitals" to state/probes.jsonl.`;

const OPTIONS = {
  pages: { type: 'string' },
  runs: { type: 'string' },
  engine: { type: 'string' },
  width: { type: 'string' },
  'no-throttle': { type: 'boolean' },
  interactions: { type: 'string' },
  'max-rows': { type: 'string' },
};

const SUB = 'vitals';
const CHECKPOINT = 'vitals-pages.jsonl';
const DEFAULT_RUNS = 3;
const DEFAULT_WIDTH = 390;
const DEFAULT_INTERACTIONS = 3;
const DEFAULT_MAX_ROWS = 30;
const MAX_IMAGES = 300;
const LIGHTHOUSE_TIMEOUT_MS = 180000;

/** CDP throttling profile: 4x CPU slowdown and DevTools' Slow 4G conditions (Lighthouse's mobile defaults). */
export const THROTTLING = Object.freeze({
  cpu: 4,
  network: {
    name: 'Slow 4G',
    latencyMs: 562.5,
    downloadKbps: 1474.56,
    uploadKbps: 675,
  },
});

/** Thresholds in ms (cls unitless), one per registry code. */
export const THRESHOLDS = Object.freeze({
  lcp: { code: 'VITALS_LCP', max: 2500, unit: 'ms', label: 'LCP' },
  cls: { code: 'VITALS_CLS', max: 0.1, unit: '', label: 'CLS' },
  inp: { code: 'VITALS_INP', max: 200, unit: 'ms', label: 'INP proxy' },
  fcp: { code: 'VITALS_FCP', max: 1800, unit: 'ms', label: 'FCP' },
  ttfb: { code: 'VITALS_TTFB', max: 800, unit: 'ms', label: 'TTFB' },
  tbt: { code: 'VITALS_TBT', max: 200, unit: 'ms', label: 'TBT' },
});
export const METRICS = Object.freeze(Object.keys(THRESHOLDS));

/** Image audit limits. */
export const IMAGE_RULES = Object.freeze({ oversizeAreaRatio: 4, oversizeMinWidth: 100, formatMinBytes: 100 * 1024 });

/**
 * In-page observers, injected before any page script runs. Results live in window.__saVitals.
 * CLS is the largest session window (gaps under 1 s, windows under 5 s), as web-vitals computes it.
 */
export const VITALS_INIT_SCRIPT = `(() => {
  if (window.__saVitals) return;
  const v = (window.__saVitals = { lcp: null, lcpSize: 0, lcpUrl: null, lcpEl: null, lcpTag: null, lcpLoading: null,
    cls: 0, shifts: [], fcp: null, longTasks: [], events: [], unsupported: [] });
  const path = (el) => { try { return window.__siteAudit && window.__siteAudit.cssPath ? window.__siteAudit.cssPath(el) : (el && el.localName) || null; } catch (e) { return null; } };
  const observe = (type, cb, extra) => {
    try { new PerformanceObserver((list) => cb(list.getEntries())).observe(Object.assign({ type, buffered: true }, extra || {})); }
    catch (e) { v.unsupported.push(type); }
  };
  observe('largest-contentful-paint', (entries) => {
    for (const e of entries) {
      v.lcp = e.startTime; v.lcpSize = e.size; v.lcpUrl = e.url || null;
      v.lcpEl = e.element ? path(e.element) : null; v.lcpTag = e.element ? e.element.localName : null;
      v.lcpLoading = e.element && e.element.getAttribute ? e.element.getAttribute('loading') : null;
    }
  });
  let sw = 0, swFirst = 0, swLast = 0;
  observe('layout-shift', (entries) => {
    for (const e of entries) {
      if (e.hadRecentInput) continue;
      if (sw && e.startTime - swLast < 1000 && e.startTime - swFirst < 5000) sw += e.value;
      else { sw = e.value; swFirst = e.startTime; }
      swLast = e.startTime;
      if (sw > v.cls) v.cls = sw;
      if (v.shifts.length < 50) v.shifts.push({ t: Math.round(e.startTime), value: e.value,
        sources: (e.sources || []).slice(0, 3).map((s) => (s.node && s.node.nodeType === 1 ? path(s.node) : null)).filter(Boolean) });
    }
  });
  observe('paint', (entries) => { for (const e of entries) if (e.name === 'first-contentful-paint') v.fcp = e.startTime; });
  observe('longtask', (entries) => { for (const e of entries) if (v.longTasks.length < 2000) v.longTasks.push({ start: e.startTime, duration: e.duration }); });
  const onEvents = (entries) => { for (const e of entries) if (e.interactionId && v.events.length < 500) v.events.push({ name: e.name, id: e.interactionId, duration: e.duration, start: e.startTime }); };
  observe('event', onEvents, { durationThreshold: 16 });
  observe('first-input', onEvents);
})();`;

/**
 * Integer flag with a lower bound.
 * @param {string|undefined} value - Raw value.
 * @param {string} flag - Flag name.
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
const round = (n, d = 0) => (n === null || n === undefined || !Number.isFinite(n) ? null : Number(n.toFixed(d)));

/**
 * Median of the finite values, or null when there are none.
 * @param {Array<number|null>} values - Values.
 * @returns {number|null} Median (mean of the middle two for an even count).
 */
export function median(values) {
  const v = values.filter((x) => typeof x === 'number' && Number.isFinite(x)).sort((a, b) => a - b);
  if (!v.length) return null;
  const mid = Math.floor(v.length / 2);
  return v.length % 2 ? v[mid] : (v[mid - 1] + v[mid]) / 2;
}

/**
 * Total Blocking Time: long-task time over 50 ms, counted from FCP on (all tasks when FCP is unknown).
 * @param {Array<{start: number, duration: number}>} tasks - Long tasks.
 * @param {number|null} fcp - FCP in ms.
 * @returns {number} TBT in ms.
 */
export function totalBlockingTime(tasks, fcp) {
  let tbt = 0;
  for (const t of tasks ?? []) {
    const start = typeof fcp === 'number' ? Math.max(t.start, fcp) : t.start;
    const span = t.start + t.duration - start;
    if (span > 50) tbt += span - 50;
  }
  return tbt;
}

/**
 * INP proxy: the slowest interaction (an interaction's duration is its slowest event).
 * @param {Array<{id: number, duration: number}>} events - Event Timing entries with an interactionId.
 * @returns {{inp: number|null, interactions: number}} Worst duration and the interaction count.
 */
export function inpProxy(events) {
  const byId = new Map();
  for (const e of events ?? []) byId.set(e.id, Math.max(byId.get(e.id) ?? 0, e.duration));
  if (!byId.size) return { inp: null, interactions: 0 };
  return { inp: Math.max(...byId.values()), interactions: byId.size };
}

/**
 * Path of the project's Lighthouse binary, or null.
 * @param {string} [dir] - Project directory (default: the current directory).
 * @returns {string|null} Absolute path.
 */
export function findLighthouse(dir = process.cwd()) {
  const bin = path.join(dir, 'node_modules', '.bin', process.platform === 'win32' ? 'lighthouse.cmd' : 'lighthouse');
  try {
    fs.accessSync(bin, fs.constants.X_OK);
    return bin;
  } catch {
    return null;
  }
}

/**
 * Run a command and collect its output, with a hard timeout.
 * @param {string} cmd - Executable.
 * @param {string[]} args - Arguments.
 * @param {number} timeoutMs - Kill after this long.
 * @returns {Promise<{code: number|null, stdout: string, stderr: string, timedOut: boolean}>} Result.
 */
function runCommand(cmd, args, timeoutMs) {
  return new Promise((resolve) => {
    const child = spawn(cmd, args, { stdio: ['ignore', 'pipe', 'pipe'], env: process.env });
    let stdout = '';
    let stderr = '';
    let timedOut = false;
    child.stdout.on('data', (d) => {
      if (stdout.length < 1e6) stdout += d;
    });
    child.stderr.on('data', (d) => {
      if (stderr.length < 1e6) stderr += d;
    });
    const timer = setTimeout(() => {
      timedOut = true;
      child.kill('SIGKILL');
    }, timeoutMs);
    child.on('error', (error) => {
      clearTimeout(timer);
      resolve({ code: null, stdout, stderr: `${stderr}${error.message}`, timedOut });
    });
    child.on('close', (code) => {
      clearTimeout(timer);
      resolve({ code, stdout, stderr, timedOut });
    });
  });
}

/**
 * Metrics from a Lighthouse result (LHR). INP is not part of a navigation run.
 * @param {object} lhr - Parsed Lighthouse JSON.
 * @returns {{metrics: object, lcpElement: string|null, error: string|null, version: string|null}} Extracted values.
 */
export function lighthouseMetrics(lhr) {
  const audits = lhr?.audits ?? {};
  const num = (id) => {
    const v = audits[id]?.numericValue;
    return typeof v === 'number' && Number.isFinite(v) ? v : null;
  };
  let lcpElement = null;
  const items = audits['largest-contentful-paint-element']?.details?.items ?? [];
  for (const it of items) {
    const node = it?.node ?? it?.items?.[0]?.node;
    if (node?.selector) {
      lcpElement = node.selector;
      break;
    }
  }
  return {
    metrics: {
      lcp: num('largest-contentful-paint'),
      cls: num('cumulative-layout-shift'),
      fcp: num('first-contentful-paint'),
      ttfb: num('server-response-time'),
      tbt: num('total-blocking-time'),
      inp: null,
    },
    lcpElement,
    error: lhr?.runtimeError?.message ?? lhr?.runtimeError?.code ?? null,
    version: lhr?.lighthouseVersion ?? null,
  };
}

/**
 * In-page image audit (serialised into the page). Reads every img at the top of the page without scrolling.
 * @param {{max: number}} cfg - Limits.
 * @returns {{images: object[], total: number, vh: number, dpr: number}} Facts.
 */
function imageAuditInPage(cfg) {
  const kit = window.__siteAudit;
  const images = [];
  const vh = window.innerHeight;
  for (const img of Array.from(document.images)) {
    if (images.length >= cfg.max) break;
    const src = img.currentSrc || img.src || '';
    if (!src || src.startsWith('data:')) continue;
    const r = img.getBoundingClientRect();
    const cs = getComputedStyle(img);
    const entry = performance.getEntriesByName(src)[0];
    images.push({
      selector: kit?.cssPath ? kit.cssPath(img) : img.localName,
      src,
      natural: { w: img.naturalWidth, h: img.naturalHeight },
      rendered: { w: Math.round(r.width * 10) / 10, h: Math.round(r.height * 10) / 10 },
      rect: { x: Math.round(r.left + window.scrollX), y: Math.round(r.top + window.scrollY), w: Math.round(r.width), h: Math.round(r.height) },
      top: Math.round(r.top + window.scrollY),
      visible: r.width > 0 && r.height > 0 && cs.display !== 'none' && cs.visibility !== 'hidden',
      loading: (img.getAttribute('loading') || '').toLowerCase() || null,
      widthAttr: img.hasAttribute('width'),
      heightAttr: img.hasAttribute('height'),
      aspectRatio: cs.aspectRatio,
      responsive: img.hasAttribute('srcset') || Boolean(img.closest('picture')?.querySelector('source')),
      complete: img.complete,
      bytes: entry ? entry.encodedBodySize || entry.transferSize || 0 : 0,
    });
  }
  return { images, total: document.images.length, vh, dpr: window.devicePixelRatio || 1 };
}

/**
 * Safe controls for the INP proxy (serialised into the page): visible, named, not links, not submit buttons.
 * @param {{max: number}} cfg - Limits.
 * @returns {Array<{selector: string, name: string}>} Candidates in document order.
 */
function interactionCandidatesInPage(cfg) {
  const kit = window.__siteAudit;
  const out = [];
  const nodes = document.querySelectorAll('button, [role="button"], summary, [aria-expanded], [role="tab"]');
  for (const el of Array.from(nodes)) {
    if (out.length >= cfg.max * 4) break;
    if (el.closest('a[href]') || el.matches('a[href]')) continue;
    if (el.disabled || el.getAttribute('aria-disabled') === 'true') continue;
    if (el.localName === 'button' && el.form && (el.getAttribute('type') || 'submit').toLowerCase() !== 'button') continue;
    if (el.localName === 'input') continue;
    const r = el.getBoundingClientRect();
    const cs = getComputedStyle(el);
    if (r.width < 4 || r.height < 4 || cs.visibility === 'hidden' || cs.display === 'none') continue;
    const name = (el.getAttribute('aria-label') || el.textContent || el.getAttribute('title') || '').replace(/\s+/g, ' ').trim().slice(0, 80);
    out.push({ selector: kit?.cssPath ? kit.cssPath(el) : el.localName, name });
  }
  return out;
}

/**
 * A neutral click target when no control is safe: a visible text block that is not interactive.
 * @returns {{x: number, y: number, selector: string}|null} Viewport point.
 */
function neutralPointInPage() {
  const kit = window.__siteAudit;
  const interactive = 'a, button, input, select, textarea, label, summary, [role], [onclick], [tabindex], [contenteditable]';
  for (const el of Array.from(document.querySelectorAll('h1, h2, p, li, main, body'))) {
    const r = el.getBoundingClientRect();
    if (r.width < 8 || r.height < 8 || r.top < 0 || r.top > window.innerHeight - 8) continue;
    const x = Math.round(r.left + Math.min(r.width / 2, 40));
    const y = Math.round(r.top + Math.min(r.height / 2, 10));
    const hit = document.elementFromPoint(x, y);
    if (!hit || hit.closest(interactive)) continue;
    return { x, y, selector: kit?.cssPath ? kit.cssPath(hit) : hit.localName };
  }
  return null;
}

/**
 * Apply the throttling profile to a page through CDP.
 * @param {import('playwright').BrowserContext} context - Context.
 * @param {import('playwright').Page} page - Page.
 * @returns {Promise<import('playwright').CDPSession>} Session (kept open for the run).
 */
async function throttle(context, page) {
  const cdp = await context.newCDPSession(page);
  await cdp.send('Network.enable');
  await cdp.send('Network.clearBrowserCache').catch(() => {});
  await cdp.send('Network.emulateNetworkConditions', {
    offline: false,
    latency: THROTTLING.network.latencyMs,
    downloadThroughput: (THROTTLING.network.downloadKbps * 1024) / 8,
    uploadThroughput: (THROTTLING.network.uploadKbps * 1024) / 8,
  });
  await cdp.send('Emulation.setCPUThrottlingRate', { rate: THROTTLING.cpu });
  return cdp;
}

/**
 * One measured load of a page in a context that already carries the write blocker and VITALS_INIT_SCRIPT.
 * @param {import('playwright').BrowserContext} context - Guarded context.
 * @param {string} url - Page URL.
 * @param {{throttled: boolean, interactions: number, audit: boolean, origin: string}} cfg - Run settings.
 * @returns {Promise<object>} Run record: {status, metrics, lcpElement, shifts, interactions, images?, failedRequests, error}.
 */
async function measureRun(context, url, cfg) {
  const run = { status: null, metrics: Object.fromEntries(METRICS.map((m) => [m, null])), lcpElement: null, lcpUrl: null, shifts: [], interacted: [], failedRequests: [], blocked: 0, unsupported: [], error: null };
  const page = await context.newPage();
  const imageTypes = new Map();
  const failed = new Map();
  page.on('response', (res) => {
    const req = res.request();
    if (req.resourceType() === 'image') imageTypes.set(res.url(), { type: res.headers()['content-type'] ?? null, length: Number(res.headers()['content-length']) || 0 });
    if (res.status() >= 400 && !(req.isNavigationRequest() && req.frame() === page.mainFrame()))
      failed.set(res.url(), { url: res.url().slice(0, 500), method: req.method(), type: req.resourceType(), status: res.status(), error: null });
  });
  page.on('requestfailed', (req) => {
    const text = req.failure()?.errorText ?? 'failed';
    if (/ERR_BLOCKED_BY_CLIENT/i.test(text)) {
      run.blocked += 1;
      return;
    }
    if (req.isNavigationRequest() && req.frame() === page.mainFrame()) return;
    if (/ERR_ABORTED/i.test(text) && ['media', 'image', 'font'].includes(req.resourceType())) return;
    failed.set(req.url(), { url: req.url().slice(0, 500), method: req.method(), type: req.resourceType(), status: null, error: text });
  });
  let cdp = null;
  try {
    if (cfg.throttled) cdp = await throttle(context, page);
    const { response } = await gotoWithRetry(page, url, { waitUntil: 'load', timeout: 90000, retries: 1 });
    run.status = response?.status() ?? null;
    if (run.status !== null && run.status >= 400) {
      run.error = `HTTP ${run.status}`;
      return run;
    }
    await page.waitForLoadState('networkidle', { timeout: 15000 }).catch(() => {});
    await sleep(1500);
    const snap = await page.evaluate(() => {
      const v = window.__saVitals ?? {};
      const nav = performance.getEntriesByType('navigation')[0];
      return {
        lcp: v.lcp ?? null,
        cls: v.cls ?? 0,
        fcp: v.fcp ?? null,
        ttfb: nav ? nav.responseStart : null,
        longTasks: v.longTasks ?? [],
        lcpEl: v.lcpEl ?? null,
        lcpUrl: v.lcpUrl ?? null,
        lcpTag: v.lcpTag ?? null,
        lcpLoading: v.lcpLoading ?? null,
        shifts: v.shifts ?? [],
        unsupported: v.unsupported ?? [],
      };
    });
    Object.assign(run.metrics, {
      lcp: round(snap.lcp, 0),
      cls: round(snap.cls, 4),
      fcp: round(snap.fcp, 0),
      ttfb: round(snap.ttfb, 0),
      tbt: round(totalBlockingTime(snap.longTasks, snap.fcp), 0),
    });
    run.lcpElement = snap.lcpEl;
    run.lcpUrl = snap.lcpUrl;
    run.lcpTag = snap.lcpTag;
    run.lcpLoading = snap.lcpLoading;
    run.shifts = snap.shifts.slice(0, 20);
    run.unsupported = snap.unsupported;
    run.longTasks = snap.longTasks.length;

    if (cfg.audit) {
      const audit = await page.evaluate(imageAuditInPage, { max: MAX_IMAGES });
      for (const img of audit.images) {
        const t = imageTypes.get(img.src);
        img.contentType = t?.type ?? null;
        if (!img.bytes && t?.length) img.bytes = t.length;
      }
      run.images = audit;
    }

    if (cfg.interactions > 0) {
      // While interacting, main-frame navigations are cancelled; every other request falls through to the
      // context's write blocker.
      await page.route('**/*', (route) => {
        const req = route.request();
        if (req.isNavigationRequest() && req.frame() === page.mainFrame()) return route.abort('aborted');
        return route.fallback();
      });
      const candidates = await page.evaluate(interactionCandidatesInPage, { max: cfg.interactions });
      const chosen = [];
      for (const c of candidates) {
        if (chosen.length >= cfg.interactions) break;
        const verdict = clickVerdict(c.name);
        if (!verdict.press) continue;
        chosen.push(c);
      }
      for (const c of chosen) {
        try {
          await page.locator(c.selector).first().click({ timeout: 5000, noWaitAfter: true });
          run.interacted.push({ selector: c.selector, name: c.name });
          await sleep(400);
        } catch (err) {
          run.interacted.push({ selector: c.selector, name: c.name, error: errText(err) });
        }
      }
      if (!run.interacted.some((i) => !i.error)) {
        const point = await page.evaluate(neutralPointInPage);
        if (point) {
          await page.mouse.click(point.x, point.y);
          run.interacted.push({ selector: point.selector, name: '(neutral click)' });
        }
      }
      await sleep(1000);
      const events = await page.evaluate(() => window.__saVitals?.events ?? []);
      const { inp, interactions } = inpProxy(events);
      run.metrics.inp = round(inp, 0);
      run.interactions = interactions;
    }
  } catch (err) {
    run.error = errText(err);
  } finally {
    run.failedRequests = [...failed.values()].slice(0, 100);
    if (cdp) await cdp.detach().catch(() => {});
    await page.close().catch(() => {});
  }
  return run;
}

/**
 * Launch a persistent Chromium context with a DevTools port for Lighthouse, guarded by the write blocker.
 * Lighthouse opens its own tab through the DevTools port; tabs created that way belong to this context, so the
 * context's routes (write blocker, analytics blocklist, rate limit) apply to them.
 * @param {{width: number, stubWrites: boolean, allowThirdParty: boolean, limiter: object, origin: string}} opts - Policy.
 * @returns {Promise<{context: import('playwright').BrowserContext, events: object, port: number, dir: string}>} Handle.
 * @throws {ToolMissingError} When Chromium cannot be launched.
 */
async function launchLighthouseChrome(opts) {
  const { chromium } = loadPlaywright();
  const executablePath = process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE?.trim() || undefined;
  if (executablePath && !fs.existsSync(executablePath))
    throw new ToolMissingError(`PLAYWRIGHT_CHROMIUM_EXECUTABLE points at a missing file: ${executablePath}`);
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'site-audit-lh-'));
  let context;
  try {
    context = await chromium.launchPersistentContext(dir, {
      headless: true,
      executablePath,
      args: ['--disable-dev-shm-usage', '--remote-debugging-port=0'],
      ...viewportProfile(opts.width, 'light'),
      serviceWorkers: 'block',
      acceptDownloads: false,
    });
  } catch (error) {
    fs.rmSync(dir, { recursive: true, force: true });
    throw new ToolMissingError(`Chromium could not be launched for Lighthouse: ${errText(error)}`);
  }
  await context.addInitScript({ content: PAGE_KIT_SCRIPT });
  await context.addInitScript({ content: VITALS_INIT_SCRIPT });
  const events = await installWriteBlocker(context, opts);
  let port = null;
  for (let i = 0; i < 100 && !port; i += 1) {
    try {
      port = Number(fs.readFileSync(path.join(dir, 'DevToolsActivePort'), 'utf8').split('\n')[0]) || null;
    } catch {
      await sleep(100);
    }
  }
  if (!port) {
    await context.close().catch(() => {});
    fs.rmSync(dir, { recursive: true, force: true });
    throw new ToolMissingError('Chromium did not report a DevTools port for Lighthouse');
  }
  return { context, events, port, dir };
}

/**
 * One Lighthouse run against the guarded Chromium.
 * @param {string} bin - Lighthouse binary.
 * @param {string} url - Page URL.
 * @param {number} port - DevTools port.
 * @param {boolean} throttled - Simulated throttling (Lighthouse default) or none.
 * @returns {Promise<{metrics: object, lcpElement: string|null, error: string|null, version: string|null}>} Run.
 */
async function lighthouseRun(bin, url, port, throttled) {
  const file = path.join(os.tmpdir(), `site-audit-lhr-${process.pid}-${Date.now()}-${Math.random().toString(36).slice(2)}.json`);
  const args = [
    url,
    `--port=${port}`,
    '--output=json',
    `--output-path=${file}`,
    '--quiet',
    '--only-categories=performance',
    '--form-factor=mobile',
    `--throttling-method=${throttled ? 'simulate' : 'provided'}`,
    '--max-wait-for-load=45000',
  ];
  try {
    const res = await runCommand(bin, args, LIGHTHOUSE_TIMEOUT_MS);
    if (res.timedOut) return { metrics: null, lcpElement: null, error: `lighthouse timed out after ${LIGHTHOUSE_TIMEOUT_MS / 1000} s`, version: null };
    let lhr = null;
    try {
      lhr = JSON.parse(fs.readFileSync(file, 'utf8'));
    } catch {
      lhr = null;
    }
    if (!lhr) return { metrics: null, lcpElement: null, error: `lighthouse exited ${res.code}: ${(res.stderr || res.stdout).trim().split('\n').pop()?.slice(0, 200) ?? ''}`, version: null };
    const out = lighthouseMetrics(lhr);
    if (out.error) return { ...out, metrics: null };
    return out;
  } finally {
    fs.rmSync(file, { force: true });
  }
}

/**
 * Image findings from an audit snapshot.
 * @param {{images: object[], vh: number, dpr: number}} audit - imageAuditInPage result.
 * @param {{lcpUrl: string|null, lcpLoading: string|null, lcpTag: string|null}} lcp - LCP facts of the same run.
 * @returns {Array<{code: string, selector: string, detail: string, rect: object|null}>} Issues.
 */
export function imageIssues(audit, lcp = {}) {
  const issues = [];
  if (!audit) return issues;
  const dpr = audit.dpr || 1;
  for (const img of audit.images ?? []) {
    if (!img.visible) continue;
    const svg = /image\/svg/i.test(img.contentType ?? '') || /\.svg(?:[?#]|$)/i.test(img.src);
    const name = img.src.replace(/^https?:\/\/[^/]+/i, '').slice(0, 120);
    if (!svg && img.natural.w >= IMAGE_RULES.oversizeMinWidth && img.rendered.w >= 1 && img.rendered.h >= 1) {
      const ratio = (img.natural.w * img.natural.h) / (img.rendered.w * img.rendered.h * dpr * dpr);
      if (ratio > IMAGE_RULES.oversizeAreaRatio)
        issues.push({
          code: 'IMG_OVERSIZE',
          selector: img.selector,
          rect: img.rect,
          detail: `${name} is ${img.natural.w}x${img.natural.h} px, rendered at ${Math.round(img.rendered.w)}x${Math.round(img.rendered.h)} px (${Math.sqrt(ratio).toFixed(1)}x per side at DPR ${dpr})${img.responsive ? '' : ', no srcset'}`,
        });
    }
    const type = (img.contentType ?? '').toLowerCase();
    const legacy = /image\/(?:jpeg|jpg|png|gif|bmp)/.test(type) || (!type && /\.(?:jpe?g|png|gif|bmp)(?:[?#]|$)/i.test(img.src));
    if (!svg && legacy && img.bytes >= IMAGE_RULES.formatMinBytes)
      issues.push({ code: 'IMG_FORMAT', selector: img.selector, rect: img.rect, detail: `${name} is ${Math.round(img.bytes / 1024)} KB of ${type || 'legacy raster'}; WebP or AVIF would be smaller` });
    const isLcp = lcp.lcpUrl && lcp.lcpUrl === img.src;
    if (isLcp && img.loading === 'lazy')
      issues.push({ code: 'IMG_LAZY', selector: img.selector, rect: img.rect, detail: `${name} is the LCP image and has loading=lazy` });
    else if (!isLcp && img.top >= audit.vh && img.loading !== 'lazy')
      issues.push({ code: 'IMG_LAZY', selector: img.selector, rect: img.rect, detail: `${name} starts ${img.top - audit.vh} px below the fold without loading=lazy` });
    if ((!img.widthAttr || !img.heightAttr) && String(img.aspectRatio ?? 'auto').trim() === 'auto')
      issues.push({ code: 'IMG_DIMENSIONS', selector: img.selector, rect: img.rect, detail: `${name} has no width and height attributes and no aspect-ratio` });
  }
  return issues;
}

/**
 * Build a probe row (CONTRACT.md shape, source "vitals").
 * @param {string} code - Registry code.
 * @param {string} url - Page URL.
 * @param {string} detail - Detail.
 * @param {{selector?: string|null, rect?: object|null, width: number}} extra - Selector, rect, viewport.
 * @returns {object} Row.
 */
function probeRow(code, url, detail, extra) {
  const info = probeInfo(code);
  return {
    id: findingId(code, url, detail),
    code,
    severity: info.severity,
    class: info.class,
    url,
    viewport: extra.width,
    scheme: 'light',
    selector: extra.selector ?? null,
    detail,
    rect: extra.rect ?? null,
    evidence: ['state/vitals.json'],
    source: SUB,
    at: new Date().toISOString(),
  };
}

/**
 * Turn a measured page into issues: thresholds on the medians, image findings and failed requests.
 * @param {object} rec - Page record (median, runs, images, failedRequests).
 * @param {{engine: string, runs: number}} meta - Engine and run count for the detail text.
 * @returns {Array<{code: string, detail: string, selector?: string|null, rect?: object|null}>} Issues.
 */
export function pageIssues(rec, meta) {
  const issues = [];
  const n = rec.runs.filter((r) => !r.error).length;
  for (const m of METRICS) {
    const t = THRESHOLDS[m];
    const v = rec.median?.[m];
    if (v === null || v === undefined || v <= t.max) continue;
    const shown = t.unit ? `${Math.round(v)} ${t.unit}` : v.toFixed(3);
    const limit = t.unit ? `${t.max} ${t.unit}` : String(t.max);
    let detail = `${t.label} ${shown} > ${limit} (median of ${n} run${n === 1 ? '' : 's'}, ${rec.engine})`;
    if (m === 'lcp' && rec.lcpElement) detail += `; LCP element ${rec.lcpElement}`;
    if (m === 'cls') {
      const src = [...new Set(rec.runs.flatMap((r) => (r.shifts ?? []).flatMap((s) => s.sources ?? [])))].slice(0, 3);
      if (src.length) detail += `; shifted ${src.join(', ')}`;
    }
    issues.push({ code: t.code, detail, selector: m === 'lcp' ? rec.lcpElement : null });
  }
  for (const i of imageIssues(rec.images, rec.lcp)) issues.push(i);
  for (const f of rec.failedRequests ?? [])
    issues.push({ code: 'REQUEST_FAILED', detail: `${f.method} ${f.url} (${f.type}) ${f.status ? `HTTP ${f.status}` : f.error}`, selector: null });
  return issues;
}

/**
 * Entry point.
 * @param {string[]} argv - Arguments after the subcommand.
 * @returns {Promise<number>} Exit code.
 */
export async function main(argv) {
  const opts = parseCli(argv, { options: OPTIONS });
  const runs = intFlag(opts.runs, '--runs', DEFAULT_RUNS, 1);
  const width = intFlag(opts.width, '--width', DEFAULT_WIDTH, 200);
  const interactions = intFlag(opts.interactions, '--interactions', DEFAULT_INTERACTIONS, 0);
  const maxRows = intFlag(opts.maxRows, '--max-rows', DEFAULT_MAX_ROWS, 1);
  const engineFlag = opts.engine ?? 'auto';
  if (!['auto', 'lighthouse', 'cdp'].includes(engineFlag)) throw new UsageError(`--engine must be auto, lighthouse or cdp: ${engineFlag}`);
  const throttled = !opts.noThrottle;
  if (!opts.out) throw new UsageError('--url or --out is required');
  const paths = prepareOut(opts.out);
  let target = opts.url;
  if (!target) {
    target = normalizeUrl(readJson(paths.run, {})?.url ?? '');
    if (!target) throw new UsageError('--url is required (state/run.json has no url)');
  }
  const origin = new URL(target).origin;

  const lhBin = engineFlag === 'cdp' ? null : findLighthouse();
  if (engineFlag === 'lighthouse' && !lhBin)
    throw new ToolMissingError(`--engine lighthouse: no executable node_modules/.bin/lighthouse under ${process.cwd()}`);
  const engine = lhBin ? 'lighthouse' : 'cdp';
  const engineReason =
    engineFlag === 'cdp' ? '--engine cdp' : lhBin ? `found ${lhBin}` : 'node_modules/.bin/lighthouse not found in the current directory; built-in CDP engine used';
  let lhVersion = null;
  if (lhBin) {
    const v = await runCommand(lhBin, ['--version'], 20000);
    lhVersion = v.code === 0 ? v.stdout.trim().split('\n')[0].slice(0, 40) || null : null;
  }

  let selection;
  let source;
  if (opts.pages !== undefined) {
    selection = { urls: parsePageList(opts.pages, origin), gaps: [] };
    source = 'pages-flag';
  } else {
    const fromState = pagesFromState(readJson(paths.pages, null), origin);
    source = fromState.urls.length ? 'pages.json' : 'url';
    selection = fromState.urls.length ? fromState : { urls: [target], gaps: fromState.gaps.map((g) => ({ ...g, reason: g.reason.replace(/^seo/, 'vitals') })) };
  }
  if (source === 'pages.json') for (const g of selection.gaps) g.reason = g.reason.replace(/^seo/, 'vitals');
  const gaps = [...selection.gaps];
  for (const url of selection.urls.splice(opts.maxPages)) gaps.push({ item: url, reason: `vitals not measured: max-pages cap reached (${opts.maxPages})` });

  const profile = viewportProfile(width, 'light');
  const signature = { engine, runs, width, throttled, interactions };
  const checkpoint = path.join(paths.state, CHECKPOINT);
  if (!opts.resume) fs.rmSync(checkpoint, { force: true });
  const prior = opts.resume ? readJson(paths.vitals, null) : null;
  const startedAt = prior?.startedAt ?? new Date().toISOString();
  const same = (r) => r?.url && !r.error && JSON.stringify(r.signature) === JSON.stringify(signature);
  const records = opts.resume ? readJsonl(checkpoint).filter(same) : [];
  if (opts.resume) writeJsonlAtomic(checkpoint, records);
  const done = new Set(records.map((r) => r.url));

  const meta = {
    tool: SUB,
    url: target,
    origin,
    source,
    engine,
    engineReason,
    lighthouse: lhBin ? { path: lhBin, version: lhVersion, throttling: throttled ? 'simulate' : 'provided' } : null,
    runs,
    profile: { width: profile.viewport.width, height: profile.viewport.height, isMobile: profile.isMobile, hasTouch: profile.hasTouch, scheme: 'light' },
    throttling: throttled ? THROTTLING : null,
    thresholds: Object.fromEntries(METRICS.map((m) => [m, THRESHOLDS[m].max])),
    interactions,
    startedAt,
  };
  const save = (extra = {}) =>
    writeJsonAtomic(paths.vitals, {
      ...meta,
      updatedAt: new Date().toISOString(),
      pages: records.map(({ signature: _s, gaps: _g, ...rest }) => rest),
      gaps: [...gaps, ...records.flatMap((r) => r.gaps ?? [])],
      counts: {},
      ...extra,
    });

  const limiter = createRateLimiter(opts.rate);
  const guard = { stubWrites: opts.stubWrites, allowThirdParty: opts.allowThirdParty, limiter, origin };
  const queue = selection.urls.filter((u) => !done.has(u));
  let attempted = 0;
  if (queue.length) {
    let browser = null;
    let lh = null;
    try {
      if (engine === 'lighthouse') lh = await launchLighthouseChrome({ width, ...guard });
      else browser = await launchBrowser();
      for (const url of queue) {
        attempted += 1;
        const rec = { url, engine, signature, status: null, runs: [], median: null, inpSource: null, lcpElement: null, lcp: {}, images: null, failedRequests: [], gaps: [], error: null, at: null };
        const verdict = urlVerdict(url, { origin });
        if (!verdict.visit) {
          rec.error = `skipped:${verdict.reason}`;
          rec.gaps.push({ item: url, reason: `vitals not measured: ${verdict.reason}` });
        } else if (engine === 'cdp') {
          for (let i = 0; i < runs; i += 1) {
            const ctx = await newContext(browser, { width, scheme: 'light', ...guard });
            try {
              await ctx.context.addInitScript({ content: VITALS_INIT_SCRIPT });
              const run = await measureRun(ctx.context, url, { throttled, interactions, audit: i === 0, origin });
              rec.runs.push({ run: i + 1, engine: 'cdp', ...run });
              if (run.status !== null) rec.status = run.status;
              if (run.status !== null && run.status >= 400) break;
            } finally {
              flushRunEvents(paths.out, ctx.events, SUB);
              await ctx.context.close().catch(() => {});
            }
          }
          rec.inpSource = 'cdp';
        } else {
          for (let i = 0; i < runs; i += 1) {
            await limiter.take();
            const r = await lighthouseRun(lhBin, url, lh.port, throttled);
            rec.runs.push({ run: i + 1, engine: 'lighthouse', status: null, metrics: r.metrics ?? Object.fromEntries(METRICS.map((m) => [m, null])), lcpElement: r.lcpElement, error: r.error });
            if (r.version && !meta.lighthouse.version) meta.lighthouse.version = r.version;
          }
          // One guarded CDP pass in the same browser: status, image audit, failed requests and the INP proxy,
          // which a Lighthouse navigation run does not measure.
          const pass = await measureRun(lh.context, url, { throttled, interactions, audit: true, origin });
          flushRunEvents(paths.out, lh.events, SUB);
          rec.status = pass.status;
          rec.auditPass = { engine: 'cdp', metrics: pass.metrics, interacted: pass.interacted, error: pass.error };
          if (rec.runs.every((r) => r.error) && !pass.error) {
            rec.engine = 'cdp';
            rec.runs.push({ run: rec.runs.length + 1, engine: 'cdp', ...pass });
            rec.gaps.push({ item: url, reason: `lighthouse failed on every run (${rec.runs[0].error}); measured with the CDP engine instead` });
          }
          for (const r of rec.runs) if (r.engine === 'lighthouse' && r.metrics) r.metrics.inp = pass.metrics.inp;
          rec.inpSource = 'cdp-audit-pass';
          rec.images = pass.images ?? null;
          rec.failedRequests = pass.failedRequests;
          rec.lcp = { lcpUrl: pass.lcpUrl, lcpLoading: pass.lcpLoading, lcpTag: pass.lcpTag };
          if (pass.status !== null && pass.status >= 400) rec.error = `HTTP ${pass.status}`;
        }

        const ok = rec.runs.filter((r) => !r.error);
        if (rec.engine === 'cdp' && engine === 'cdp') {
          const first = rec.runs[0];
          rec.images = first?.images ?? null;
          rec.lcp = { lcpUrl: first?.lcpUrl ?? null, lcpLoading: first?.lcpLoading ?? null, lcpTag: first?.lcpTag ?? null };
          const failedByUrl = new Map();
          for (const r of rec.runs) for (const f of r.failedRequests ?? []) failedByUrl.set(f.url, f);
          rec.failedRequests = [...failedByUrl.values()];
          for (const r of rec.runs) delete r.images;
        }
        if (!rec.error && verdict.visit) {
          if (rec.status !== null && rec.status >= 400) rec.error = `HTTP ${rec.status}`;
          else if (!ok.length) rec.error = rec.runs.map((r) => r.error).filter(Boolean)[0] ?? 'no run completed';
        }
        if (rec.error && verdict.visit) rec.gaps.push({ item: url, reason: `vitals not measured: ${rec.error}` });
        else if (ok.length < rec.runs.length)
          rec.gaps.push({ item: url, reason: `${rec.runs.length - ok.length} of ${rec.runs.length} run(s) failed; median of ${ok.length}` });
        if (!rec.error) {
          rec.median = Object.fromEntries(METRICS.map((m) => [m, median(ok.map((r) => r.metrics?.[m]))]));
          for (const m of METRICS) rec.median[m] = round(rec.median[m], m === 'cls' ? 4 : 0);
          rec.lcpElement = ok.map((r) => r.lcpElement).find(Boolean) ?? null;
          if (rec.median.inp === null)
            rec.gaps.push({ item: `${url} INP`, reason: interactions === 0 ? 'INP proxy not measured: --interactions 0' : 'INP proxy not measured: no interaction produced an Event Timing entry' });
          const unsupported = [...new Set(ok.flatMap((r) => r.unsupported ?? []))];
          if (unsupported.length) rec.gaps.push({ item: `${url} observers`, reason: `PerformanceObserver types unsupported: ${unsupported.join(', ')}` });
          if (rec.images && rec.images.total > rec.images.images.length)
            rec.gaps.push({ item: `${url} images`, reason: `image audit read ${rec.images.images.length} of ${rec.images.total} images` });
        }
        rec.codes = rec.error ? [] : [...new Set(pageIssues(rec, { engine: rec.engine, runs }).map((i) => i.code))];
        rec.at = new Date().toISOString();
        records.push(rec);
        appendJsonl(checkpoint, [rec]);
        save();
      }
    } finally {
      if (lh) {
        flushRunEvents(paths.out, lh.events, SUB);
        await lh.context.close().catch(() => {});
        fs.rmSync(lh.dir, { recursive: true, force: true });
      }
      if (browser) await browser.close().catch(() => {});
    }
  }

  const perCode = new Map();
  const probeRows = [];
  const seen = new Set();
  for (const rec of records) {
    if (rec.error) continue;
    for (const i of pageIssues(rec, { engine: rec.engine, runs })) {
      const row = probeRow(i.code, rec.url, i.detail, { selector: i.selector, rect: i.rect, width });
      if (seen.has(row.id)) continue;
      seen.add(row.id);
      const n = (perCode.get(i.code) ?? 0) + 1;
      perCode.set(i.code, n);
      if (n <= maxRows) probeRows.push(row);
    }
  }
  for (const [code, n] of perCode) if (n > maxRows) gaps.push({ item: code, reason: `--max-rows ${maxRows} reached: ${n - maxRows} more ${code} row(s) not written` });
  const existing = readJsonl(paths.probes).filter((r) => r?.source !== SUB);
  writeJsonlAtomic(paths.probes, [...existing, ...probeRows]);
  const counts = {};
  for (const r of probeRows) counts[r.code] = (counts[r.code] ?? 0) + 1;
  save({ counts, rows: probeRows.length });
  const measured = records.filter((r) => !r.error);
  process.stdout.write(
    `${JSON.stringify({ engine, pages: measured.length, attempted, runs, rows: probeRows.length, counts, medians: Object.fromEntries(measured.map((r) => [r.url, r.median])), gaps: readJson(paths.vitals, {}).gaps?.length ?? 0, out: paths.vitals })}\n`
  );
  if (!measured.length) throw new GateError('no page could be measured');
  return 0;
}

runCli(import.meta.url, main, USAGE);
