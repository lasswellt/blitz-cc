/**
 * site-audit capture: full-page screenshots per page x viewport x colour scheme.
 *
 * Pages come from state/pages.json (crawl output). Without it, the --url page is captured, plus up to --pages N - 1
 * same-origin links found on it (navigation links first), which is how competitor sites are sampled.
 * Every page is captured at each --viewports width in light; dark captures are taken only where dark support is
 * detected: a prefers-color-scheme dark rule (stylesheets, @import, media attributes), a change in computed colours
 * when dark is emulated, or a theme toggle that changes them when pressed (pressed inside the write-blocked context,
 * never when its name is unnamed or destructive). A page without dark support gets a gap and a DARK_UNSUPPORTED row.
 *
 * Writes screenshots/full/<slug>/<width>-<scheme>.png and screenshots/index.json (checkpointed after every page),
 * appends CAPTURE_SHORT and DARK_UNSUPPORTED rows to state/probes.jsonl, merges blocked writes into state/run.json.
 *
 * Exit: 0 ok · 2 usage or refused --out · 3 Playwright or Chromium missing · 4 no page could be loaded.
 */
import fs from 'node:fs';
import path from 'node:path';
import { createHash } from 'node:crypto';
import {
  GateError,
  SCHEMES,
  UsageError,
  VIEWPORT_WIDTHS,
  appendJsonl,
  clickVerdict,
  color,
  createRateLimiter,
  findingId,
  flushRunEvents,
  fullPageShot,
  gotoWithRetry,
  guardedPress,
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
} from './lib.mjs';

export const USAGE = `Usage: site-audit.sh capture [--url <url>] [--out <dir>] [--viewports 1920,1440,768,390,375] [--schemes light,dark]
                       [--pages N] [--concurrency N] [--rate <req/s>] [--stub-writes] [--allow-third-party]
                       [--max-pages N] [--resume]
  Pages come from state/pages.json; without it, --url plus up to --pages N - 1 same-origin links found on it.
  --url defaults to the url in state/run.json. --pages N caps the page count (use 3 for competitor samples).
  Dark shots are taken only where dark support is detected; other pages get a gap and a DARK_UNSUPPORTED row.
  --resume keeps shots already listed in screenshots/index.json whose files exist.`;

const OPTIONS = {
  viewports: { type: 'string' },
  schemes: { type: 'string' },
  pages: { type: 'string' },
  concurrency: { type: 'string' },
};

/** Directory under screenshots/ that holds the full-page shots (sweep owns screenshots/crops). */
export const FULL_DIR = 'full';
export const DEFAULT_CONCURRENCY = 2;
const DARK_UNSUPPORTED_REASON =
  'no dark-scheme support detected (no prefers-color-scheme rule, no colour change under dark emulation, no working theme toggle)';

/**
 * Parse --viewports: comma-separated widths, de-duplicated in the given order.
 * @param {string|undefined} value - Flag value.
 * @returns {number[]} Widths (default VIEWPORT_WIDTHS).
 * @throws {UsageError} For a non-integer or a width below 200.
 */
export function parseViewports(value) {
  if (value === undefined) return [...VIEWPORT_WIDTHS];
  const out = [];
  for (const part of String(value).split(',')) {
    const s = part.trim();
    if (!s) continue;
    const w = Number(s);
    if (!Number.isInteger(w) || w < 200 || w > 4000) throw new UsageError(`--viewports: invalid width '${s}' (200 to 4000)`);
    if (!out.includes(w)) out.push(w);
  }
  if (!out.length) throw new UsageError('--viewports must list at least one width');
  return out;
}

/**
 * Parse --schemes: comma-separated subset of light,dark.
 * @param {string|undefined} value - Flag value.
 * @returns {string[]} Schemes (default both).
 * @throws {UsageError} For an unknown scheme or an empty list.
 */
export function parseSchemes(value) {
  if (value === undefined) return [...SCHEMES];
  const out = [];
  for (const part of String(value).split(',')) {
    const s = part.trim().toLowerCase();
    if (!s) continue;
    if (!SCHEMES.includes(s)) throw new UsageError(`--schemes: unknown scheme '${s}' (expected light or dark)`);
    if (!out.includes(s)) out.push(s);
  }
  if (!out.length) throw new UsageError('--schemes must list light, dark or both');
  return out;
}

