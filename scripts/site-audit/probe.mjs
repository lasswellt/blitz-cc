/**
 * site-audit probe: DOM, page, scheme and accessibility probes (codes from registry.json) per page x viewport x
 * colour scheme.
 *
 * Pages come from state/pages.json (shallowest first; rows at 400 or above are still loaded so HTTP_ERROR is
 * raised, rows that redirect elsewhere and off-origin rows become gaps). Without pages.json the --url page alone
 * is probed. Every run loads the page in a fresh page of a guarded context (write blocker, in-page kit), settles
 * it, and then:
 *
 * - page: HTTP_ERROR, REDIRECT, CONSOLE_ERROR and EMPTY_PAGE (once per page), PAGE_HSCROLL and CLS_HIGH (per run);
 * - dom: text (TXT_*), contrast (CONTRAST_*), layout (ALIGN_DRIFT, SPACING_INCONSISTENT, TEXT_CLIPPED,
 *   LABEL_TRUNCATED, ELEMENT_OVERLAP, TOUCH_TARGET_SMALL at 480 px or less, TARGET_SIZE_MIN), FONT_FALLBACK,
 *   HEADING_ORDER, BROKEN_IMAGE, DEAD_AFFORDANCE (CDP DOMDebugger.getEventListeners), FOCUS_RING_MISSING (Tab pass);
 * - scheme: DARK_ISLAND on dark runs of pages that render dark; SCHEME_DOM_DELTA and SCHEME_LAYOUT_DELTA between
 *   the light and dark runs at the same width;
 * - a11y (first viewport): axe-core when it resolves from ./node_modules (each scheme), otherwise "axe: not run" with
 *   a gap; lang, main landmark, skip link, live regions, colour-only links and dialog focus management (first
 *   scheme); reduced motion (when endless animations run); reflow at 200% zoom and 320 CSS px (first --zoom-pages
 *   pages, the rest are gaps).
 *
 * Every row gets evidence: an element crop (bounding box plus 12 px) under screenshots/probe/, else the run's
 * viewport shot. Rows are appended to state/probes.jsonl after each page and width (checkpoint); state/probe.json
 * keeps the run summary, the axe engine status, the finished units and the gaps. --resume skips finished units.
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
  appendJsonl,
  createRateLimiter,
  findingId,
  flushRunEvents,
  gotoWithRetry,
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
  writeJsonAtomic,
  writeJsonlAtomic,
} from './lib.mjs';
import {
  AXE_IMPACT_SEVERITY,
  a11yFacts,
  checkReducedMotion,
  checkZoomReflow,
  hscrollFacts,
  resolveAxe,
  runAxe,
  testDialogs,
} from './a11y.mjs';

export const USAGE = `Usage: site-audit.sh probe [--url <url>] [--out <dir>] [--viewports 1440,390] [--schemes light,dark]
                     [--pages N] [--zoom-pages N] [--max-rows N] [--rate <req/s>] [--stub-writes]
                     [--allow-third-party] [--max-pages N] [--resume]
  Pages come from state/pages.json; without it, the --url page alone. --url defaults to the url in state/run.json.
  --viewports   widths to probe (default 1440,390; touch-target probes run at 480 px or less)
  --schemes     light, dark or both (default both; scheme deltas need both)
  --pages N     page cap (default --max-pages); pages left out are gaps
  --zoom-pages N  pages checked for reflow at 200% zoom and 320 CSS px (default 3; 0 records every page as a gap)
  --max-rows N  rows per code per run before the rest is recorded as a gap (default 30)
  axe-core runs when it resolves from ./node_modules; otherwise state/probe.json says axe: not run.
  Writes state/probes.jsonl rows and state/probe.json; crops under screenshots/probe/.`;

const OPTIONS = {
  viewports: { type: 'string' },
  schemes: { type: 'string' },
  pages: { type: 'string' },
  'zoom-pages': { type: 'string' },
  'max-rows': { type: 'string' },
};

export const DEFAULT_VIEWPORTS = Object.freeze([1440, 390]);
export const DEFAULT_ZOOM_PAGES = 3;
export const DEFAULT_MAX_ROWS = 30;
/** Directory under screenshots/ for probe evidence (sweep owns screenshots/crops, capture owns screenshots/full). */
export const PROBE_DIR = 'probe';
/** Crops taken per run; rows past it cite the run's viewport shot. */
const CROP_LIMIT = 40;
const CROP_PAD = 12;
const CROP_MAX_H = 1200;
/** Codes reported once per page (the first run that sees them), not once per viewport and scheme. */
const ONCE_PER_PAGE = new Set(['HTTP_ERROR', 'REDIRECT', 'CONSOLE_ERROR', 'EMPTY_PAGE']);
/** Console messages that are network echoes (reported elsewhere as REQUEST_FAILED or HTTP_ERROR), not script errors. */
const NETWORK_ECHO_RE = /^Failed to load resource|net::ERR_|ERR_BLOCKED_BY_CLIENT/;
/** Script errors caused by the write blocker refusing a request. */
// What a page script throws when a blocked analytics library never defined its global.
const THIRD_PARTY_ECHO_RE = /uncaught:.*(?:is not defined|Cannot read properties of (?:undefined|null)|is not a function|undefined is not an object|null is not an object)/i;
const BLOCKED_ECHO_RE = /Failed to fetch|NetworkError|Load failed|ERR_BLOCKED_BY_CLIENT|blockedbyclient|WebSocket/i;
/** CDP listener types that make a pointer cursor honest. */
// Listeners the audit itself puts on window, never page handlers: the kit's capture listener (lib.mjs
// PAGE_KIT_SCRIPT) and Playwright's hit-target interceptor, installed once an action has clicked or tapped.
const AUDIT_LISTENER_RE = /siteAuditExternalClick|__siteAuditRecord|_hitTargetInterceptor/;
const CLICK_EVENTS = ['click', 'dblclick', 'mousedown', 'mouseup', 'pointerdown', 'pointerup', 'touchstart', 'touchend', 'keydown'];
const DEAD_AFFORDANCE_MAX = 60;
const FOCUS_TAB_MAX = 80;

/** Cumulative layout shift observer (session windows: 1 s gap, 5 s cap), installed before any page script. */
const CLS_SCRIPT = `(() => {
  if (window.__saCls) return;
  const s = { max: 0, entries: 0 };
  Object.defineProperty(window, '__saCls', { value: s, enumerable: false });
  try {
    let win = 0, first = 0, last = 0;
    new PerformanceObserver((list) => {
      for (const e of list.getEntries()) {
        if (e.hadRecentInput) continue;
        if (win && e.startTime - last < 1000 && e.startTime - first < 5000) win += e.value;
        else { win = e.value; first = e.startTime; }
        last = e.startTime;
        s.entries += 1;
        if (win > s.max) s.max = win;
      }
    }).observe({ type: 'layout-shift', buffered: true });
  } catch (error) { s.unsupported = String(error); }
})();`;

// ---------------------------------------------------------------------------------------------------------------
// Flag parsing and page selection
// ---------------------------------------------------------------------------------------------------------------

/**
 * Parse a non-negative or positive integer flag.
 * @param {string|undefined} value - Flag value.
 * @param {string} flag - Flag name for the error.
 * @param {number} fallback - Value when absent.
 * @param {number} min - Minimum accepted.
 * @returns {number} Integer.
 * @throws {UsageError} When not an integer >= min.
 */
function intFlag(value, flag, fallback, min) {
  if (value === undefined) return fallback;
  const n = Number(value);
  if (!Number.isInteger(n) || n < min) throw new UsageError(`${flag} must be an integer >= ${min}: ${value}`);
  return n;
}

/**
 * Parse --viewports (comma-separated widths, 200 to 4000, de-duplicated in order).
 * @param {string|undefined} value - Flag value.
 * @returns {number[]} Widths.
 * @throws {UsageError} For an invalid width or an empty list.
 */
