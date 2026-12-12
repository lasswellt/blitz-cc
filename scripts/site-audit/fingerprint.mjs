/**
 * site-audit fingerprint: component style signatures, clusters and design tokens.
 *
 * Every visible element of every page is given at most one role (button, link, card, h1 to h6, nav, footer, input,
 * badge, section). Each roled element gets a computed-style signature (font family, size, weight and line height,
 * colour, background, border, radius, shadow, padding, gap). The signature is hashed, and elements of one role that
 * share a hash form a cluster. The largest cluster of a role is its canonical style; every other cluster lists the
 * properties where it differs from the canonical one.
 *
 * The module also reads the :root custom properties and the distinct value sets used on each page (colours, font
 * sizes, spacings, radii, container widths), with counts, the pages using each value and the custom properties
 * whose value matches. Each cluster keeps up to --exemplars elements (url, selector, rect in document coordinates)
 * and a PNG crop of each under screenshots/crops/fingerprint/<role>/.
 *
 * Checkpoints: one row per page in state/fingerprint-pages.jsonl, and state/fingerprints.json rebuilt after every
 * page. --resume skips the pages already in the checkpoint.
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
  flushRunEvents,
  gotoWithRetry,
  launchBrowser,
  newContext,
  normalizeUrl,
  parseCli,
  prepareOut,
  readJson,
  readJsonl,
  runCli,
  settle,
  urlVerdict,
  writeJsonAtomic,
  writeJsonlAtomic,
} from './lib.mjs';

export const USAGE = `Usage: site-audit.sh fingerprint [--url <url>] [--out <dir>] [--pages a,b] [--width 1440] [--scheme light]
                           [--exemplars N] [--no-crops] [--max-elements N] [--rate <req/s>] [--stub-writes]
                           [--allow-third-party] [--max-pages N] [--resume]
  Groups elements by role, hashes a computed-style signature per element and clusters equal signatures.
  Also collects :root custom properties and the distinct colours, font sizes, spacings, radii and container widths.
  Pages: --pages (paths or same-origin URLs), else the crawled pages in state/pages.json, else --url.
  --url defaults to the url in state/run.json. --exemplars N (default 3) exemplars per cluster, each cropped to
  screenshots/crops/fingerprint/<role>/ unless --no-crops. --max-elements N (default 8000) elements scanned per page.
  Writes state/fingerprints.json; --resume skips pages already in state/fingerprint-pages.jsonl.`;

const OPTIONS = {
  pages: { type: 'string' },
  width: { type: 'string' },
  scheme: { type: 'string' },
  exemplars: { type: 'string' },
  'no-crops': { type: 'boolean' },
  'max-elements': { type: 'string' },
};

/** Roles in the order they are reported. An element gets the first role that matches (see classify in the page). */
export const ROLES = Object.freeze(['button', 'link', 'card', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'nav', 'footer', 'input', 'badge', 'section']);

/** Signature properties, in hash order. */
export const STYLE_PROPS = Object.freeze([
  'fontFamily',
  'fontSize',
  'fontWeight',
  'lineHeight',
  'color',
  'background',
  'border',
  'radius',
  'shadow',
  'padding',
  'gap',
]);

/** Value-set kinds under tokens. */
export const VALUE_KINDS = Object.freeze(['colors', 'fontSizes', 'spacings', 'radii', 'containerWidths']);

export const DEFAULT_WIDTH = 1440;
export const DEFAULT_EXEMPLARS = 3;
export const DEFAULT_MAX_ELEMENTS = 8000;
/** Crops are capped at this height in CSS px; taller elements are cut from the top. */
export const CROP_MAX_HEIGHT = 1200;
const CROP_PAD = 8;
const CROPS_SUBDIR = 'fingerprint';
const CHECKPOINT = 'fingerprint-pages.jsonl';

const errText = (err) => String(err?.message ?? err).split('\n')[0].slice(0, 200);

/**
 * Parse a positive integer flag.
 * @param {string|undefined} value - Flag value.
 * @param {string} flag - Flag name for the error.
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

/**
 * Hash of a style signature: sha256 over the role and the properties in STYLE_PROPS order, 10 hex.
 * @param {string} role - Role.
 * @param {Record<string, string>} style - Signature.
 * @returns {string} Hash.
 */