/**
 * Parse a positive integer flag.
 * @param {string|undefined} value - Flag value.
 * @param {string} flag - Flag name for the error.
 * @param {number|null} fallback - Value when the flag is absent.
 * @returns {number|null} Parsed integer.
 * @throws {UsageError} When not an integer >= 1.
 */
function positiveInt(value, flag, fallback) {
  if (value === undefined) return fallback;
  const n = Number(value);
  if (!Number.isInteger(n) || n < 1) throw new UsageError(`${flag} must be an integer >= 1: ${value}`);
  return n;
}

/**
 * File-system slug for a page URL: path and query, lowercased, non-alphanumerics folded to '-'. A slug already taken
 * by another URL gets a short hash suffix, so two URLs never share a directory.
 * @param {string} url - Normalised page URL.
 * @param {Map<string, string>} taken - slug -> url already assigned in this run.
 * @returns {string} Slug.
 */
export function slugFor(url, taken = new Map()) {
  let u;
  try {
    u = new URL(url);
  } catch {
    u = null;
  }
  const raw = u ? `${u.pathname}${u.search}` : String(url);
  let slug =
    raw
      .toLowerCase()
      .replace(/^\/+|\/+$/g, '')
      .replace(/[^a-z0-9]+/g, '-')
      .replace(/^-+|-+$/g, '')
      .slice(0, 80)
      .replace(/-+$/g, '') || 'home';
  const owner = taken.get(slug);
  if (owner !== undefined && owner !== url)
    slug = `${slug}-${createHash('sha1').update(url).digest('hex').slice(0, 8)}`;
  taken.set(slug, url);
  return slug;
}

/**
 * Choose the pages to capture from pages.json rows. Pages answering >= 400, redirects to another URL and off-origin
 * rows become gaps; the remainder is capped at min(--pages, --max-pages) with a gap per page left out.
 * @param {{pages?: object[]}|null} pagesState - state/pages.json content.
 * @param {{origin: string|null, cap: number, capReason: string}} opts - Origin filter and cap.
 * @returns {{urls: string[], gaps: {item: string, reason: string}[]}} Selection.
 */
export function selectPages(pagesState, opts) {
  const gaps = [];
  const seen = new Set();
  const rows = Array.isArray(pagesState?.pages) ? [...pagesState.pages] : [];
  rows.sort((a, b) => (a.depth ?? 0) - (b.depth ?? 0));
  const urls = [];
  for (const row of rows) {
    const url = normalizeUrl(row?.url ?? '');
    if (!url || seen.has(url)) continue;
    seen.add(url);
    if (opts.origin && new URL(url).origin !== opts.origin) {
      gaps.push({ item: url, reason: 'not captured: off-origin row in pages.json' });
      continue;
    }
    const status = Number(row.status);
    const target = row.redirectedTo ? normalizeUrl(row.redirectedTo) : null;
    if (target && target !== url) {
      gaps.push({ item: url, reason: `not captured: redirects to ${target}` });
      continue;
    }
    if (Number.isFinite(status) && status >= 400) {
      gaps.push({ item: url, reason: `not captured: HTTP ${status}` });
      continue;
    }
    urls.push(url);
  }
  for (const url of urls.splice(opts.cap)) gaps.push({ item: url, reason: `not captured: ${opts.capReason}` });
  return { urls, gaps };
}

/**
 * In-page detector, run after settle. Counts prefers-color-scheme dark conditions in readable stylesheets (rules,
 * @import, sheet media and <source media>), reads the colour-scheme declarations, looks for a named theme toggle,
 * computes a colour signature of the landmark and text elements and the effective page background, and lists
 * same-origin-candidate links (navigation links first).
 * @returns {object} Signals.
 */