export function parseViewportList(value) {
  if (value === undefined) return [...DEFAULT_VIEWPORTS];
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
 * Parse --schemes (subset of light,dark; light always runs first so dark runs can be compared with it).
 * @param {string|undefined} value - Flag value.
 * @returns {string[]} Schemes.
 * @throws {UsageError} For an unknown scheme or an empty list.
 */
export function parseSchemeList(value) {
  if (value === undefined) return [...SCHEMES];
  const want = new Set();
  for (const part of String(value).split(',')) {
    const s = part.trim().toLowerCase();
    if (!s) continue;
    if (!SCHEMES.includes(s)) throw new UsageError(`--schemes: unknown scheme '${s}' (expected light or dark)`);
    want.add(s);
  }
  if (!want.size) throw new UsageError('--schemes must list light, dark or both');
  return SCHEMES.filter((s) => want.has(s));
}

/**
 * Pages to probe from pages.json rows: same origin, de-duplicated, shallowest first, capped.
 * @param {{pages?: object[]}|null} pagesState - state/pages.json content.
 * @param {{origin: string, cap: number}} opts - Origin and page cap.
 * @returns {{pages: Array<{url: string, listedStatus: number|null}>, gaps: Array<{item: string, reason: string}>}} Selection.
 */
export function choosePages(pagesState, opts) {
  const gaps = [];
  const seen = new Set();
  const rows = Array.isArray(pagesState?.pages) ? [...pagesState.pages] : [];
  rows.sort((a, b) => (a?.depth ?? 0) - (b?.depth ?? 0));
  const pages = [];
  for (const row of rows) {
    const url = normalizeUrl(row?.url ?? '');
    if (!url || seen.has(url)) continue;
    seen.add(url);
    if (new URL(url).origin !== opts.origin) {
      gaps.push({ item: url, reason: 'not probed: off-origin row in pages.json' });
      continue;
    }
    const target = row.redirectedTo ? normalizeUrl(row.redirectedTo) : null;
    if (target && target !== url) {
      gaps.push({ item: url, reason: `not probed: redirects to ${target} (probed under that URL when listed)` });
      continue;
    }
    const st = Number(row.status);
    pages.push({ url, listedStatus: Number.isFinite(st) ? st : null });
  }
  for (const p of pages.splice(opts.cap)) gaps.push({ item: p.url, reason: `not probed: page cap of ${opts.cap} reached` });
  return { pages, gaps };
}

/**
 * Directory slug for a page URL: path and query folded to [a-z0-9-] plus a short hash (unique per URL).
 * @param {string} url - Normalised URL.
 * @returns {string} Slug.
 */
export function pageSlug(url) {
  let raw = url;
  try {
    const u = new URL(url);
    raw = `${u.pathname}${u.search}`;
  } catch {
    raw = String(url);
  }
  const base =
    raw
      .toLowerCase()
      .replace(/^\/+|\/+$/g, '')
      .replace(/[^a-z0-9]+/g, '-')
      .replace(/^-+|-+$/g, '')
      .slice(0, 60) || 'home';
  return `${base}-${createHash('sha256').update(url).digest('hex').slice(0, 6)}`;
}

// ---------------------------------------------------------------------------------------------------------------
// In-page probes (serialised by Playwright: self-contained, window.__siteAudit is the only dependency)
// ---------------------------------------------------------------------------------------------------------------

/**
 * In-page page-level facts: visible text outside page chrome, media, CLS, horizontal overflow.
 * @returns {{visibleChars: number, media: number, cls: number|null, hscroll: object}} Facts.
 */
function pageFacts() {
  let visibleChars = 0;
  if (document.body) {
    const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
    for (let n = walker.nextNode(); n; n = walker.nextNode()) {
      const el = n.parentElement;
      if (!el || el.closest('script, style, noscript, template, nav, header, footer, aside, [role="navigation"], [role="banner"], [role="contentinfo"]')) continue;
      const t = (n.nodeValue ?? '').replace(/\s+/g, ' ').trim();
      if (!t) continue;
      const st = getComputedStyle(el);
      if (st.display === 'none' || st.visibility === 'hidden') continue;
      const r = el.getBoundingClientRect();
      if (r.width === 0 && r.height === 0) continue;
      visibleChars += t.length;
    }
  }
  const media = Array.from(document.querySelectorAll('main img, main video, main canvas, main svg, main iframe, main form, img, video, canvas, iframe, form')).filter((el) => {
    const r = el.getBoundingClientRect();
    return r.width >= 48 && r.height >= 48;
  }).length;
  return { visibleChars, media, cls: window.__saCls ? window.__saCls.max : null };
}

/**
 * In-page DOM probes.
 * @param {{width: number, scheme: string, maxPerCode: number}} opts - Run facts and the row cap per code.
 * @returns {{rows: Array<{code: string, selector: string, detail: string, rect: object|null}>, capped: Record<string, number>, darkPage: boolean, kit: boolean}} Rows.
 */
function domProbes(opts) {
  const kit = window.__siteAudit;
  if (!kit || !document.body) return { rows: [], capped: {}, darkPage: false, kit: Boolean(kit) };
  const C = kit.color;
  const sx = window.scrollX;
  const sy = window.scrollY;
  const docW = document.documentElement.scrollWidth;
  const docH = document.documentElement.scrollHeight;
  const rows = [];
  const capped = {};
  const counts = {};
  const seen = new Set();
  const styles = new Map();
  const cs = (el) => {
    let s = styles.get(el);
    if (!s) {
      s = getComputedStyle(el);
      styles.set(el, s);
    }
    return s;
  };
  const docRect = (b) => ({ x: Math.round(b.x + sx), y: Math.round(b.y + sy), w: Math.round(b.width), h: Math.round(b.height) });
  const add = (code, el, detail, box) => {
    const selector = kit.cssPath(el);
    const key = `${code}|${selector}`;
    if (seen.has(key)) return;
    seen.add(key);
    counts[code] = (counts[code] ?? 0) + 1;
    if (counts[code] > opts.maxPerCode) {
      capped[code] = (capped[code] ?? 0) + 1;
      return;
    }
    rows.push({ code, selector, detail: String(detail).slice(0, 300), rect: docRect(box ?? el.getBoundingClientRect()) });
  };
  const snippet = (s) => `"${String(s).replace(/\s+/g, ' ').trim().slice(0, 60)}"`;

  // ---- visibility -----------------------------------------------------------------------------------------
  const SKIP_TAGS = new Set(['script', 'style', 'noscript', 'template', 'head', 'meta', 'link', 'title', 'option', 'optgroup', 'datalist']);
  const vis = new Map();
  const offDocument = (b) => b.right + sx <= 0 || b.bottom + sy <= 0 || b.left + sx >= docW || b.top + sy >= docH;
  const isVisible = (el) => {
    if (vis.has(el)) return vis.get(el);
    let v = false;
    if (!SKIP_TAGS.has(el.localName) && !el.closest('[aria-hidden="true"], [hidden], [inert]')) {
      const s = cs(el);
      if (s.display !== 'none' && s.visibility === 'visible' && parseFloat(s.opacity) > 0.01) {
        const r = el.getBoundingClientRect();
        v = r.width > 1 && r.height > 1 && !offDocument(r);
        if (v) {
          // Visually hidden helpers (sr-only, clip patterns) and fully transparent groups.
          if ((r.width <= 2 || r.height <= 2) && s.overflow !== 'visible') v = false;
          else if (/^rect\(\s*0(?:px)?[\s,]+0(?:px)?[\s,]+0(?:px)?[\s,]+0(?:px)?\s*\)$/.test(s.clip)) v = false;
          else if (/inset\(50%\)|inset\(100%\)/.test(s.clipPath)) v = false;
          else if (C.groupOpacity(el) < 0.05) v = false;
        }
      }
    }
    vis.set(el, v);
    return v;
  };
  const all = Array.from(document.body.querySelectorAll('*')).filter((el) => !el.closest('svg') || el.localName === 'svg').filter(isVisible);
  const ownText = (el) =>
    Array.from(el.childNodes)
      .filter((n) => n.nodeType === 3)
      .map((n) => n.nodeValue)
      .join(' ')
      .replace(/\s+/g, ' ')
      .trim();
  const CODEISH = 'code, pre, kbd, samp, var, textarea, script, style';

  // ---- text patterns --------------------------------------------------------------------------------------
  const items = [];
  for (const el of all) {
    if (el.closest(CODEISH)) continue;
    const t = ownText(el);
    if (t) items.push({ el, text: t });
    for (const attr of ['title', 'alt', 'placeholder', 'aria-label']) {
      const v = (el.getAttribute(attr) ?? '').trim();
      if (v) items.push({ el, text: v, attr });
    }
    if ((el.localName === 'input' && /^(?:text|search|email|url|tel|number|)$/.test(el.type)) && el.value?.trim())
      items.push({ el, text: el.value.trim(), attr: 'value' });
  }
  const RE = {
    unresolved: [
      /^(?:undefined|null|NaN|\[object Object\]|Invalid Date)$/,
      /^[^:]{1,40}:\s*(?:undefined|null|NaN|-?Infinity|\[object Object\]|Invalid Date)$/,
      /\[object (?:Object|Promise|HTMLElement|Undefined)\]/,
      /(?:[$€£¥]\s?NaN|NaN\s?%|[$€£¥]\s?-?Infinity|-?Infinity\s?%|\$undefined|\bundefined\s?%)/,
    ],
    template: [/\{\{[^}]*\}\}/, /\$\{[^}]{1,60}\}/, /\{%[^%]*%\}/, /<%=?[^%]*%>/],
    placeholder: [/lorem ipsum|dolor sit amet/i, /\b(?:TODO|FIXME)\b/, /your (?:text|title|content|headline) (?:goes )?here|insert (?:text|copy) here|sample text/i],
    mojibake: [/â€|Ã[\u0080-¿©¨¡³¼±¶§«»]|Â[ -¿]|�/, /&(?:amp|nbsp|lt|gt|quot|apos|#\d{2,5}|#x[0-9a-f]{2,4});/i],
    date: [/\b\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(?::\d{2})?(?:\.\d+)?(?:Z|[+-]\d{2}:?\d{2})?\b/, /(?<![\d.,:/-])1[5-9]\d{8}(?:\d{3})?(?![\d.,:/-])/],
  };
  // A ten-digit run that looks like an epoch is also a phone, order or reference number. Only values that decode
  // to within 15 years before or 3 years after now count, and a phone or reference context rules it out.
  const YEAR_MS = 365.25 * 24 * 3600 * 1000;
  const epochPlausible = (text) => {
    const m = RE.date[1].exec(text);
    if (!m) return false;
    const ms = m[0].length === 13 ? Number(m[0]) : Number(m[0]) * 1000;
    const now = Date.now();
    return ms >= now - 15 * YEAR_MS && ms <= now + 3 * YEAR_MS;
  };
  const NUMBER_LABEL = /\b(?:call|phone|tel|telephone|mobile|fax|whatsapp|order|ref|reference|invoice|account|acct|customer|ticket|booking|tracking|serial|sku|id|no\.?)\b|#|№/i;
  const numberContext = (el, text) => {
    if (el.closest('a[href^="tel:" i], a[href^="sms:" i], [itemprop="telephone"], address')) return true;
    const own = text.replace(RE.date[1], ' ');
    if (NUMBER_LABEL.test(own)) return true;
    const prev = el.previousSibling ? el.previousSibling.textContent ?? '' : '';
    const before = (prev || (el.parentElement ? (el.parentElement.textContent ?? '').split(el.textContent ?? '')[0] : '')).slice(-40);
    return NUMBER_LABEL.test(before);
  };
  const where = (attr) => (attr ? ` in ${attr}` : '');
  for (const { el, text, attr } of items) {
    if (RE.unresolved.some((r) => r.test(text))) add('TXT_UNRESOLVED', el, `raw value rendered${where(attr)}: ${snippet(text)}`);
    if (RE.template.some((r) => r.test(text))) add('TXT_TEMPLATE', el, `unrendered template syntax${where(attr)}: ${snippet(text)}`);
    if (RE.placeholder.some((r) => r.test(text))) add('TXT_PLACEHOLDER', el, `placeholder copy${where(attr)}: ${snippet(text)}`);
    if (RE.mojibake.some((r) => r.test(text))) add('TXT_MOJIBAKE', el, `mojibake or double-escaped entity${where(attr)}: ${snippet(text)}`);
    if (attr !== 'value' && (RE.date[0].test(text) || (RE.date[1].test(text) && epochPlausible(text) && !numberContext(el, text))))
      add('TXT_RAW_DATE', el, `raw timestamp${where(attr)}: ${snippet(text)}`);
  }

  // ---- contrast --------------------------------------------------------------------------------------------
  const rgb = (c) => `rgb(${Math.round(c[0])}, ${Math.round(c[1])}, ${Math.round(c[2])})`;
  const mediaBoxes = Array.from(document.body.querySelectorAll('img, picture, video, canvas, iframe, object, embed, svg, *'))
    .filter((el) => {
      if (!isVisible(el)) return false;
      if (/^(?:img|picture|video|canvas|iframe|object|embed)$/.test(el.localName)) return true;
      if (el.localName === 'svg') {
        const r = el.getBoundingClientRect();
        return r.width > 48 && r.height > 48;
      }
      return /url\(/.test(cs(el).backgroundImage);
    })
    .map((el) => ({ el, r: el.getBoundingClientRect() }));
  const overMedia = (el) => {
    const r = el.getBoundingClientRect();
    return mediaBoxes.some(
      (m) => m.el !== el && !m.el.contains(el) && !el.contains(m.el) && m.r.left < r.right && m.r.right > r.left && m.r.top < r.bottom && m.r.bottom > r.top
    );
  };
  // Something outside the ancestor chain paints behind (or over) the text: a sibling scrim, an absolutely
  // positioned backdrop, a media box. The chain composite cannot see it, so the result is uncertain. Hit-test the
  // text's centre when it is inside the viewport; otherwise test every painting box that contains that point.
  const paints = (n) => {
    if (/^(?:img|picture|video|canvas|iframe|object|embed|svg)$/.test(n.localName)) return true;
    const layer = C.layerOf(cs(n));
    return layer.image || layer.stops !== null || layer.color[3] > 0.05;
  };
  const textPoint = (el) => {
    const range = document.createRange();
    range.selectNodeContents(el);
    const rects = Array.from(range.getClientRects()).filter((r) => r.width > 0 && r.height > 0);
    const r = rects[0] ?? el.getBoundingClientRect();
    return { x: r.left + Math.min(r.width / 2, 40), y: r.top + r.height / 2 };
  };
  const unrelated = (el, n) => n !== el && !n.contains(el) && !el.contains(n);
  let painters = null;
  const paintedUnder = (el) => {
    const { x, y } = textPoint(el);
    if (x >= 0 && y >= 0 && x < window.innerWidth && y < window.innerHeight)
      return document.elementsFromPoint(x, y).some((n) => n !== document.documentElement && unrelated(el, n) && paints(n));
    // Off-screen text: every painting box, decorative (aria-hidden) ones included, measured once per run.
    if (!painters)
      painters = Array.from(document.body.querySelectorAll('*'))
        .filter((n) => !SKIP_TAGS.has(n.localName) && cs(n).display !== 'none' && cs(n).visibility === 'visible' && paints(n))
        .map((n) => ({ n, r: n.getBoundingClientRect() }));
    return painters.some(({ n, r }) => unrelated(el, n) && r.left <= x && r.right >= x && r.top <= y && r.bottom >= y);
  };
  const disabledCtl = (el) => el.closest(':disabled, [aria-disabled="true"]');
  for (const el of all) {
    if (el.closest('svg') || el.localName === 'textarea') continue;
    if (!ownText(el) || disabledCtl(el)) continue;
    const s = cs(el);
    if (s.textShadow !== 'none' || s.mixBlendMode !== 'normal' || /text/.test(s.backgroundClip) || /text/.test(s.webkitBackgroundClip ?? '')) continue;
    const fill = s.webkitTextFillColor ? C.parseColor(s.webkitTextFillColor) : null;
    if (fill && fill[3] === 0) continue;
    if (C.parseColor(s.color)[3] === 0) continue;
    const res = C.textContrast(el);
    if (res.uncertain || res.pass || overMedia(el) || paintedUnder(el)) continue;
    add('CONTRAST_TEXT', el, `text ${res.ratio}:1, needs ${res.threshold}:1 (${rgb(res.fg)} on ${rgb(res.bg)}) ${snippet(ownText(el))}`);
  }
  const fields = all.filter(
    (el) => (el.localName === 'input' && !/^(?:hidden|checkbox|radio|range|color|file|image|submit|button|reset)$/.test(el.type)) || el.localName === 'select' || el.localName === 'textarea'
  );
  for (const el of fields) {
    if (el.disabled) continue;
    const s = cs(el);
    if (s.appearance === 'auto' && el.localName === 'select' && C.parseColor(s.backgroundColor)[3] === 0) continue;
    const parent = el.parentElement ?? document.body;
    const around = C.composite(parent).bg;
    const cands = [];
    for (const side of ['Top', 'Right', 'Bottom', 'Left']) {
      const bc = C.parseColor(s[`border${side}Color`]);
      if (parseFloat(s[`border${side}Width`]) >= 1 && !/none|hidden/.test(s[`border${side}Style`]) && bc[3] > 0)
        cands.push(C.contrastRatio(C.over(bc, around), around));
    }
    const own = C.composite(el).bg;
    cands.push(C.contrastRatio(own, around));
    if (s.boxShadow && s.boxShadow !== 'none') continue;
    const best = Math.max(...cands);
    if (best < 3) add('CONTRAST_NONTEXT', el, `field boundary ${best.toFixed(2)}:1 against its surroundings, needs 3:1`);
  }
  for (const el of fields) {
    if (el.localName === 'select' || !el.placeholder || el.value) continue;
    const pc = C.parseColor(getComputedStyle(el, '::placeholder').color);
    const res = C.composite(el, pc);
    if (res.uncertain) continue;
    const ratio = C.contrastRatio(res.fg, res.bg);
    if (ratio < 4.5) add('CONTRAST_PLACEHOLDER', el, `placeholder ${ratio.toFixed(2)}:1, needs 4.5:1 ${snippet(el.placeholder)}`);
  }
  for (const el of all) {
    const native = /^(?:button|input|select|textarea)$/.test(el.localName);
    if (!(native && el.matches(':disabled')) && el.getAttribute('aria-disabled') !== 'true') continue;
    if (el.localName === 'input' && /^(?:hidden|checkbox|radio|range|color|file)$/.test(el.type)) continue;
    const s = cs(el);
    const res = C.composite(el, C.parseColor(s.color));
    if (res.uncertain) continue;
    const ratio = C.contrastRatio(res.fg, res.bg);
    if (ratio < 1.5) add('CONTRAST_DISABLED', el, `disabled control text ${ratio.toFixed(2)}:1 (below 1.5:1, effectively invisible; WCAG exempts disabled controls)`);
  }

  // ---- dark islands ----------------------------------------------------------------------------------------
  const pageBg = C.composite(document.body).bg;
  const darkPage = C.luminance(pageBg) < 0.2;
  if (opts.scheme === 'dark' && darkPage) {
    const islands = [];
    for (const el of all) {
      if (/^(?:img|picture|video|canvas|iframe|svg|object|embed|input|select|textarea|button)$/.test(el.localName)) continue;
      const r = el.getBoundingClientRect();
      if (r.width <= 40 || r.height <= 40) continue;
      const layer = C.layerOf(cs(el));
      if (layer.image || layer.color[3] < 0.5) continue;
      if (!(el.innerText ?? '').trim()) continue;
      const bg = C.composite(el).bg;
      const lum = C.luminance(bg);
      if (lum <= 0.85 || islands.some((i) => i.contains(el))) continue;
      islands.push(el);
      add('DARK_ISLAND', el, `light panel ${rgb(bg)} (luminance ${lum.toFixed(2)}) inside a dark-scheme page ${rgb(pageBg)}`);
    }
  }

  // ---- alignment and spacing -------------------------------------------------------------------------------
  const median = (a) => {
    const s = a.slice().sort((x, y) => x - y);
    const m = s.length >> 1;
    return s.length % 2 ? s[m] : (s[m - 1] + s[m]) / 2;
  };
  for (const c of all) {
    const s = cs(c);
    if (!/^(?:inline-)?flex$/.test(s.display) || !s.flexDirection.startsWith('row') || s.alignItems !== 'center' || s.flexWrap !== 'nowrap') continue;
    const kids = Array.from(c.children).filter((k) => isVisible(k) && /^(?:static|relative|sticky)$/.test(cs(k).position) && /^(?:auto|center|normal)$/.test(cs(k).alignSelf));
    if (kids.length < 2) continue;
    const mids = kids.map((k) => {
      const r = k.getBoundingClientRect();
      return r.top + r.height / 2;
    });
    if (kids.length === 2) {
      const d = Math.abs(mids[0] - mids[1]);
      if (d > 2) add('ALIGN_DRIFT', kids[1], `centre ${d.toFixed(1)} px off its row sibling`);
      continue;
    }
    const med = median(mids);
    kids.forEach((k, i) => {
      const d = Math.abs(mids[i] - med);
      if (d > 2) add('ALIGN_DRIFT', k, `centre ${d.toFixed(1)} px off the row median`);
    });
  }
  const autoMargin = (k, sides) => {
    if (typeof k.computedStyleMap !== 'function') return false;
    const map = k.computedStyleMap();
    return sides.some((side) => {
      try {
        const v = map.get(side);
        return Boolean(v) && String(v) === 'auto';
      } catch {
        return false;
      }
    });
  };
  for (const c of all) {
    const s = cs(c);
    const isList = /^(?:ul|ol|dl)$/.test(c.localName) || c.getAttribute('role') === 'list';
    const isFlex = /^(?:inline-)?flex$/.test(s.display);
    if (!isList && !(isFlex && s.flexWrap === 'nowrap')) continue;
    const kids = Array.from(c.children).filter(
      (k) => isVisible(k) && /^(?:static|relative)$/.test(cs(k).position) && k.localName !== 'hr' && k.getAttribute('role') !== 'separator'
    );
    if (kids.length < 3 || new Set(kids.map((k) => k.localName)).size !== 1) continue;
    const horizontal = isFlex && s.flexDirection.startsWith('row');
    // Distributed space is a layout decision: justify-content spreading the items, or an auto margin pushing one
    // (the "Sign in on the right" header). getComputedStyle reports auto margins in px, the typed map keeps them.
    if (isFlex && /space-(?:between|around|evenly)/.test(s.justifyContent)) continue;
    const autoSides = isFlex ? (horizontal ? ['margin-left', 'margin-right', 'margin-inline-start', 'margin-inline-end'] : ['margin-top', 'margin-bottom']) : [];
    if (autoSides.length && kids.some((k) => autoMargin(k, autoSides))) continue;
    const rs = kids.map((k) => k.getBoundingClientRect());
    const gaps = [];
    for (let i = 0; i < rs.length - 1; i += 1) gaps.push(horizontal ? rs[i + 1].left - rs[i].right : rs[i + 1].top - rs[i].bottom);
    if (gaps.some((g) => g < -1)) continue;
    const spread = Math.max(...gaps) - Math.min(...gaps);
    if (spread > 4) add('SPACING_INCONSISTENT', c, `sibling gaps ${gaps.map((g) => Math.round(g)).join('/')} px differ by ${Math.round(spread)} px`);
  }

  // ---- clipping and truncation -----------------------------------------------------------------------------
  const isInlineContent = (el) =>
    Boolean(ownText(el)) || (el.children.length > 0 && Array.from(el.children).every((k) => cs(k).display.startsWith('inline')));
  // The full text of a truncated label may live on the element, on a titled ancestor (a card link with a title),
  // or in the accessible name of the control that wraps it.
  const labelledText = (host) =>
    (host.getAttribute('aria-labelledby') ?? '')
      .split(/\s+/)
      .filter(Boolean)
      .map((id) => document.getElementById(id)?.textContent ?? '')
      .join(' ');
  const fullNames = (el) => {
    const names = [el.getAttribute('title'), el.getAttribute('aria-label'), labelledText(el)];
    const titled = el.parentElement?.closest('[title]');
    if (titled) names.push(titled.getAttribute('title'));
    const host = el.closest('a, button, [role]');
    if (host) names.push(host.getAttribute('aria-label'), labelledText(host));
    return names;
  };
  // A preview cut on purpose: a fade mask on the box or an ancestor, or a control that expands it.
  const masked = (n) => {
    const st = cs(n);
    return (st.maskImage && st.maskImage !== 'none') || (st.webkitMaskImage && st.webkitMaskImage !== 'none');
  };
  const fadedOrExpandable = (el) => {
    for (let n = el; n && n !== document.body; n = n.parentElement) if (masked(n)) return true;
    if (el.id) {
      for (const c of document.querySelectorAll('[aria-controls]'))
        if ((c.getAttribute('aria-controls') ?? '').split(/\s+/).includes(el.id)) return true;
    }
    const toggle = (n) => Boolean(n) && (n.matches('[aria-expanded]') || n.querySelector('[aria-expanded]') !== null);
    return el.querySelector('[aria-expanded]') !== null || toggle(el.previousElementSibling) || toggle(el.nextElementSibling);
  };
  for (const el of all) {
    if (el === document.body || el.closest('svg') || /^(?:input|select|textarea|img|video|canvas|iframe)$/.test(el.localName)) continue;
    const s = cs(el);
    const hx = /^(?:hidden|clip)$/.test(s.overflowX);
    const hy = /^(?:hidden|clip)$/.test(s.overflowY);
    if (!hx && !hy) continue;
    const overX = el.scrollWidth > el.clientWidth + 2;
    const overY = el.scrollHeight > el.clientHeight + 2;
    if (!overX && !overY) continue;
    const ellipsis = s.textOverflow === 'ellipsis';
    const clamp = s.webkitLineClamp && s.webkitLineClamp !== 'none';
    const labelish =
      /^(?:button|a|label|h[1-6]|th|summary|legend|option)$/.test(el.localName) || /^(?:button|tab|menuitem|link|heading|option)$/.test(el.getAttribute('role') ?? '');
    if (ellipsis && overX) {
      if (!labelish) continue;
      const full = (el.textContent ?? '').replace(/\s+/g, ' ').trim();
      const named = fullNames(el).some((v) => v && v.replace(/\s+/g, ' ').trim().length >= full.length);
      if (!named) add('LABEL_TRUNCATED', el, `label cut off with an ellipsis and no full text in title or aria-label: ${snippet(full)}`);
      continue;
    }
    if (ellipsis || clamp || !(hx && hy) || fadedOrExpandable(el)) continue;
    const r = el.getBoundingClientRect();
    if (r.height >= 0.6 * window.innerHeight || !isInlineContent(el)) continue;
    add('TEXT_CLIPPED', el, `content ${el.scrollWidth}x${el.scrollHeight} px clipped to ${el.clientWidth}x${el.clientHeight} px: ${snippet(el.textContent ?? '')}`);
  }

  // ---- overlap ---------------------------------------------------------------------------------------------
  const LEAF = /^(?:a|button|input|select|textarea|img|svg|video|canvas)$/;
  const excluded = (e) => {
    for (let n = e; n && n.nodeType === 1; n = n.parentElement) {
      const ns = cs(n);
      if (ns.position === 'fixed' || ns.position === 'sticky') return true;
      if (n !== e && (ns.overflowX !== 'visible' || ns.overflowY !== 'visible')) {
        const nr = n.getBoundingClientRect();
        const er = e.getBoundingClientRect();
        if (er.bottom <= nr.top || er.top >= nr.bottom || er.right <= nr.left || er.left >= nr.right) return true;
      }
    }
    return false;
  };
  const leaves = all.filter((e) => {
    const host = e.closest('button, a, select, label');
    if ((host && host !== e) || e.closest('svg') !== null && e.localName !== 'svg') return false;
    const s = cs(e);
    if (!/^(?:static|relative)$/.test(s.position) || s.transform !== 'none' || e.getAttribute('role') === 'tooltip') return false;
    if (!(LEAF.test(e.localName) || (e.children.length === 0 && ownText(e)))) return false;
    return !excluded(e);
  });
  const boxes = leaves.map((e) => e.getBoundingClientRect());
  // Inline boxes that wrap span several lines: their bounding box covers text they do not paint, so compare the
  // line boxes (getClientRects) instead.
  const parts = leaves.map((e, i) => (cs(e).display === 'inline' ? Array.from(e.getClientRects()).filter((r) => r.width > 0 && r.height > 0) : [boxes[i]]));
  const area = (list) => list.reduce((s, r) => s + r.width * r.height, 0);
  const grid = new Map();
  const CELL = 64;
  boxes.forEach((b, i) => {
    for (let gx = Math.floor(b.left / CELL); gx <= Math.floor(b.right / CELL); gx += 1)
      for (let gy = Math.floor(b.top / CELL); gy <= Math.floor(b.bottom / CELL); gy += 1) {
        const k = `${gx},${gy}`;
        if (!grid.has(k)) grid.set(k, []);
        grid.get(k).push(i);
      }
  });
  // Intentional overlap: an avatar stack or overlapping chips pull each later sibling back with a negative margin.
  // Walk both leaves up to the children of their common ancestor, sum the negative margins facing each other
  // (later box: left/top; earlier box: right/bottom), and skip the pair when they account for the overlap.
  const negPull = (e, stop, sides) => {
    let px = 0;
    for (let n = e; n && n !== stop; n = n.parentElement) for (const side of sides) px += Math.min(0, parseFloat(cs(n)[side]) || 0);
    return -px;
  };
  const marginOverlap = (first, second, bi, bj) => {
    let lca = first.parentElement;
    while (lca && !lca.contains(second)) lca = lca.parentElement;
    if (!lca) return false;
    const w = Math.min(bi.right, bj.right) - Math.max(bi.left, bj.left);
    const h = Math.min(bi.bottom, bj.bottom) - Math.max(bi.top, bj.top);
    const pullX = negPull(second, lca, ['marginLeft']) + negPull(first, lca, ['marginRight']) + negPull(second, lca, ['marginRight']) + negPull(first, lca, ['marginLeft']);
    const pullY = negPull(second, lca, ['marginTop']) + negPull(first, lca, ['marginBottom']);
    return (pullX > 0 && pullX >= w - 1) || (pullY > 0 && pullY >= h - 1);
  };
  const pairs = new Set();
  for (const idx of grid.values()) {
    for (let a = 0; a < idx.length; a += 1)
      for (let b = a + 1; b < idx.length; b += 1) {
        const i = idx[a];
        const j = idx[b];
        const pk = `${i}:${j}`;
        if (pairs.has(pk)) continue;
        pairs.add(pk);
        if (leaves[i].contains(leaves[j]) || leaves[j].contains(leaves[i])) continue;
        let shared = 0;
        for (const A of parts[i])
          for (const B of parts[j]) {
            const w = Math.min(A.right, B.right) - Math.max(A.left, B.left);
            const h = Math.min(A.bottom, B.bottom) - Math.max(A.top, B.top);
            if (w > 0 && h > 0) shared += w * h;
          }
        if (shared <= 0 || marginOverlap(leaves[i], leaves[j], boxes[i], boxes[j])) continue;
        const share = shared / Math.max(1, Math.min(area(parts[i]), area(parts[j])));
        if (share > 0.1) add('ELEMENT_OVERLAP', leaves[j], `overlaps ${kit.cssPath(leaves[i])} by ${Math.round(share * 100)}% of the smaller box`);
      }
  }

  // ---- target size -----------------------------------------------------------------------------------------
  const TARGET = 'a[href], button, input:not([type="hidden"]), select, textarea, summary, [role="button"], [role="link"], [role="tab"], [role="menuitem"], [role="checkbox"], [role="radio"], [role="switch"], [role="option"], [onclick]';
  const inSentence = (el) => {
    if (cs(el).display !== 'inline') return false;
    const p = el.parentElement;
    if (!p) return false;
    const rest = Array.from(p.childNodes)
      .filter((n) => n !== el)
      .map((n) => n.textContent ?? '')
      .join('')
      .trim();
    return rest.length > 0;
  };
  const targets = all.filter((el) => el.matches(TARGET) && !el.matches(':disabled') && !el.parentElement?.closest(TARGET));
  const tinfo = targets.map((el) => {
    const r = el.getBoundingClientRect();
    const uaControl = el.localName === 'input' && /^(?:checkbox|radio)$/.test(el.type) && cs(el).appearance === 'auto';
    return { el, r, cx: r.left + r.width / 2, cy: r.top + r.height / 2, exempt: uaControl || inSentence(el) };
  });
  const distToRect = (x, y, r) => Math.hypot(Math.max(r.left - x, 0, x - r.right), Math.max(r.top - y, 0, y - r.bottom));
  const small = (t, min) => t.r.width < min - 0.5 || t.r.height < min - 0.5;
  for (const t of tinfo) {
    if (t.exempt || !small(t, 24)) continue;
    const crowded = tinfo.some((o) => {
      if (o === t || o.exempt) return false;
      return small(o, 24) ? Math.hypot(o.cx - t.cx, o.cy - t.cy) < 24 : distToRect(t.cx, t.cy, o.r) < 12;
    });
    if (crowded) add('TARGET_SIZE_MIN', t.el, `target ${Math.round(t.r.width)}x${Math.round(t.r.height)} px, under 24x24 px without 24 px spacing`);
  }
  if (opts.width <= 480) {
    for (const t of tinfo) {
      if (t.exempt || !small(t, 44)) continue;
      add('TOUCH_TARGET_SMALL', t.el, `touch target ${Math.round(t.r.width)}x${Math.round(t.r.height)} px at ${opts.width} px wide, under 44x44 px`);
    }
  }

  // ---- typography ------------------------------------------------------------------------------------------
  const unquote = (v) => v.trim().replace(/^["']|["']$/g, '');
  const failed = new Set();
  if (document.fonts) for (const f of document.fonts) if (f.status === 'error') failed.add(unquote(f.family).toLowerCase());
  if (failed.size) {
    for (const el of all) {
      if (!ownText(el)) continue;
      const first = unquote(cs(el).fontFamily.split(',')[0] ?? '').toLowerCase();
      if (failed.has(first)) add('FONT_FALLBACK', el, `web font "${first}" failed to load; text renders in a fallback family`);
    }
  }
  let prev = 0;
  for (const h of document.body.querySelectorAll('h1, h2, h3, h4, h5, h6, [role="heading"]')) {
    if (!isVisible(h)) continue;
    const level = /^h[1-6]$/.test(h.localName) ? Number(h.localName[1]) : Number(h.getAttribute('aria-level')) || 2;
    if (prev && level > prev + 1) add('HEADING_ORDER', h, `h${level} follows h${prev} (skips ${level - prev - 1} level${level - prev > 2 ? 's' : ''}) ${snippet(h.textContent ?? '')}`);
    prev = level;
  }

  // ---- images ----------------------------------------------------------------------------------------------
  for (const img of document.body.querySelectorAll('img')) {
    if (cs(img).display === 'none' || img.closest('[hidden], template')) continue;
    const src = img.currentSrc || img.getAttribute('src') || '';
    if (!src || (img.loading === 'lazy' && !img.complete)) continue;
    if (img.complete && img.naturalWidth === 0) add('BROKEN_IMAGE', img, `image failed to load: ${src.slice(0, 120)}`);
  }
  return { rows, capped, darkPage, kit: true };
}

/**
 * In-page: pointer-cursor elements with no native or ARIA interactivity, stored on window for the CDP lookup.
 * @param {number} max - Candidate cap.
 * @returns {{chains: number[][], info: Array<{selector: string, rect: object, text: string}>, more: number}} Candidates.
 */
function deadAffordanceCandidates(max) {
  const kit = window.__siteAudit;
  const ROLES = /^(?:button|link|tab|menuitem|menuitemcheckbox|menuitemradio|option|checkbox|radio|switch|slider|combobox|treeitem|gridcell)$/;
  const nodes = [];
  const index = new Map();
  const idOf = (n) => {
    if (!index.has(n)) {
      index.set(n, nodes.length);
      nodes.push(n);
    }
    return index.get(n);
  };
  const CONTROL = 'a[href], button, [role="button"], [role="link"]';
  // Stretched-link card: a link or button inside the box whose positioned ::before/::after spans the card, so a
  // click anywhere on it lands on the control.
  const stretched = (el) =>
    Array.from(el.querySelectorAll(CONTROL)).some((c) =>
      ['::before', '::after'].some((w) => {
        const ps = getComputedStyle(c, w);
        return ps.content !== 'none' && ps.content !== 'normal' && (ps.position === 'absolute' || ps.position === 'fixed');
      })
    );
  // Whatever really receives a click at the box centre: a control painted over it (an overlay link) counts.
  const hitsControl = (r) => {
    const x = r.left + r.width / 2;
    const y = r.top + r.height / 2;
    if (x < 0 || y < 0 || x >= window.innerWidth || y >= window.innerHeight) return false;
    const hit = document.elementFromPoint(x, y);
    return Boolean(hit && hit.closest(CONTROL));
  };
  const out = { chains: [], info: [], more: 0 };
  for (const el of document.body.querySelectorAll('*')) {
    if (el.closest('a[href], button, label, summary, select, input, textarea, option, svg, [contenteditable="true"], [contenteditable=""]')) continue;
    if (ROLES.test(el.getAttribute('role') ?? '') || el.closest('[aria-hidden="true"], [hidden], [inert]')) continue;
    const s = getComputedStyle(el);
    if (s.cursor !== 'pointer' || s.display === 'none' || s.visibility !== 'visible') continue;
    if (el.parentElement && getComputedStyle(el.parentElement).cursor === 'pointer') continue;
    const r = el.getBoundingClientRect();
    if (r.width < 2 || r.height < 2) continue;
    if (stretched(el) || hitsControl(r)) continue;
    if (out.chains.length >= max) {
      out.more += 1;
      continue;
    }
    let inline = false;
    const chain = [];
    for (let n = el; n && n !== document.documentElement; n = n.parentElement) {
      if (typeof n.onclick === 'function' || typeof n.onmousedown === 'function' || typeof n.onpointerdown === 'function') inline = true;
      chain.push(idOf(n));
    }
    if (inline) continue;
    out.chains.push(chain);
    out.info.push({
      selector: kit ? kit.cssPath(el) : el.localName,
      rect: { x: Math.round(r.x + scrollX), y: Math.round(r.y + scrollY), w: Math.round(r.width), h: Math.round(r.height) },
      text: (el.textContent ?? '').replace(/\s+/g, ' ').trim().slice(0, 60),
    });
  }
  Object.defineProperty(window, '__saDeadNodes', { value: nodes, configurable: true, enumerable: false, writable: true });
  return out;
}

/**
 * In-page: record the unfocused look of every focusable element (and its parent, for focus-within styling).
 * @returns {number} Focusables recorded.
 */
function snapFocusables() {
  const look = (el) => {
    if (!el) return '';
    const s = getComputedStyle(el);
    const b = getComputedStyle(el, '::before');
    const a = getComputedStyle(el, '::after');
    return [
      s.outlineStyle, s.outlineWidth, s.outlineColor, s.boxShadow, s.borderTopColor, s.borderBottomColor, s.borderTopWidth, s.borderBottomWidth,
      s.backgroundColor, s.backgroundImage, s.color, s.textDecorationLine, s.textDecorationThickness, s.transform, s.opacity,
      b.content, b.backgroundColor, b.opacity, b.boxShadow, b.borderBottomColor, a.content, a.backgroundColor, a.opacity, a.boxShadow, a.borderBottomColor,
    ].join('|');
  };
  const snap = new WeakMap();
  const els = document.querySelectorAll('a[href], area[href], button, input, select, textarea, summary, iframe, [tabindex], [contenteditable=""], [contenteditable="true"]');
  for (const el of els) snap.set(el, [look(el), look(el.parentElement)]);
  Object.defineProperty(window, '__saFocus', { value: { snap, look, visited: new Set() }, configurable: true, enumerable: false, writable: true });
  return els.length;
}

/**
 * In-page: inspect the focused element for a visible indicator.
 * @returns {{done: boolean, repeat?: boolean, missing?: boolean, selector?: string, rect?: object, name?: string}} Verdict.
 */
function inspectFocus() {
  const st = window.__saFocus;
  const el = document.activeElement;
  if (!st || !el || el === document.body || el === document.documentElement) return { done: true };
  if (st.visited.has(el)) return { done: true, repeat: true };
  st.visited.add(el);
  if (el.localName === 'iframe') return { done: false, missing: false };
  // A focus style applied through a CSS transition still reads as its start value right after the Tab: jump the
  // element's (and its pseudo-elements' and parent's) transitions to their end before comparing.
  const running = [...el.getAnimations({ subtree: true }), ...(el.parentElement ? el.parentElement.getAnimations() : [])];
  for (const a of running) {
    if (typeof CSSTransition === 'function' && a instanceof CSSTransition) {
      try {
        a.finish();
      } catch {
        // A transition with an infinite end cannot be finished; it keeps its current value.
      }
    }
  }
  const r = el.getBoundingClientRect();
  const kit = window.__siteAudit;
  const s = getComputedStyle(el);
  const before = st.snap.get(el);
  const outline = s.outlineStyle !== 'none' && parseFloat(s.outlineWidth) > 0 && (kit ? kit.color.parseColor(s.outlineColor)[3] > 0.1 : true);
  const changed = before ? before[0] !== st.look(el) || before[1] !== st.look(el.parentElement) : true;
  const hidden = r.width < 2 || r.height < 2 || s.visibility !== 'visible';
  return {
    done: false,
    missing: !outline && !changed && !hidden,
    selector: kit ? kit.cssPath(el) : el.localName,
    rect: { x: Math.round(r.x + scrollX), y: Math.round(r.y + scrollY), w: Math.round(r.width), h: Math.round(r.height) },
    name: (el.getAttribute('aria-label') || el.textContent || el.getAttribute('title') || el.getAttribute('name') || '').replace(/\s+/g, ' ').trim().slice(0, 60),
  };
}

/**
 * In-page snapshot of visible elements for the light/dark comparison. Dynamic regions (live regions, time,
 * media, [data-dynamic]) are masked. Keys are structural (child index path), stable across schemes.
 * @returns {Array<{key: string, selector: string, text: string, rect: {x: number, y: number, w: number, h: number}}>} Elements.
 */
function schemeSnapshot() {
  const kit = window.__siteAudit;
  const out = [];
  const SKIP = 'script, style, head, meta, link, title, noscript, template, [data-dynamic], time, [datetime], video, canvas, iframe, marquee, [aria-live], [role="timer"], [role="marquee"]';
  const walk = (el, key) => {
    if (out.length >= 5000 || el.matches(SKIP)) return;
    const s = getComputedStyle(el);
    if (s.display === 'none') return;
    const b = el.getBoundingClientRect();
    if (b.width > 0 && b.height > 0 && s.visibility !== 'hidden') {
      const text = Array.from(el.childNodes)
        .filter((n) => n.nodeType === 3)
        .map((n) => n.nodeValue)
        .join(' ')
        .replace(/\s+/g, ' ')
        .trim();
      const r1 = (v) => Math.round(v * 10) / 10;
      out.push({
        key,
        selector: kit ? kit.cssPath(el) : key,
        text,
        rect: { x: r1(b.x + scrollX), y: r1(b.y + scrollY), w: r1(b.width), h: r1(b.height) },
      });
    }
    Array.from(el.children).forEach((child, i) => walk(child, `${key}>${child.localName}:${i + 1}`));
  };
  if (document.body) walk(document.body, 'body');
  return out;
}

// ---------------------------------------------------------------------------------------------------------------
// Node-side analysis
// ---------------------------------------------------------------------------------------------------------------

/**
 * Compare a light and a dark snapshot of one page at one width.
 * - SCHEME_DOM_DELTA: own text present in one scheme only (up to `limit` each way), or the visible element count
 *   differing by more than 5%.
 * - SCHEME_LAYOUT_DELTA: elements whose size changes by more than 4 px with no size-changed descendant (the source
 *   of the shift, not everything it pushes); when nothing changes size, moved elements whose parent did not move.
 * @param {Array<{key: string, selector: string, text: string, rect: object}>} light - Light snapshot.
 * @param {Array<{key: string, selector: string, text: string, rect: object}>} dark - Dark snapshot.
 * @param {number} [limit] - Rows per kind.
 * @returns {{rows: Array<{code: string, selector: string, detail: string, rect: object|null}>, more: Record<string, number>}} Rows and counts left out.
 */
export function schemeDelta(light, dark, limit = 10) {
  const rows = [];
  const more = {};
  const push = (code, selector, detail, rect) => {
    const n = rows.filter((r) => r.code === code).length;
    if (n >= limit) {
      more[code] = (more[code] ?? 0) + 1;
      return;
    }
    rows.push({ code, selector, detail, rect: rect ?? null });
  };
  const textMap = (snap) => {
    const m = new Map();
    for (const e of snap) if (e.text && !m.has(e.text)) m.set(e.text, e);
    return m;
  };
  const lt = textMap(light);
  const dt = textMap(dark);
  for (const [t, e] of lt) if (!dt.has(t)) push('SCHEME_DOM_DELTA', e.selector, `text only in light: "${t.slice(0, 80)}"`, e.rect);
  for (const [t, e] of dt) if (!lt.has(t)) push('SCHEME_DOM_DELTA', e.selector, `text only in dark: "${t.slice(0, 80)}"`, e.rect);
  const a = light.length;
  const b = dark.length;
  if (Math.abs(a - b) / Math.max(a, b, 1) > 0.05)
    push('SCHEME_DOM_DELTA', 'body', `visible element count differs: light ${a}, dark ${b}`, null);
  const byKey = new Map(light.map((e) => [e.key, e]));
  const sized = [];
  const moved = [];
  for (const d of dark) {
    const l = byKey.get(d.key);
    if (!l) continue;
    const dw = Math.abs(l.rect.w - d.rect.w);
    const dh = Math.abs(l.rect.h - d.rect.h);
    const dp = Math.max(Math.abs(l.rect.x - d.rect.x), Math.abs(l.rect.y - d.rect.y));
    if (dw > 4 || dh > 4) sized.push({ d, l, dw, dh });
    else if (dp > 4) moved.push({ d, l, dp });
  }
  if (sized.length) {
    const keys = sized.map((s) => s.d.key);
    for (const s of sized) {
      if (keys.some((k) => k !== s.d.key && k.startsWith(`${s.d.key}>`))) continue;
      push(
        'SCHEME_LAYOUT_DELTA',
        s.d.selector,
        `box is ${s.l.rect.w}x${s.l.rect.h} px in light and ${s.d.rect.w}x${s.d.rect.h} px in dark`,
        s.d.rect
      );
    }
  } else if (moved.length) {
    const keys = new Set(moved.map((m) => m.d.key));
    for (const m of moved) {
      const parent = m.d.key.slice(0, m.d.key.lastIndexOf('>'));
      if (keys.has(parent)) continue;
      push('SCHEME_LAYOUT_DELTA', m.d.selector, `box moves ${m.dp.toFixed(1)} px between light and dark`, m.d.rect);
    }
  }
  return { rows, more };
}

/**
 * Pointer-cursor candidates with no click-type listener on themselves or any ancestor up to body
 * (CDP DOMDebugger.getEventListeners). A click-type listener on document or window (other than the audit kit's
 * own) may handle them by delegation, so the candidates are then counted in `delegated` instead of reported.
 * @param {import('playwright').Page} page - Settled page.
 * @returns {Promise<{rows: Array<{code: string, selector: string, detail: string, rect: object}>, skipped: string|null, more: number, delegated: number}>} Rows.
 */
async function deadAffordances(page) {
  const cand = await page.evaluate(deadAffordanceCandidates, DEAD_AFFORDANCE_MAX);
  if (!cand.chains.length) return { rows: [], skipped: null, more: cand.more, delegated: 0 };
  let cdp;
  try {
    cdp = await page.context().newCDPSession(page);
  } catch (error) {
    return { rows: [], skipped: `no CDP session (${String(error?.message ?? error).split('\n')[0].slice(0, 100)})`, more: cand.more, delegated: 0 };
  }
  const ownListener = (l) => AUDIT_LISTENER_RE.test(l.handler?.description ?? '');
  const clickListeners = async (objectId) => {
    const { listeners } = await cdp.send('DOMDebugger.getEventListeners', { objectId, depth: 0 });
    return listeners.filter((l) => CLICK_EVENTS.includes(l.type));
  };
  const live = new Map();
  const listens = async (i) => {
    if (live.has(i)) return live.get(i);
    const { result } = await cdp.send('Runtime.evaluate', { expression: `window.__saDeadNodes[${i}]`, objectGroup: 'sa-dead' });
    let hit = false;
    if (result?.objectId) {
      hit = (await clickListeners(result.objectId)).length > 0;
    }
    live.set(i, hit);
    return hit;
  };
  const rows = [];
  let delegated = false;
  try {
    for (const expression of ['document', 'window']) {
      const { result } = await cdp.send('Runtime.evaluate', { expression, objectGroup: 'sa-dead' });
      if (!result?.objectId) continue;
      if ((await clickListeners(result.objectId)).some((l) => !ownListener(l))) delegated = true;
    }
    if (delegated) return { rows: [], skipped: null, more: cand.more, delegated: cand.chains.length };
    for (let c = 0; c < cand.chains.length; c += 1) {
      let ok = false;
      for (const i of cand.chains[c]) {
        if (await listens(i)) {
          ok = true;
          break;
        }
      }
      if (!ok)
        rows.push({
          code: 'DEAD_AFFORDANCE',
          selector: cand.info[c].selector,
          detail: `cursor: pointer with no click handler, link or interactive role on the element or its ancestors: "${cand.info[c].text}"`,
          rect: cand.info[c].rect,
        });
    }
  } finally {
    await cdp.send('Runtime.releaseObjectGroup', { objectGroup: 'sa-dead' }).catch(() => {});
    await page.evaluate(() => delete window.__saDeadNodes).catch(() => {});
    await cdp.detach().catch(() => {});
  }
  return { rows, skipped: null, more: cand.more, delegated: 0 };
}

/**
 * Keyboard pass: Tab through the page (up to FOCUS_TAB_MAX stops or until focus cycles) and report focus stops
 * with no outline and no style change on the element or its parent.
 * @param {import('playwright').Page} page - Settled page.
 * @returns {Promise<{rows: Array<{code: string, selector: string, detail: string, rect: object}>, checked: number, focusables: number}>} Rows.
 */
async function focusPass(page) {
  const focusables = await page.evaluate(snapFocusables);
  const rows = [];
  let checked = 0;
  const limit = Math.min(FOCUS_TAB_MAX, focusables + 2);
  for (let i = 0; i < limit; i += 1) {
    await page.keyboard.press('Tab');
    const r = await page.evaluate(inspectFocus);
    if (r.done) {
      if (r.repeat) break;
      if (i > 0) break;
      continue;
    }
    checked += 1;
    if (r.missing)
      rows.push({
        code: 'FOCUS_RING_MISSING',
        selector: r.selector,
        detail: `keyboard focus shows no outline, shadow or style change: "${r.name}"`,
        rect: r.rect,
      });
  }
  await page.evaluate(() => {
    if (document.activeElement && document.activeElement !== document.body) document.activeElement.blur();
    window.scrollTo(0, 0);
    delete window.__saFocus;
  });
  return { rows, checked, focusables };
}

// ---------------------------------------------------------------------------------------------------------------
// Rows, evidence and state
// ---------------------------------------------------------------------------------------------------------------

/**
 * Build a probe row (CONTRACT.md § Probe rows, plus crop and source).
 * @param {string} code - Registry code.
 * @param {{url: string, viewport: number|null, scheme: string|null, selector: string, detail: string, rect: object|null, severity?: string}} f - Facts.
 * @returns {object} Row.
 */
export function makeRow(code, f) {
  const info = probeInfo(code);
  return {
    id: findingId(code, f.url, `${f.selector} ${f.detail}`),
    code,
    severity: f.severity ?? info.severity,
    class: info.class,
    url: f.url,
    viewport: f.viewport ?? null,
    scheme: f.scheme ?? null,
    selector: f.selector || 'html',
    detail: f.detail,
    rect: f.rect ?? null,
    crop: null,
    evidence: [],
    source: 'probe',
    at: new Date().toISOString(),
  };
}

/**
 * Take element crops (rect plus CROP_PAD, clamped to the document) for rows with a rect; every row also cites the
 * run's viewport shot. Identical rects share one file.
 * @param {import('playwright').Page} page - Page in the state the rows describe.
 * @param {object[]} rows - Rows (mutated: crop and evidence).
 * @param {{out: string, dir: string, shot: string|null}} where - Output root, crop directory relative to it, run shot.
 * @returns {Promise<number>} Crops written.
 */
async function attachEvidence(page, rows, where) {
  let made = 0;
  const byRect = new Map();
  const dims = await page
    .evaluate(() => ({ w: document.documentElement.scrollWidth, h: document.documentElement.scrollHeight }))
    .catch(() => null);
  for (const row of rows) {
    if (row.crop) continue;
    const r = row.rect;
    if (dims && r && r.w > 0 && r.h > 0 && made < CROP_LIMIT) {
      const x = Math.max(0, r.x - CROP_PAD);
      const y = Math.max(0, r.y - CROP_PAD);
      const width = Math.min(r.w + 2 * CROP_PAD, dims.w - x);
      const height = Math.min(r.h + 2 * CROP_PAD, dims.h - y, CROP_MAX_H);
      if (width >= 1 && height >= 1) {
        const key = `${x},${y},${width},${height}`;
        let rel = byRect.get(key);
        if (!rel) {
          rel = path.join('screenshots', PROBE_DIR, where.dir, `${row.code.toLowerCase()}-${made + 1}.png`);
          try {
            fs.mkdirSync(path.dirname(path.join(where.out, rel)), { recursive: true });
            await page.screenshot({ path: path.join(where.out, rel), clip: { x, y, width, height }, fullPage: true, animations: 'disabled', timeout: 15000 });
            made += 1;
            byRect.set(key, rel);
          } catch {
            rel = null;
          }
        }
        if (rel) row.crop = rel;
      }
    }
    row.evidence = [row.crop, where.shot].filter(Boolean);
  }
  return made;
}

/**
 * Remove this module's rows from probes.jsonl (fresh run), keeping rows other collectors wrote.
 * @param {string} file - probes.jsonl.
 * @returns {number} Rows removed.
 */
function dropOwnRows(file) {
  const rows = readJsonl(file);
  const kept = rows.filter((r) => r?.source !== 'probe');
  if (kept.length !== rows.length) writeJsonlAtomic(file, kept);
  return rows.length - kept.length;
}

// ---------------------------------------------------------------------------------------------------------------
// Main
// ---------------------------------------------------------------------------------------------------------------

/**
 * Probe subcommand entry.
 * @param {string[]} argv - Arguments after the subcommand.
 * @returns {Promise<number>} Exit code.
 */
export async function main(argv) {
  const opts = parseCli(argv, { options: OPTIONS });
  const viewports = parseViewportList(opts.viewports);
  const schemes = parseSchemeList(opts.schemes);
  const zoomPages = intFlag(opts.zoomPages, '--zoom-pages', DEFAULT_ZOOM_PAGES, 0);
  const maxRows = intFlag(opts.maxRows, '--max-rows', DEFAULT_MAX_ROWS, 1);
  const pageCap = Math.min(intFlag(opts.pages, '--pages', opts.maxPages, 1), opts.maxPages);
  if (!opts.out) throw new UsageError('--url or --out is required');
  const paths = prepareOut(opts.out);
  const run = readJson(paths.run, {}) ?? {};
  const url = opts.url ?? (run.url ? normalizeUrl(run.url) : null);
  if (!url) throw new UsageError('--url is required (state/run.json has no url)');
  const origin = new URL(url).origin;
  const stateFile = path.join(paths.state, 'probe.json');
  const prior = opts.resume ? readJson(stateFile, null) : null;

  const pagesState = readJson(paths.pages, null);
  const selection = pagesState
    ? choosePages(pagesState, { origin, cap: pageCap })
    : { pages: [{ url, listedStatus: null }], gaps: [] };
  if (!opts.resume) {
    dropOwnRows(paths.probes);
    fs.rmSync(path.join(paths.screenshots, PROBE_DIR), { recursive: true, force: true });
  }

  const axe = resolveAxe(process.cwd());
  const axeSource = axe.engine === 'axe-core' ? fs.readFileSync(axe.path, 'utf8') : null;
  const startedAt = new Date().toISOString();
  const state = {
    tool: 'probe',
    url,
    origin,
    startedAt: prior?.startedAt ?? startedAt,
    updatedAt: startedAt,
    source: pagesState ? 'pages.json' : 'url',
    viewports,
    schemes,
    zoomPages,
    maxRows,
    axe: {
      engine: axe.engine,
      status: axe.engine === 'axe-core' ? 'pending' : 'not run',
      path: axe.path,
      version: axe.version,
      reason: axe.reason,
      runs: prior?.axe?.runs ?? 0,
      errors: prior?.axe?.errors ?? 0,
    },
    pages: prior?.pages ?? [],
    done: prior?.done ?? [],
    gaps: [],
    counts: {},
  };
  const gapKeys = new Set();
  const addGap = (item, reason) => {
    const k = `${item}\0${reason}`;
    if (gapKeys.has(k)) return;
    gapKeys.add(k);
    state.gaps.push({ item, reason });
  };
  for (const g of prior?.gaps ?? []) addGap(g.item, g.reason);
  for (const g of selection.gaps) addGap(g.item, g.reason);
  if (axe.engine !== 'axe-core') addGap('axe-core', axe.reason);
  const done = new Set(state.done);
  const checkpoint = () => {
    state.done = [...done];
    state.updatedAt = new Date().toISOString();
    const counts = {};
    for (const r of readJsonl(paths.probes)) if (r?.source === 'probe') counts[r.code] = (counts[r.code] ?? 0) + 1;
    state.counts = counts;
    writeJsonAtomic(stateFile, state);
  };
  checkpoint();

  const limiter = createRateLimiter(opts.rate);
  const ctxOpts = { stubWrites: opts.stubWrites, allowThirdParty: opts.allowThirdParty, limiter, origin };
  const sinks = [];
  const contexts = new Map();
  const contextFor = async (browser, width, scheme) => {
    const key = `${width}|${scheme}`;
    if (!contexts.has(key)) {
      const made = await newContext(browser, { ...ctxOpts, width, scheme });
      await made.context.addInitScript({ content: CLS_SCRIPT });
      sinks.push(made.events);
      contexts.set(key, made);
    }
    return contexts.get(key);
  };
  const flush = () => {
    for (const s of sinks) flushRunEvents(opts.out, s, 'probe');
  };

  const browser = await launchBrowser();
  let loaded = 0;
  let attempted = 0;
  try {
    for (const [pageIndex, entry] of selection.pages.entries()) {
      const pageUrl = entry.url;
      const slug = pageSlug(pageUrl);
      let pageRec = state.pages.find((p) => p.url === pageUrl);
      if (!pageRec) {
        pageRec = { url: pageUrl, slug, status: null, finalUrl: null, runs: [], a11y: null, zoom: null };
        state.pages.push(pageRec);
      }
      const onceIds = new Set();
      let pageBroken = false;
      for (const [vi, width] of viewports.entries()) {
        const unit = `${pageUrl}|${width}`;
        if (opts.resume && done.has(unit)) {
          loaded += 1;
          continue;
        }
        if (pageBroken) {
          done.add(unit);
          continue;
        }
        const unitRows = [];
        const snapshots = {};
        for (const [si, scheme] of schemes.entries()) {
          attempted += 1;
          const firstRun = vi === 0 && si === 0;
          const runKey = `${width}-${scheme}`;
          const runRec = { viewport: width, scheme, status: null, rows: 0, settle: null, error: null };
          pageRec.runs = pageRec.runs.filter((r) => !(r.viewport === width && r.scheme === scheme));
          pageRec.runs.push(runRec);
          const { context, events } = await contextFor(browser, width, scheme);
          const page = await context.newPage();
          const consoleErrors = [];
          page.on('console', (msg) => {
            if (msg.type() === 'error') consoleErrors.push(msg.text());
          });
          page.on('pageerror', (err) => consoleErrors.push(`uncaught: ${String(err?.message ?? err)}`));
          const runRows = [];
          const emit = (code, f) => {
            const row = makeRow(code, { url: pageUrl, viewport: width, scheme, ...f });
            if (ONCE_PER_PAGE.has(code)) {
              if (onceIds.has(row.id)) return;
              onceIds.add(row.id);
            }
            runRows.push(row);
          };
          const capGap = (capped, label) => {
            for (const [code, n] of Object.entries(capped ?? {}))
              addGap(`${pageUrl} @${width} ${scheme} ${code}`, `${label}: ${n} more ${code} rows not recorded (cap of ${maxRows} per run; raise --max-rows)`);
          };
          const writesBefore = events.blockedWrites.length;
          const thirdBefore = events.thirdParty.length;
          try {
            let nav;
            try {
              nav = await gotoWithRetry(page, pageUrl);
            } catch (error) {
              const msg = String(error?.message ?? error).split('\n')[0].slice(0, 200);
              runRec.error = msg;
              addGap(`${pageUrl} @${width} ${scheme}`, `not probed: navigation failed (${msg})`);
              continue;
            }
            loaded += 1;
            const status = nav.response ? nav.response.status() : null;
            runRec.status = status;
            pageRec.status = status;
            const finalUrl = normalizeUrl(page.url()) ?? page.url();
            pageRec.finalUrl = finalUrl;
            if (finalUrl !== pageUrl)
              emit('REDIRECT', { selector: 'html', detail: `${pageUrl} redirects to ${finalUrl}`, rect: null });
            const errorPage = status !== null && status >= 400;
            if (!errorPage) runRec.settle = await settle(page);
            const shotRel = path.join('screenshots', PROBE_DIR, slug, `${runKey}.png`);
            let shot = null;
            try {
              fs.mkdirSync(path.dirname(path.join(opts.out, shotRel)), { recursive: true });
              await page.screenshot({ path: path.join(opts.out, shotRel), animations: 'disabled', timeout: 15000 });
              shot = shotRel;
            } catch (error) {
              addGap(`${pageUrl} @${width} ${scheme} viewport shot`, `screenshot failed (${String(error?.message ?? error).split('\n')[0].slice(0, 120)})`);
            }
            const where = { out: opts.out, dir: path.join(slug, runKey), shot };
            if (errorPage) {
              emit('HTTP_ERROR', { selector: 'html', detail: `HTTP ${status} for ${pageUrl}`, rect: null });
              addGap(pageUrl, `DOM, scheme and accessibility probes skipped: the page answered HTTP ${status}`);
              await attachEvidence(page, runRows, where);
              pageBroken = true;
              break;
            }

            // page-level
            const facts = await page.evaluate(pageFacts);
            const hs = await page.evaluate(hscrollFacts);
            if (hs.overflow)
              emit('PAGE_HSCROLL', {
                selector: hs.offender?.selector ?? 'html',
                detail: `page is ${hs.scrollWidth} px wide in a ${hs.viewport} px viewport${hs.offender ? `; widest offender ${hs.offender.selector} reaches ${hs.offender.right} px` : ''}`,
                rect: hs.offender?.rect ?? null,
              });
            if (facts.visibleChars < 50 && facts.media === 0)
              emit('EMPTY_PAGE', { selector: 'body', detail: `${facts.visibleChars} visible characters outside navigation, header, footer and aside, and no media or form`, rect: null });
            if (typeof facts.cls === 'number' && facts.cls > 0.1)
              emit('CLS_HIGH', { selector: 'html', detail: `cumulative layout shift ${facts.cls.toFixed(3)} during load (above 0.1)`, rect: null });
            else if (facts.cls === null) addGap(`${pageUrl} @${width} ${scheme} CLS`, 'layout-shift observer unavailable in this page');
            const blockedHere = events.blockedWrites.length > writesBefore;
            const thirdBlockedHere = events.thirdParty.length > thirdBefore;
            for (const msg of new Set(consoleErrors)) {
              if (NETWORK_ECHO_RE.test(msg)) continue;
              if (blockedHere && BLOCKED_ECHO_RE.test(msg)) {
                addGap(`${pageUrl} console`, `console error attributed to a blocked write, not reported: ${msg.slice(0, 120)}`);
                continue;
              }
              if (thirdBlockedHere && THIRD_PARTY_ECHO_RE.test(msg)) {
                addGap(
                  `${pageUrl} console`,
                  `console error possibly caused by a blocked analytics host, not reported (rerun with --allow-third-party to check): ${msg.slice(0, 120)}`
                );
                continue;
              }
              emit('CONSOLE_ERROR', { selector: 'html', detail: msg.slice(0, 240), rect: null });
            }

            // DOM
            const dom = await page.evaluate(domProbes, { width, scheme, maxPerCode: maxRows });
            if (!dom.kit) addGap(`${pageUrl} @${width} ${scheme} dom`, 'in-page kit missing: DOM probes not run');
            for (const r of dom.rows) emit(r.code, r);
            capGap(dom.capped, 'DOM probes');
            if (scheme === 'dark' && !dom.darkPage) runRec.darkRendered = false;
            const dead = await deadAffordances(page);
            if (dead.skipped) addGap(`${pageUrl} @${width} ${scheme} DEAD_AFFORDANCE`, `not checked: ${dead.skipped}`);
            if (dead.more) addGap(`${pageUrl} @${width} ${scheme} DEAD_AFFORDANCE`, `${dead.more} more pointer-cursor candidates not checked (cap of ${DEAD_AFFORDANCE_MAX})`);
            if (dead.delegated)
              addGap(
                `${pageUrl} @${width} ${scheme} DEAD_AFFORDANCE`,
                `${dead.delegated} pointer-cursor candidate${dead.delegated > 1 ? 's' : ''} not reported: no handler on the element or its ancestors, but a click listener on document or window may handle ${dead.delegated > 1 ? 'them' : 'it'} by delegation`
              );
            for (const r of dead.rows) emit(r.code, r);
            if (schemes.length > 1) snapshots[scheme] = await page.evaluate(schemeSnapshot);

            // axe-core (first viewport, each scheme)
            if (vi === 0) {
              if (axeSource) {
                try {
                  const res = await runAxe(page, axeSource);
                  state.axe.runs += 1;
                  state.axe.status = 'ran';
                  if (res.version && !state.axe.version) state.axe.version = res.version;
                  const perRule = {};
                  for (const v of res.violations) {
                    for (const n of v.nodes) {
                      perRule[v.id] = (perRule[v.id] ?? 0) + 1;
                      if (perRule[v.id] > maxRows) continue;
                      emit('AXE_VIOLATION', {
                        selector: n.selector || 'html',
                        detail: `${v.id} (${v.impact ?? 'unknown impact'}): ${v.help}${n.summary ? `; ${n.summary}` : ''}`,
                        rect: n.rect,
                        severity: AXE_IMPACT_SEVERITY[v.impact] ?? probeInfo('AXE_VIOLATION').severity,
                      });
                    }
                  }
                  for (const [rule, n] of Object.entries(perRule))
                    if (n > maxRows) addGap(`${pageUrl} @${width} ${scheme} axe ${rule}`, `${n - maxRows} more nodes not recorded (cap of ${maxRows})`);
                } catch (error) {
                  state.axe.errors += 1;
                  if (state.axe.status !== 'ran') state.axe.status = 'error';
                  addGap(`${pageUrl} @${width} ${scheme} axe`, `axe-core failed: ${String(error?.message ?? error).split('\n')[0].slice(0, 160)}`);
                }
              }
            }

            await attachEvidence(page, runRows, where);

            // keyboard focus
            const focus = await focusPass(page);
            for (const r of focus.rows) emit(r.code, r);
            if (focus.focusables > FOCUS_TAB_MAX)
              addGap(`${pageUrl} @${width} ${scheme} FOCUS_RING_MISSING`, `focus checked on the first ${FOCUS_TAB_MAX} Tab stops of ${focus.focusables} focusable elements`);

            // page-wide accessibility (first viewport, first scheme)
            if (firstRun) {
              const a11y = await page.evaluate(a11yFacts, { maxPerCode: maxRows });
              for (const r of a11y.rows) emit(r.code, r);
              capGap(a11y.capped, 'a11y probes');
              pageRec.a11y = { endless: a11y.endless.length, dialogs: a11y.dialogs.length, dialogsTested: 0, reducedMotion: null };
              await attachEvidence(page, runRows, where);
              if (a11y.endless.length) {
                try {
                  const still = await checkReducedMotion(browser, pageUrl, { width, ctxOpts, sinks });
                  pageRec.a11y.reducedMotion = still.length ? 'ignored' : 'honoured';
                  if (still.length)
                    emit('A11Y_REDUCED_MOTION', {
                      selector: still[0].selector,
                      detail: `${still.length} endless animation${still.length > 1 ? 's keep' : ' keeps'} running under prefers-reduced-motion: reduce (${still
                        .slice(0, 3)
                        .map((s) => s.selector)
                        .join(', ')})`,
                      rect: null,
                    });
                } catch (error) {
                  addGap(`${pageUrl} reduced motion`, `not checked: ${String(error?.message ?? error).split('\n')[0].slice(0, 160)}`);
                }
              }
              if (a11y.dialogs.length) {
                const dialogs = await testDialogs(page, pageUrl, a11y.dialogs);
                pageRec.a11y.dialogsTested = dialogs.tested;
                for (const r of dialogs.rows) emit(r.code, r);
                for (const g of dialogs.gaps) addGap(g.item, g.reason);
              }
              if (pageIndex < zoomPages) {
                try {
                  const zoom = await checkZoomReflow(browser, pageUrl, { ctxOpts, sinks });
                  pageRec.zoom = zoom.failures.length ? 'fails' : 'passes';
                  if (zoom.failures.length) {
                    const f = zoom.failures[zoom.failures.length - 1];
                    emit('A11Y_ZOOM_REFLOW', {
                      selector: f.offender?.selector ?? 'html',
                      detail: `horizontal scrolling at ${zoom.failures.map((x) => x.label).join(' and ')}: ${f.scrollWidth} px of content in ${f.width} px${f.offender ? `; widest offender ${f.offender.selector}` : ''}`,
                      rect: null,
                    });
                  }
                } catch (error) {
                  addGap(`${pageUrl} zoom reflow`, `not checked: ${String(error?.message ?? error).split('\n')[0].slice(0, 160)}`);
                }
              } else
                addGap(
                  `${pageUrl} zoom reflow`,
                  zoomPages === 0
                    ? 'not checked: reflow check disabled (--zoom-pages 0)'
                    : `not checked: reflow is tested on the first ${zoomPages} pages only (--zoom-pages ${zoomPages})`
                );
            }
            await attachEvidence(page, runRows, where);
          } finally {
            runRec.rows = runRows.length;
            unitRows.push(...runRows);
            await page.close().catch(() => {});
          }
        }
        if (snapshots.light && snapshots.dark) {
          const delta = schemeDelta(snapshots.light, snapshots.dark);
          const darkShot = path.join('screenshots', PROBE_DIR, slug, `${width}-dark.png`);
          for (const r of delta.rows) {
            const row = makeRow(r.code, { url: pageUrl, viewport: width, scheme: 'dark', ...r });
            row.evidence = fs.existsSync(path.join(opts.out, darkShot)) ? [darkShot] : [];
            unitRows.push(row);
          }
          for (const [code, n] of Object.entries(delta.more))
            addGap(`${pageUrl} @${width} ${code}`, `${n} more scheme differences not recorded (10 reported)`);
        } else if (schemes.length > 1 && !pageBroken) addGap(`${pageUrl} @${width} scheme delta`, 'not compared: the light or dark run did not complete');
        appendJsonl(paths.probes, unitRows);
        done.add(unit);
        flush();
        checkpoint();
      }
    }
  } finally {
    for (const { context } of contexts.values()) await context.close().catch(() => {});
    await browser.close().catch(() => {});
    flush();
    if (state.axe.status === 'pending') state.axe.status = 'not run';
    checkpoint();
  }
  const summary = {
    tool: 'probe',
    pages: selection.pages.length,
    runs: attempted,
    rows: Object.values(state.counts).reduce((a, b) => a + b, 0),
    axe: state.axe.status === 'ran' ? `ran (axe-core ${state.axe.version ?? 'unknown version'})` : `not run (${state.axe.engine === 'builtin' ? 'axe-core not installed' : state.axe.status})`,
    gaps: state.gaps.length,
    // Relative to the current directory only when the state file is inside it; an --out elsewhere stays absolute.
    state: (() => {
      const rel = path.relative(process.cwd(), stateFile);
      return rel && !rel.startsWith('..') && !path.isAbsolute(rel) ? rel : stateFile;
    })(),
  };
  process.stdout.write(`${JSON.stringify(summary)}\n`);
  if (selection.pages.length && loaded === 0) throw new GateError('no page could be loaded');
  return 0;
}

runCli(import.meta.url, main, USAGE);