export function signatureHash(role, style) {
  const parts = [role, ...STYLE_PROPS.map((p) => `${p}=${style?.[p] ?? ''}`)];
  return createHash('sha256').update(parts.join('\0')).digest('hex').slice(0, 10);
}

/**
 * Resolve --pages into normalised same-origin URLs. Off-site or unparsable entries are usage errors.
 * @param {string} value - Comma-separated paths or URLs.
 * @param {string} origin - Target origin.
 * @returns {string[]} URLs in the given order, de-duplicated.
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
 * Pages to fingerprint from state/pages.json: same-origin rows with a status below 400 that do not redirect
 * elsewhere and are HTML when the content type is known, shallowest first. Everything else becomes a gap.
 * @param {{pages?: object[]}|null} pagesState - pages.json content.
 * @param {string} origin - Target origin.
 * @returns {{urls: string[], gaps: {item: string, reason: string}[]}} Selection, uncapped.
 */
export function pagesFromState(pagesState, origin) {
  const gaps = [];
  const urls = [];
  const seen = new Set();
  const rows = Array.isArray(pagesState?.pages) ? [...pagesState.pages] : [];
  rows.sort((a, b) => (a?.depth ?? 0) - (b?.depth ?? 0));
  for (const row of rows) {
    const url = normalizeUrl(row?.url ?? '');
    if (!url || seen.has(url)) continue;
    seen.add(url);
    if (new URL(url).origin !== origin) continue;
    const target = row.redirectedTo ? normalizeUrl(row.redirectedTo) : null;
    if (target && target !== url) continue;
    const status = Number(row.status);
    if (Number.isFinite(status) && status >= 400) {
      gaps.push({ item: url, reason: `not fingerprinted: HTTP ${status}` });
      continue;
    }
    if (row.contentType && !/html/i.test(row.contentType)) continue;
    urls.push(url);
  }
  return { urls, gaps };
}

/**
 * In-page collector (serialised into the page; uses window.__siteAudit). Scans up to cfg.maxElements elements in
 * document order and returns per element of a role its signature, selector and document rect, plus the page's value
 * sets and custom properties.
 * @param {{maxElements: number}} cfg - Limits.
 * @returns {object} Raw page facts.
 */