function detectInPage() {
  const DARK = /prefers-color-scheme\s*:\s*dark/i;
  const out = {
    mediaRules: 0,
    mediaAttrs: 0,
    unreadableSheets: 0,
    metaColorScheme: null,
    rootColorScheme: '',
    toggle: null,
    signature: '',
    bg: [255, 255, 255],
    title: document.title || '',
    links: [],
  };
  const visit = (rules, depth) => {
    if (!rules || depth > 8) return;
    for (const r of rules) {
      const cond = (r.media && r.media.mediaText) || r.conditionText || '';
      if (DARK.test(cond)) out.mediaRules += 1;
      if (r.styleSheet) {
        try {
          visit(r.styleSheet.cssRules, depth + 1);
        } catch {
          out.unreadableSheets += 1;
        }
      }
      if (r.cssRules) visit(r.cssRules, depth + 1);
    }
  };
  for (const sheet of Array.from(document.styleSheets)) {
    if (sheet.media && DARK.test(sheet.media.mediaText)) out.mediaAttrs += 1;
    try {
      visit(sheet.cssRules, 0);
    } catch {
      out.unreadableSheets += 1;
    }
  }
  out.mediaAttrs += Array.from(document.querySelectorAll('source[media], link[media], style[media]')).filter(
    (el) => el.tagName === 'SOURCE' && DARK.test(el.getAttribute('media') || '')
  ).length;
  const meta = document.querySelector('meta[name="color-scheme" i]');
  out.metaColorScheme = meta ? (meta.getAttribute('content') || '').trim().slice(0, 60) : null;
  out.rootColorScheme = getComputedStyle(document.documentElement).colorScheme || '';

  const visible = (el) => {
    const r = el.getBoundingClientRect();
    if (r.width < 1 || r.height < 1) return false;
    const cs = getComputedStyle(el);
    return cs.visibility !== 'hidden' && cs.display !== 'none' && Number(cs.opacity) > 0;
  };
  const nameOf = (el) =>
    (
      el.getAttribute('aria-label') ||
      el.getAttribute('title') ||
      (el.innerText || '').trim() ||
      el.getAttribute('value') ||
      ''
    )
      .replace(/\s+/g, ' ')
      .trim()
      .slice(0, 80);
  const NAME_RE = /\b(?:dark|light|night)\b|\btheme\b|colou?r[\s-]?scheme|\bappearance\b/i;
  const HOOK_RE = /theme[-_]?(?:toggle|switch|switcher|picker|select)|dark[-_]?mode|mode[-_]?toggle|colou?r[-_]?scheme/i;
  for (const el of document.querySelectorAll(
    'button, [role="button"], [role="switch"], input[type="checkbox"], a[href^="#"], a[role]'
  )) {
    if (!visible(el)) continue;
    const name = nameOf(el);
    const hooks = `${el.id || ''} ${typeof el.className === 'string' ? el.className : ''} ${Array.from(el.attributes)
      .filter((a) => a.name.startsWith('data-'))
      .map((a) => `${a.name}=${a.value}`)
      .join(' ')}`;
    if ((name && name.length <= 40 && NAME_RE.test(name)) || HOOK_RE.test(hooks)) {
      out.toggle = { selector: window.__siteAudit ? window.__siteAudit.cssPath(el) : null, name };
      break;
    }
  }

  const kit = window.__siteAudit && window.__siteAudit.color;
  const parts = [out.rootColorScheme];
  const sigEls = [document.documentElement, document.body].concat(
    Array.from(
      document.querySelectorAll('main, header, footer, nav, section, article, aside, h1, h2, h3, p, a, button, li')
    )
      .filter(visible)
      .slice(0, 160)
  );
  for (const el of sigEls) {
    if (!el) continue;
    const cs = getComputedStyle(el);
    parts.push(`${cs.color}|${cs.backgroundColor}|${cs.backgroundImage.slice(0, 80)}|${cs.borderTopColor}`);
  }
  out.signature = parts.join(';');
  if (kit) {
    let bg = null;
    const layers = [document.body, document.documentElement].filter(Boolean).map((el) => kit.parseColor(getComputedStyle(el).backgroundColor));
    for (const layer of layers.reverse()) {
      if (!layer || layer[3] === 0) continue;
      bg = bg ? kit.over(layer, bg) : layer[3] >= 1 ? layer.slice(0, 3) : kit.over(layer, [255, 255, 255]);
    }
    if (!bg) {
      const darkCanvas = /dark/.test(out.rootColorScheme) && matchMedia('(prefers-color-scheme: dark)').matches;
      bg = darkCanvas ? [18, 18, 18] : [255, 255, 255];
    }
    out.bg = bg.slice(0, 3).map((v) => Math.round(v));
  }

  const seen = new Set();
  const nav = [];
  const rest = [];
  for (const a of document.querySelectorAll('a[href]')) {
    const href = a.getAttribute('href') || '';
    if (!href || href.startsWith('#') || seen.has(href)) continue;
    seen.add(href);
    (a.closest('nav, header, [role="navigation"]') ? nav : rest).push(a.href);
    if (seen.size >= 400) break;
  }
  out.links = nav.concat(rest);
  return out;
}