function collectInPage(cfg) {
  const kit = window.__siteAudit;
  const sx = window.scrollX;
  const sy = window.scrollY;
  const vw = window.innerWidth;
  const rootFont = parseFloat(getComputedStyle(document.documentElement).fontSize) || 16;
  const r2 = (n) => Math.round(n * 2) / 2;
  const fmtColor = (s) => {
    const c = kit.color.parseColor(s);
    if (!c) return String(s);
    const [r, g, b] = c.slice(0, 3).map((v) => Math.round(v));
    const a = Math.round((c[3] ?? 1) * 100) / 100;
    return a >= 1 ? `rgb(${r}, ${g}, ${b})` : `rgba(${r}, ${g}, ${b}, ${a})`;
  };
  const alphaOf = (s) => (kit.color.parseColor(s) ?? [0, 0, 0, 0])[3] ?? 0;
  const fmtLen = (s) => {
    const v = String(s ?? '').trim();
    if (/^-?[\d.]+px$/.test(v)) return `${r2(parseFloat(v))}px`;
    return v;
  };
  const px = (s) => parseFloat(s) || 0;
  const box = (a, b, c, d) => {
    if (a === b && b === c && c === d) return a;
    if (a === c && b === d) return `${a} ${b}`;
    if (b === d) return `${a} ${b} ${c}`;
    return `${a} ${b} ${c} ${d}`;
  };
  const family = (s) =>
    String(s)
      .split(',')
      .map((f) => f.trim().replace(/^["']|["']$/g, '').toLowerCase())
      .filter(Boolean)
      .join(', ');
  const COLOR_FN_RE = /(?:rgba?|hsla?|hwb|lab|lch|oklab|oklch|color)\([^()]*\)|#[0-9a-fA-F]{3,8}\b/g;
  const normColors = (s) => String(s).replace(COLOR_FN_RE, (m) => fmtColor(m));
  const sides = ['Top', 'Right', 'Bottom', 'Left'];

  const visibleBorders = (cs) =>
    sides.filter((s) => px(cs[`border${s}Width`]) > 0 && cs[`border${s}Style`] !== 'none' && cs[`border${s}Style`] !== 'hidden' && alphaOf(cs[`border${s}Color`]) > 0);
  const hasFill = (cs) => alphaOf(cs.backgroundColor) > 0 || /gradient\(|url\(/i.test(cs.backgroundImage);

  const gapOf = (cs) => {
    const rg = fmtLen(cs.rowGap === 'normal' ? '0px' : cs.rowGap);
    const cg = fmtLen(cs.columnGap === 'normal' ? '0px' : cs.columnGap);
    return rg === cg ? rg : `${rg} ${cg}`;
  };
  const signature = (cs) => {
    const borders = sides.map((s) =>
      visibleBorders(cs).includes(s) ? `${fmtLen(cs[`border${s}Width`])} ${cs[`border${s}Style`]} ${fmtColor(cs[`border${s}Color`])}` : 'none'
    );
    const corners = ['TopLeft', 'TopRight', 'BottomRight', 'BottomLeft'].map((c) => fmtLen(cs[`border${c}Radius`]));
    let background = alphaOf(cs.backgroundColor) > 0 ? fmtColor(cs.backgroundColor) : 'transparent';
    if (/gradient\(/i.test(cs.backgroundImage)) background += ` + ${normColors(cs.backgroundImage)}`;
    else if (/url\(/i.test(cs.backgroundImage)) background += ' + image';
    const flexOrGrid = /flex|grid/.test(cs.display);
    return {
      fontFamily: family(cs.fontFamily),
      fontSize: fmtLen(cs.fontSize),
      fontWeight: String(cs.fontWeight),
      lineHeight: fmtLen(cs.lineHeight),
      color: fmtColor(cs.color),
      background,
      border: box(...borders),
      radius: box(...corners),
      shadow: cs.boxShadow === 'none' ? 'none' : normColors(cs.boxShadow),
      padding: box(...sides.map((s) => fmtLen(cs[`padding${s}`]))),
      gap: flexOrGrid ? gapOf(cs) : 'n/a',
    };
  };

  const classTokens = (el) => (typeof el.className === 'string' ? el.className : el.getAttribute('class') || '').toLowerCase();
  const NON_TEXT_INPUTS = /^(hidden|submit|button|reset|image|checkbox|radio|range|color|file)$/;
  const BUTTON_INPUTS = /^(submit|button|reset|image)$/;
  const textLen = (el) => (el.textContent || '').replace(/\s+/g, ' ').trim().length;

  const classify = (el, cs, rect) => {
    const tag = el.localName;
    const role = (el.getAttribute('role') || '').toLowerCase();
    if (/^h[1-6]$/.test(tag)) return tag;
    if (tag === 'nav' || role === 'navigation') return 'nav';
    if (role === 'contentinfo' || (tag === 'footer' && !el.parentElement?.closest('article, section, aside, nav'))) return 'footer';
    if (tag === 'textarea' || tag === 'select') return 'input';
    if (tag === 'input') {
      const type = (el.getAttribute('type') || 'text').toLowerCase();
      if (BUTTON_INPUTS.test(type)) return 'button';
      return NON_TEXT_INPUTS.test(type) ? null : 'input';
    }
    if (tag === 'button' || role === 'button') return 'button';
    const buttonLike =
      (hasFill(cs) || visibleBorders(cs).length === 4) &&
      px(cs.paddingLeft) + px(cs.paddingRight) >= 8 &&
      rect.height <= 96 &&
      textLen(el) > 0 &&
      textLen(el) <= 60;
    if (tag === 'a' && el.hasAttribute('href') && buttonLike) return 'button';
    const cls = classTokens(el);
    const short = textLen(el) > 0 && textLen(el) <= 32 && rect.height <= 40;
    if (short && /(^|[\s_-])(badge|chip|pill|tag)s?($|[\s_-])/.test(cls)) return 'badge';
    if (
      short &&
      /^(span|small|em|strong|mark|b|i|sup|div|li)$/.test(tag) &&
      hasFill(cs) &&
      px(cs.borderTopLeftRadius) > 0 &&
      el.children.length === 0
    )
      return 'badge';
    const decorated = hasFill(cs) || visibleBorders(cs).length > 0 || cs.boxShadow !== 'none';
    if (
      tag === 'article' ||
      /(^|[\s_-])card($|[\s_-])/.test(cls) ||
      (decorated && px(cs.borderTopLeftRadius) > 0 && el.children.length >= 1 && rect.width >= 120 && rect.height >= 80 && rect.width <= vw * 0.9)
    )
      return 'card';
    if (tag === 'a' && el.hasAttribute('href')) return 'link';
    if (tag === 'section' || role === 'region') return 'section';
    if (/^(div|aside|header)$/.test(tag) && el.parentElement?.localName === 'main' && el.children.length > 0) return 'section';
    return null;
  };

  const values = { colors: {}, fontSizes: {}, spacings: {}, radii: {}, containerWidths: {} };
  const bump = (kind, value, use) => {
    if (!value) return;
    const row = (values[kind][value] ??= { count: 0 });
    row.count += 1;
    if (use) row[use] = (row[use] ?? 0) + 1;
  };
  const hasOwnText = (el) => Array.from(el.childNodes).some((n) => n.nodeType === 3 && n.textContent.trim());

  const all = document.body ? document.body.querySelectorAll('*') : [];
  const elements = [];
  let scanned = 0;
  for (const el of all) {
    if (scanned >= cfg.maxElements) break;
    if (/^(script|style|noscript|template|svg|path|g|defs|symbol|use|br|wbr|meta|link)$/.test(el.localName)) continue;
    const cs = getComputedStyle(el);
    if (cs.display === 'none' || cs.visibility === 'hidden' || cs.visibility === 'collapse' || Number(cs.opacity) === 0) continue;
    const rect = el.getBoundingClientRect();
    if (rect.width < 1 || rect.height < 1) continue;
    scanned += 1;

    if (hasOwnText(el)) {
      bump('colors', fmtColor(cs.color), 'text');
      bump('fontSizes', fmtLen(cs.fontSize));
    }
    if (alphaOf(cs.backgroundColor) > 0) bump('colors', fmtColor(cs.backgroundColor), 'background');
    for (const s of visibleBorders(cs)) bump('colors', fmtColor(cs[`border${s}Color`]), 'border');
    for (const s of sides) if (px(cs[`padding${s}`]) > 0) bump('spacings', fmtLen(cs[`padding${s}`]));
    for (const s of ['Top', 'Bottom']) if (px(cs[`margin${s}`]) > 0) bump('spacings', fmtLen(cs[`margin${s}`]));
    if (/flex|grid/.test(cs.display))
      for (const g of [cs.rowGap, cs.columnGap]) if (g !== 'normal' && px(g) > 0) bump('spacings', fmtLen(g));
    const corners = new Set(['TopLeft', 'TopRight', 'BottomRight', 'BottomLeft'].map((c) => cs[`border${c}Radius`]).filter((v) => px(v) > 0));
    for (const c of corners) bump('radii', fmtLen(c));
    if (cs.maxWidth !== 'none' && /^(block|flex|grid|flow-root)$/.test(cs.display) && rect.width >= 240) {
      const ml = px(cs.marginLeft);
      const mr = px(cs.marginRight);
      if (Math.abs(ml - mr) <= 1 && (ml > 0 || Math.abs(rect.width - px(cs.maxWidth)) <= 1)) bump('containerWidths', fmtLen(cs.maxWidth));
    }

    const role = classify(el, cs, rect);
    if (!role) continue;
    elements.push({
      role,
      style: signature(cs),
      selector: kit.cssPath(el),
      text: (el.innerText || el.getAttribute('aria-label') || el.getAttribute('placeholder') || el.value || '').replace(/\s+/g, ' ').trim().slice(0, 60),
      rect: { x: r2(rect.left + sx), y: r2(rect.top + sy), w: r2(rect.width), h: r2(rect.height) },
    });
  }
  const truncated = all.length > 0 && scanned >= cfg.maxElements;

  const declared = new Map();
  const unreadable = [];
  const walk = (rules, media) => {
    for (const rule of rules) {
      if (rule.cssRules && !rule.selectorText) {
        walk(rule.cssRules, rule.conditionText || rule.media?.mediaText || media);
        continue;
      }
      if (!rule.style || !rule.selectorText) continue;
      const sels = rule.selectorText.split(',').map((s) => s.trim());
      if (!sels.some((s) => s === ':root' || s === 'html')) continue;
      for (let i = 0; i < rule.style.length; i += 1) {
        const name = rule.style[i];
        if (!name.startsWith('--')) continue;
        const list = declared.get(name) ?? [];
        list.push({ value: rule.style.getPropertyValue(name).trim(), media: media || null });
        declared.set(name, list);
      }
    }
  };
  for (const sheet of Array.from(document.styleSheets)) {
    try {
      walk(sheet.cssRules, sheet.media?.mediaText || null);
    } catch {
      unreadable.push(sheet.href || 'inline stylesheet');
    }
  }
  const rootCs = getComputedStyle(document.documentElement);
  const names = new Set(declared.keys());
  for (let i = 0; i < rootCs.length; i += 1) if (rootCs[i].startsWith('--')) names.add(rootCs[i]);
  const probe = document.createElement('div');
  probe.style.cssText = 'position:absolute;visibility:hidden;pointer-events:none;width:0;height:0';
  document.body?.appendChild(probe);
  const customProps = [];
  for (const name of [...names].sort()) {
    const value = rootCs.getPropertyValue(name).trim();
    let colorValue = null;
    let pxValue = null;
    if (value && !/var\(/.test(value)) {
      if (/^-?[\d.]+(px|rem|em)$/.test(value)) {
        const n = parseFloat(value);
        pxValue = `${r2(value.endsWith('px') ? n : n * rootFont)}px`;
      } else if (/^(#|rgb|hsl|hwb|lab|lch|oklab|oklch|color\()/i.test(value) || /^[a-z]+$/i.test(value)) {
        probe.style.color = '';
        probe.style.color = value;
        if (probe.style.color) colorValue = fmtColor(getComputedStyle(probe).color);
      }
    }
    customProps.push({ name, value, color: colorValue, px: pxValue, declared: declared.get(name) ?? [] });
  }
  probe.remove();
  return { title: document.title, scanned, truncated, total: all.length, elements, values, customProps, unreadable };
}

/**
 * Reduce one page's raw facts to its checkpoint row: signatures grouped by role and hash with counts, the
 * elements of each kept for exemplar choice, value sets and custom properties.
 * @param {string} url - Page URL.
 * @param {object} raw - collectInPage result.
 * @returns {{signatures: Record<string, {role: string, hash: string, style: object, count: number, members: object[]}>}} Grouped signatures.
 */
export function groupSignatures(url, raw) {
  const signatures = {};
  for (const el of raw.elements ?? []) {
    const hash = signatureHash(el.role, el.style);
    const key = `${el.role}:${hash}`;
    const sig = (signatures[key] ??= { role: el.role, hash, style: el.style, count: 0, members: [] });
    sig.count += 1;
    sig.members.push({ url, selector: el.selector, text: el.text, rect: el.rect });
  }
  return { signatures };
}

/**
 * Canonical cluster of a role: most elements, then most pages, then the smaller hash.
 * @param {object[]} list - Clusters of one role.
 * @returns {object} Canonical cluster.
 */
function canonicalOf(list) {
  return [...list].sort((a, b) => b.count - a.count || b.pages.length - a.pages.length || a.hash.localeCompare(b.hash))[0];
}

/**
 * Build state/fingerprints.json from the checkpoint rows. Pure: same rows, same output (apart from updatedAt).
 * @param {object[]} rows - fingerprint-pages.jsonl rows.
 * @param {{url: string, origin: string, width: number, scheme: string, startedAt: string, exemplars: number, gaps?: object[]}} meta - Run facts.
 * @returns {object} fingerprints.json content.
 */
export function aggregate(rows, meta) {
  const byKey = new Map();
  const pageRows = [];
  const gaps = [...(meta.gaps ?? [])];
  const valueSets = Object.fromEntries(VALUE_KINDS.map((k) => [k, new Map()]));
  const props = new Map();
  for (const row of rows) {
    pageRows.push({
      url: row.url,
      status: row.status ?? null,
      title: row.title ?? null,
      scanned: row.scanned ?? 0,
      elements: Object.values(row.signatures ?? {}).reduce((n, s) => n + s.count, 0),
      roles: Object.values(row.signatures ?? {}).reduce((acc, s) => ({ ...acc, [s.role]: (acc[s.role] ?? 0) + s.count }), {}),
      error: row.error ?? null,
    });
    for (const g of row.gaps ?? []) gaps.push(g);
    if (row.error) continue;
    for (const sig of Object.values(row.signatures ?? {})) {
      const key = `${sig.role}:${sig.hash}`;
      const c = byKey.get(key) ?? { role: sig.role, hash: sig.hash, style: sig.style, count: 0, pages: [], exemplars: [] };
      c.count += sig.count;
      if (!c.pages.includes(row.url)) c.pages.push(row.url);
      byKey.set(key, c);
    }
    for (const ex of row.exemplars ?? []) {
      const c = byKey.get(`${ex.role}:${ex.hash}`);
      if (c && c.exemplars.length < meta.exemplars) {
        const { role: _r, hash: _h, ...rest } = ex;
        c.exemplars.push(rest);
      }
    }
    for (const kind of VALUE_KINDS)
      for (const [value, v] of Object.entries(row.values?.[kind] ?? {})) {
        const e = valueSets[kind].get(value) ?? { value, count: 0, pages: [] };
        e.count += v.count;
        for (const [k, n] of Object.entries(v)) if (k !== 'count') e[k] = (e[k] ?? 0) + n;
        if (!e.pages.includes(row.url)) e.pages.push(row.url);
        valueSets[kind].set(value, e);
      }
    for (const cp of row.customProps ?? []) {
      const p = props.get(cp.name) ?? { name: cp.name, values: [], pages: [] };
      let v = p.values.find((x) => x.value === cp.value);
      if (!v) {
        v = { value: cp.value, color: cp.color, px: cp.px, declared: cp.declared ?? [], pages: [] };
        p.values.push(v);
      }
      if (!v.pages.includes(row.url)) v.pages.push(row.url);
      if (!p.pages.includes(row.url)) p.pages.push(row.url);
      props.set(cp.name, p);
    }
  }

  const clusters = [];
  const roles = {};
  for (const role of ROLES) {
    const list = [...byKey.values()].filter((c) => c.role === role);
    if (!list.length) continue;
    const canon = canonicalOf(list);
    list.sort((a, b) => b.count - a.count || b.pages.length - a.pages.length || a.hash.localeCompare(b.hash));
    for (const c of list) {
      const diff = STYLE_PROPS.filter((p) => (c.style[p] ?? '') !== (canon.style[p] ?? '')).map((p) => ({
        prop: p,
        value: c.style[p] ?? '',
        canonical: canon.style[p] ?? '',
      }));
      clusters.push({
        id: `${role}-${c.hash}`,
        role,
        hash: c.hash,
        count: c.count,
        pages: c.pages,
        pageCount: c.pages.length,
        canonical: c === canon,
        style: c.style,
        diff,
        exemplars: c.exemplars,
      });
    }
    roles[role] = {
      elements: list.reduce((n, c) => n + c.count, 0),
      signatures: list.length,
      pages: [...new Set(list.flatMap((c) => c.pages))].length,
      canonical: `${role}-${canon.hash}`,
    };
  }

  const tokenColor = new Map();
  const tokenPx = new Map();
  for (const p of props.values())
    for (const v of p.values) {
      if (v.color) tokenColor.set(v.color, [...new Set([...(tokenColor.get(v.color) ?? []), p.name])]);
      if (v.px) tokenPx.set(v.px, [...new Set([...(tokenPx.get(v.px) ?? []), p.name])]);
    }
  const tokens = { customProperties: [...props.values()].sort((a, b) => a.name.localeCompare(b.name)) };
  for (const kind of VALUE_KINDS) {
    const lookup = kind === 'colors' ? tokenColor : tokenPx;
    tokens[kind] = [...valueSets[kind].values()]
      .map((e) => ({ ...e, tokens: lookup.get(e.value) ?? [] }))
      .sort((a, b) => b.count - a.count || a.value.localeCompare(b.value));
  }
  tokens.summary = Object.fromEntries([
    ['customProperties', tokens.customProperties.length],
    ...VALUE_KINDS.map((k) => [k, tokens[k].length]),
  ]);

  return {
    tool: 'site-audit fingerprint',
    url: meta.url,
    origin: meta.origin,
    width: meta.width,
    scheme: meta.scheme,
    styleProps: STYLE_PROPS,
    startedAt: meta.startedAt,
    updatedAt: new Date().toISOString(),
    pages: pageRows,
    roles,
    clusters,
    tokens,
    gaps,
  };
}

/**
 * Crop an element into a PNG: a full-page clip around its document rect, padded, clamped to the page and to
 * CROP_MAX_HEIGHT.
 * @param {import('playwright').Page} page - Settled page.
 * @param {{x: number, y: number, w: number, h: number}} rect - Document rect.
 * @param {string} file - Absolute PNG path.
 * @returns {Promise<{clipped: boolean}>} Whether the height was capped.
 */
async function cropElement(page, rect, file) {
  const doc = await page.evaluate(() => ({
    w: Math.max(document.documentElement.scrollWidth, document.body?.scrollWidth ?? 0),
    h: Math.max(document.documentElement.scrollHeight, document.body?.scrollHeight ?? 0),
  }));
  const x = Math.max(0, Math.floor(rect.x - CROP_PAD));
  const y = Math.max(0, Math.floor(rect.y - CROP_PAD));
  const width = Math.max(1, Math.min(doc.w - x, Math.ceil(rect.w + CROP_PAD * 2)));
  const full = Math.max(1, Math.min(doc.h - y, Math.ceil(rect.h + CROP_PAD * 2)));
  const height = Math.min(full, CROP_MAX_HEIGHT);
  fs.mkdirSync(path.dirname(file), { recursive: true });
  await page.screenshot({ path: file, fullPage: true, clip: { x, y, width, height }, animations: 'disabled', scale: 'css' });
  return { clipped: height < full };
}

/**
 * Entry point.
 * @param {string[]} argv - Arguments after the subcommand.
 * @returns {Promise<number>} Exit code.
 */
export async function main(argv) {
  const opts = parseCli(argv, { options: OPTIONS });
  const width = intFlag(opts.width, '--width', DEFAULT_WIDTH, 200);
  const scheme = opts.scheme ?? 'light';
  if (!SCHEMES.includes(scheme)) throw new UsageError(`--scheme must be one of ${SCHEMES.join(', ')}: ${scheme}`);
  const exemplars = intFlag(opts.exemplars, '--exemplars', DEFAULT_EXEMPLARS, 1);
  const maxElements = intFlag(opts.maxElements, '--max-elements', DEFAULT_MAX_ELEMENTS, 1);
  const crops = !opts.noCrops;
  if (!opts.out) throw new UsageError('--url or --out is required');
  const paths = prepareOut(opts.out);
  let target = opts.url;
  if (!target) {
    target = normalizeUrl(readJson(paths.run, {})?.url ?? '');
    if (!target) throw new UsageError('--url is required (state/run.json has no url)');
  }
  const origin = new URL(target).origin;

  let selection;
  if (opts.pages !== undefined) selection = { urls: parsePageList(opts.pages, origin), gaps: [] };
  else {
    const fromState = pagesFromState(readJson(paths.pages, null), origin);
    selection = fromState.urls.length ? fromState : { urls: [target], gaps: fromState.gaps };
  }
  const runGaps = [...selection.gaps];
  for (const url of selection.urls.splice(opts.maxPages))
    runGaps.push({ item: url, reason: `not fingerprinted: max-pages cap reached (${opts.maxPages})` });

  const checkpoint = path.join(paths.state, CHECKPOINT);
  const cropRoot = path.join(paths.crops, CROPS_SUBDIR);
  if (!opts.resume) {
    fs.rmSync(checkpoint, { force: true });
    fs.rmSync(cropRoot, { recursive: true, force: true });
  }
  const priorFp = opts.resume ? readJson(paths.fingerprints, null) : null;
  const startedAt = priorFp?.startedAt ?? new Date().toISOString();
  const rows = opts.resume
    ? readJsonl(checkpoint).filter((r) => r && r.url && r.width === width && r.scheme === scheme)
    : [];
  const done = new Set(rows.filter((r) => !r.error).map((r) => r.url));
  const keptRows = rows.filter((r) => !r.error || !selection.urls.includes(r.url));
  if (opts.resume && keptRows.length !== rows.length) writeJsonlAtomic(checkpoint, keptRows);
  rows.length = 0;
  rows.push(...keptRows);

  const exemplarCount = new Map();
  for (const r of rows)
    for (const ex of r.exemplars ?? []) exemplarCount.set(`${ex.role}:${ex.hash}`, (exemplarCount.get(`${ex.role}:${ex.hash}`) ?? 0) + 1);

  const meta = { url: target, origin, width, scheme, startedAt, exemplars };
  const save = () => writeJsonAtomic(paths.fingerprints, aggregate(rows, { ...meta, gaps: runGaps }));

  const limiter = createRateLimiter(opts.rate);
  const browser = await launchBrowser();
  let loaded = rows.filter((r) => !r.error).length;
  let attempted = 0;
  let ctx = null;
  try {
    ctx = await newContext(browser, {
      width,
      scheme,
      stubWrites: opts.stubWrites,
      allowThirdParty: opts.allowThirdParty,
      limiter,
      origin,
    });
    for (const url of selection.urls) {
      if (done.has(url)) continue;
      attempted += 1;
      const row = { url, width, scheme, status: null, title: null, scanned: 0, signatures: {}, values: {}, customProps: [], exemplars: [], gaps: [], at: null };
      const verdict = urlVerdict(url, { origin });
      if (!verdict.visit) {
        row.error = `skipped:${verdict.reason}`;
        row.gaps.push({ item: url, reason: `not fingerprinted: ${verdict.reason}` });
      } else {
        const page = await ctx.context.newPage();
        try {
          const { response } = await gotoWithRetry(page, url);
          row.status = response?.status() ?? null;
          if (row.status !== null && row.status >= 400) {
            row.error = `HTTP ${row.status}`;
            row.gaps.push({ item: url, reason: `not fingerprinted: HTTP ${row.status}` });
          } else {
            await settle(page);
            await page.evaluate(() => window.scrollTo(0, 0));
            const raw = await page.evaluate(collectInPage, { maxElements });
            row.title = raw.title;
            row.scanned = raw.scanned;
            row.values = raw.values;
            row.customProps = raw.customProps;
            if (raw.truncated)
              row.gaps.push({ item: url, reason: `--max-elements ${maxElements} reached: ${raw.total - raw.scanned} later element(s) not fingerprinted` });
            for (const href of raw.unreadable)
              row.gaps.push({ item: `${url} stylesheet ${href}`, reason: 'stylesheet rules unreadable (cross-origin); its :root declarations are known only through computed values' });
            const { signatures } = groupSignatures(url, raw);
            for (const [key, sig] of Object.entries(signatures)) {
              const have = exemplarCount.get(key) ?? 0;
              const member = sig.members[0];
              if (have < exemplars && member) {
                const ex = { role: sig.role, hash: sig.hash, url, selector: member.selector, text: member.text, rect: member.rect, viewport: width, scheme, crop: null };
                if (crops) {
                  const rel = path.join('screenshots', 'crops', CROPS_SUBDIR, sig.role, `${sig.hash}-${have + 1}.png`);
                  try {
                    const { clipped } = await cropElement(page, member.rect, path.join(paths.out, rel));
                    ex.crop = rel.split(path.sep).join('/');
                    if (clipped) ex.cropClipped = true;
                  } catch (err) {
                    ex.cropError = errText(err);
                    row.gaps.push({ item: `exemplar ${sig.role}-${sig.hash} ${url} ${member.selector}`, reason: `crop failed: ${errText(err)}` });
                  }
                }
                row.exemplars.push(ex);
                exemplarCount.set(key, have + 1);
              }
              row.signatures[key] = { role: sig.role, hash: sig.hash, style: sig.style, count: sig.count };
            }
            loaded += 1;
          }
        } catch (err) {
          row.error = errText(err);
          row.gaps.push({ item: url, reason: `not fingerprinted: ${errText(err)}` });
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
      flushRunEvents(paths.out, ctx.events, 'fingerprint');
      await ctx.context.close().catch(() => {});
    }
    await browser.close().catch(() => {});
  }
  save();
  const fp = readJson(paths.fingerprints, {});
  process.stdout.write(
    `${JSON.stringify({
      pages: loaded,
      attempted,
      clusters: fp.clusters?.length ?? 0,
      roles: Object.fromEntries(Object.entries(fp.roles ?? {}).map(([r, v]) => [r, v.signatures])),
      tokens: fp.tokens?.summary ?? {},
      gaps: fp.gaps?.length ?? 0,
      out: paths.fingerprints,
    })}\n`
  );
  if (loaded === 0) throw new GateError('no page could be fingerprinted');
  return 0;
}

runCli(import.meta.url, main, USAGE);