/**
 * Decide dark support from the light and dark detector results.
 * @param {object} light - Detector result under light emulation.
 * @param {object} dark - Detector result under dark emulation.
 * @returns {{supported: boolean, via: string[]}} via lists media-rule and/or emulation.
 */
export function darkVerdict(light, dark) {
  const via = [];
  if ((light?.mediaRules ?? 0) + (light?.mediaAttrs ?? 0) + (dark?.mediaRules ?? 0) + (dark?.mediaAttrs ?? 0) > 0)
    via.push('media-rule');
  if (light && dark && light.signature !== dark.signature) via.push('emulation');
  return { supported: via.length > 0, via };
}

/**
 * Whether a background is clearly darker than a reference (relative luminance at least 0.15 lower).
 * @param {number[]} bg - Current background [r, g, b].
 * @param {number[]} ref - Light-scheme background.
 * @returns {boolean} True when darker.
 */
export function isDarker(bg, ref) {
  return color.luminance(ref) - color.luminance(bg) >= 0.15;
}

/**
 * Run tasks with at most `limit` in flight.
 * @template T
 * @param {T[]} items - Work items.
 * @param {number} limit - Concurrency.
 * @param {(item: T) => Promise<void>} fn - Worker.
 * @returns {Promise<void>} Resolves when all are done.
 */
async function pool(items, limit, fn) {
  let next = 0;
  const workers = Array.from({ length: Math.max(1, Math.min(limit, items.length)) }, async () => {
    while (next < items.length) {
      const item = items[next];
      next += 1;
      await fn(item);
    }
  });
  await Promise.all(workers);
}

const errText = (err) => String(err?.message ?? err).split('\n')[0].slice(0, 200);

/**
 * Entry point.
 * @param {string[]} argv - Arguments after the subcommand.
 * @returns {Promise<number>} Exit code.
 */
export async function main(argv) {
  const opts = parseCli(argv, { options: OPTIONS });
  const viewports = parseViewports(opts.viewports);
  const schemes = parseSchemes(opts.schemes);
  const pagesCap = positiveInt(opts.pages, '--pages', null);
  const concurrency = positiveInt(opts.concurrency, '--concurrency', DEFAULT_CONCURRENCY);
  if (!opts.out) throw new UsageError('--url or --out is required');
  const paths = prepareOut(opts.out);
  let target = opts.url;
  if (!target) {
    target = normalizeUrl(readJson(paths.run, {})?.url ?? '');
    if (!target) throw new UsageError('--url is required (state/run.json has no url)');
  }
  const origin = new URL(target).origin;

  const cap = Math.min(pagesCap ?? Infinity, opts.maxPages);
  const capReason =
    pagesCap !== null && pagesCap <= opts.maxPages ? `--pages ${pagesCap} cap reached` : `max-pages cap reached (${opts.maxPages})`;
  const pagesState = readJson(paths.pages, null);
  const fromCrawl = Array.isArray(pagesState?.pages) && pagesState.pages.length > 0;
  const selection = fromCrawl ? selectPages(pagesState, { origin, cap, capReason }) : { urls: [target], gaps: [] };

  const fullRoot = path.join(paths.screenshots, FULL_DIR);
  const prior = opts.resume ? readJson(paths.screenshotsIndex, null) : null;
  if (!opts.resume) fs.rmSync(fullRoot, { recursive: true, force: true });
  const priorShots = new Map();
  for (const s of prior?.shots ?? []) {
    if (s?.file && fs.existsSync(path.join(paths.out, s.file))) priorShots.set(`${s.url}|${s.width}|${s.scheme}`, s);
  }
  const priorPages = new Map((prior?.pages ?? []).map((p) => [p.url, p]));

  const taken = new Map();
  for (const p of prior?.pages ?? []) if (p.slug) taken.set(p.slug, p.url);
  const index = {
    tool: 'site-audit capture',
    url: target,
    origin,
    viewports,
    schemes,
    source: fromCrawl ? 'pages.json' : 'url',
    startedAt: new Date().toISOString(),
    updatedAt: null,
    pages: [],
    shots: [],
    gaps: [...selection.gaps],
  };
  const checkpoint = () => {
    index.updatedAt = new Date().toISOString();
    writeJsonAtomic(paths.screenshotsIndex, index);
  };

  const existingProbeIds = new Set(readJsonl(paths.probes).map((r) => `${r.id}|${r.viewport}|${r.scheme}`));
  const probeRows = [];
  const addProbe = (code, url, viewport, scheme, detail, evidence) => {
    const info = probeInfo(code);
    const row = {
      id: findingId(code, url, detail),
      code,
      severity: info.severity,
      class: info.class,
      url,
      viewport,
      scheme,
      selector: null,
      detail,
      rect: null,
      evidence,
      at: new Date().toISOString(),
    };
    const key = `${row.id}|${viewport}|${scheme}`;
    if (existingProbeIds.has(key)) return;
    existingProbeIds.add(key);
    probeRows.push(row);
  };

  const limiter = createRateLimiter(opts.rate);
  const browser = await launchBrowser();
  const contexts = new Map();
  const getContext = async (width, scheme) => {
    const key = `${width}|${scheme}`;
    if (!contexts.has(key))
      contexts.set(key, newGuardedContext(browser, { width, scheme, opts, limiter, origin }));
    return contexts.get(key);
  };

  /** Open, load and settle a page in the (width, scheme) context. Caller closes it. */
  const openSettled = async (url, width, scheme) => {
    const { context } = await getContext(width, scheme);
    const page = await context.newPage();
    try {
      const { response } = await gotoWithRetry(page, url);
      await settle(page);
      return { page, status: response?.status() ?? null };
    } catch (err) {
      await page.close().catch(() => {});
      throw err;
    }
  };

  /** Press the page's theme toggle when the page is not dark yet; returns what happened. */
  const applyToggle = async (page, toggle, lightBg) => {
    const before = await page.evaluate(detectInPage);
    if (isDarker(before.bg, lightBg)) return { pressed: false, applied: true, signals: before };
    const current = before.toggle?.selector ? before.toggle : toggle;
    const verdict = clickVerdict(current?.name);
    if (!verdict.press || !current?.selector) return { pressed: false, applied: false, reason: verdict.reason ?? 'no selector' };
    // A toggle that is a link to a refused URL, or a form submit button, is never pressed; a navigation the press
    // starts is cancelled before it is sent.
    const press = await guardedPress(page, current.selector, { origin, timeout: 5000, waitMs: 400 });
    if (!press.pressed) {
      const reason = press.reason?.startsWith('click failed') ? `toggle ${press.reason}` : `toggle not pressed (${press.reason})`;
      return { pressed: false, applied: false, reason };
    }
    if (press.navigations.length)
      return { pressed: true, applied: false, reason: `toggle tried to navigate to ${press.navigations[0].slice(0, 200)} (cancelled)` };
    await settle(page, { scroll: false, idleMs: 2000, stableMs: 3000 });
    const after = await page.evaluate(detectInPage);
    return { pressed: true, applied: after.signature !== before.signature, signals: after };
  };

  const shoot = async (page, rec, width, scheme, status, extra = {}) => {
    const rel = path.posix.join('screenshots', FULL_DIR, rec.slug, `${width}-${scheme}.png`);
    const shot = await fullPageShot(page, path.join(paths.out, rel));
    const row = {
      url: rec.url,
      slug: rec.slug,
      viewport: width,
      width,
      scheme,
      file: rel,
      path: rel,
      mode: shot.mode,
      height: shot.height,
      pngWidth: shot.width,
      contentHeight: shot.contentHeight,
      short: shot.code === 'CAPTURE_SHORT',
      captureShort: shot.code === 'CAPTURE_SHORT',
      status,
      error: shot.error,
      at: new Date().toISOString(),
      ...extra,
    };
    index.shots.push(row);
    if (row.captureShort)
      addProbe(
        'CAPTURE_SHORT',
        rec.url,
        width,
        scheme,
        `capture ${shot.mode} ${shot.height}px for ${shot.contentHeight}px of content at ${width}px ${scheme}`,
        [rel]
      );
    return row;
  };
  const keep = (url, width, scheme) => {
    const s = priorShots.get(`${url}|${width}|${scheme}`);
    if (!s) return false;
    index.shots.push(s);
    return true;
  };
  const gap = (item, reason) => index.gaps.push({ item, reason });

  const queue = [...selection.urls];
  const queued = new Set(queue);
  let loaded = 0;
  try {
    for (let qi = 0; qi < queue.length; qi += 1) {
      const url = queue[qi];
      const priorRec = priorPages.get(url);
      const rec = {
        url,
        slug: priorRec?.slug && taken.get(priorRec.slug) === url ? priorRec.slug : slugFor(url, taken),
        status: null,
        title: '',
        dark: null,
      };
      index.pages.push(rec);
      const [w0, ...restWidths] = viewports;

      // Light at the first width: detection signals, and the first light shot.
      let light = null;
      try {
        const { page, status } = await openSettled(url, w0, 'light');
        try {
          rec.status = status;
          light = await page.evaluate(detectInPage);
          rec.title = light.title.slice(0, 200);
          if (schemes.includes('light') && !keep(url, w0, 'light')) await shoot(page, rec, w0, 'light', status);
        } finally {
          await page.close().catch(() => {});
        }
        loaded += 1;
      } catch (err) {
        gap(`${url} @${w0} light`, `navigation failed: ${errText(err)}`);
        rec.dark = { supported: null, via: [], reason: 'page did not load' };
        for (const w of viewports) for (const s of schemes) if (!(w === w0 && s === 'light')) gap(`${url} @${w} ${s}`, 'not captured: page did not load');
        checkpoint();
        continue;
      }

      if (!fromCrawl && qi === 0 && cap > 1) {
        for (const href of light.links) {
          if (queue.length >= cap) break;
          const v = urlVerdict(href, { origin });
          if (!v.visit || queued.has(v.url)) continue;
          queued.add(v.url);
          queue.push(v.url);
        }
      }

      // Dark detection at the same width, then the first dark shot when supported.
      let toggleMode = false;
      if (schemes.includes('dark')) {
        const reuse = priorRec?.dark && typeof priorRec.dark.supported === 'boolean' ? priorRec.dark : null;
        if (reuse && reuse.supported === false) {
          rec.dark = reuse;
        } else if (reuse && keep(url, w0, 'dark')) {
          rec.dark = reuse;
          toggleMode = reuse.via.includes('toggle');
        } else {
          try {
            const { page, status } = await openSettled(url, w0, 'dark');
            try {
              const dark = await page.evaluate(detectInPage);
              const verdict = darkVerdict(light, dark);
              rec.dark = {
                supported: verdict.supported,
                via: verdict.via,
                mediaRules: light.mediaRules + light.mediaAttrs,
                unreadableSheets: light.unreadableSheets,
                metaColorScheme: light.metaColorScheme,
                rootColorScheme: dark.rootColorScheme,
                lightBg: light.bg,
                darkBg: dark.bg,
                toggle: light.toggle ? { name: light.toggle.name, selector: light.toggle.selector } : null,
              };
              let extra = {};
              if (!verdict.supported && light.toggle) {
                const t = await applyToggle(page, light.toggle, light.bg);
                rec.dark.toggle = { ...rec.dark.toggle, pressed: t.pressed, applied: t.applied, reason: t.reason ?? null };
                if (t.applied) {
                  rec.dark.supported = true;
                  rec.dark.via.push('toggle');
                  rec.dark.darkBg = t.signals.bg;
                  toggleMode = true;
                  extra = { darkVia: 'toggle' };
                }
              } else if (verdict.supported) extra = { darkVia: verdict.via.join('+') };
              if (rec.dark.supported) await shoot(page, rec, w0, 'dark', status, extra);
            } finally {
              await page.close().catch(() => {});
            }
          } catch (err) {
            rec.dark = { supported: null, via: [], reason: `dark load failed: ${errText(err)}` };
            gap(`${url} @${w0} dark`, `navigation failed: ${errText(err)}`);
          }
        }
        if (rec.dark?.supported === false) {
          const why =
            rec.dark.toggle && rec.dark.toggle.pressed === false && rec.dark.toggle.reason
              ? `${DARK_UNSUPPORTED_REASON}; theme control '${rec.dark.toggle.name}' not pressed (${rec.dark.toggle.reason})`
              : DARK_UNSUPPORTED_REASON;
          gap(`${url} dark`, why);
          const lightShot = index.shots.find((s) => s.url === url && s.scheme === 'light');
          addProbe('DARK_UNSUPPORTED', url, null, 'dark', 'no dark-scheme support detected', lightShot ? [lightShot.file] : []);
        }
      }

      // Remaining widths.
      const tasks = [];
      for (const w of restWidths) {
        if (schemes.includes('light')) tasks.push([w, 'light']);
        if (schemes.includes('dark') && rec.dark?.supported) tasks.push([w, 'dark']);
      }
      if (schemes.includes('dark') && rec.dark?.supported === null)
        for (const w of restWidths) gap(`${url} @${w} dark`, 'not captured: dark support undetermined (dark load failed)');
      await pool(tasks, concurrency, async ([w, scheme]) => {
        if (keep(url, w, scheme)) return;
        let page;
        try {
          const opened = await openSettled(url, w, scheme);
          page = opened.page;
          let extra = scheme === 'dark' ? { darkVia: rec.dark.via.join('+') } : {};
          if (scheme === 'dark' && toggleMode) {
            const t = await applyToggle(page, rec.dark.toggle, rec.dark.lightBg);
            if (!t.applied) gap(`${url} @${w} dark`, `theme toggle did not apply (${t.reason ?? 'no colour change'}); shot shows the default theme`);
            extra = { darkVia: 'toggle', toggleApplied: t.applied };
          }
          await shoot(page, rec, w, scheme, opened.status, extra);
        } catch (err) {
          gap(`${url} @${w} ${scheme}`, `capture failed: ${errText(err)}`);
        } finally {
          if (page) await page.close().catch(() => {});
        }
      });
      const order = new Map(index.pages.map((p, i) => [p.url, i]));
      index.shots.sort(
        (a, b) =>
          (order.get(a.url) ?? 0) - (order.get(b.url) ?? 0) ||
          viewports.indexOf(a.width) - viewports.indexOf(b.width) ||
          SCHEMES.indexOf(a.scheme) - SCHEMES.indexOf(b.scheme)
      );
      checkpoint();
    }
    if (!fromCrawl && queue.length >= cap && cap > 1 && pagesCap === null)
      gap(`${target} links`, `max-pages cap reached (${opts.maxPages})`);
  } finally {
    for (const entry of contexts.values()) {
      const { events, context } = await entry;
      flushRunEvents(paths.out, events, 'capture');
      await context.close().catch(() => {});
    }
    await browser.close().catch(() => {});
    appendJsonl(paths.probes, probeRows);
    checkpoint();
  }

  const darkPages = index.pages.filter((p) => p.dark?.supported).length;
  process.stdout.write(
    `${JSON.stringify({
      index: paths.screenshotsIndex,
      pages: index.pages.length,
      shots: index.shots.length,
      darkPages,
      captureShort: index.shots.filter((s) => s.captureShort).length,
      gaps: index.gaps.length,
    })}\n`
  );
  if (loaded === 0) throw new GateError(`no page could be loaded (first: ${index.gaps[0]?.reason ?? 'unknown'})`);
  return 0;
}

/**
 * Guarded context for a width and scheme (newContext with the shared limiter and policy flags).
 * @param {import('playwright').Browser} browser - Browser.
 * @param {{width: number, scheme: string, opts: object, limiter: object, origin: string}} spec - Context spec.
 * @returns {Promise<{context: import('playwright').BrowserContext, events: object}>} Context and event sink.
 */
function newGuardedContext(browser, spec) {
  return newContext(browser, {
    width: spec.width,
    scheme: spec.scheme,
    stubWrites: spec.opts.stubWrites,
    allowThirdParty: spec.opts.allowThirdParty,
    limiter: spec.limiter,
    origin: spec.origin,
  });
}

runCli(import.meta.url, main, USAGE);
