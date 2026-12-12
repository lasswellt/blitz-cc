/**
 * site-audit sheet: contact sheets of the capture shots, rendered by Chromium (no image library).
 *
 * Reads screenshots/index.json (capture) and, when present, state/fingerprints.json (fingerprint). Each sheet is an
 * HTML document whose images are served to a guarded context from a private origin; it is screenshotted in slices of
 * --slice-height px (label strip included). A slice over --max-bytes or with an edge over --max-edge is retaken at
 * deviceScaleFactor 0.5, then split in halves until it fits; a slice that still does not fit becomes a gap.
 *
 * Sheet kinds (--kinds, default all):
 *   scheme      light | dark side by side, per page, at the desktop and the mobile width
 *   responsive  desktop | tablet | mobile side by side, per page (light, else dark)
 *   pages       page vs page per site section (first path segment), desktop light at half scale, 6 per sheet
 *   drift       per element role, the fingerprint clusters' exemplars side by side with their style diff
 *
 * Writes screenshots/sheets/<kind>/*.png, screenshots/index.md (every shot and sheet), visual-drift.html (out root)
 * and state/sheets.json (manifest, gaps, limits). --resume keeps sheets whose inputs did not change.
 *
 * Exit: 0 ok · 2 usage or refused --out · 3 Playwright or Chromium missing · 4 screenshots/index.json missing.
 */
import fs from 'node:fs';
import path from 'node:path';
import { createHash } from 'node:crypto';
import {
  GateError,
  UsageError,
  launchBrowser,
  newContext,
  parseCli,
  pngSize,
  prepareOut,
  readJson,
  runCli,
  writeFileAtomic,
  writeJsonAtomic,
} from './lib.mjs';

export const USAGE = `Usage: site-audit.sh sheet [--out <dir> | --url <url>] [--kinds scheme,responsive,pages,drift]
                     [--slice-height 1568] [--max-bytes 4194304] [--max-edge 7800] [--resume]
  Reads screenshots/index.json (run capture first) and state/fingerprints.json when present.
  Writes screenshots/sheets/<kind>/*.png, screenshots/index.md, visual-drift.html and state/sheets.json.`;

const OPTIONS = {
  kinds: { type: 'string' },
  'slice-height': { type: 'string' },
  'max-bytes': { type: 'string' },
  'max-edge': { type: 'string' },
};

export const KINDS = Object.freeze(['scheme', 'responsive', 'pages', 'drift']);
export const DEFAULT_SLICE_HEIGHT = 1568;
export const DEFAULT_MAX_BYTES = 4 * 1024 * 1024;
export const DEFAULT_MAX_EDGE = 7800;
export const HEADER_H = 40;
export const SHEETS_DIR = 'sheets';
const MIN_SLICE = 64;
const GAP = 16;
const PAGES_PER_SHEET = 6;
const PAGES_SCALE = 0.5;
const DRIFT_COL_W = 320;
const DRIFT_MAX_CLUSTERS = 8;
const SHEET_ORIGIN = 'http://sheet.site-audit.invalid';
const DESKTOP_PREF = [1440, 1920];
const MOBILE_PREF = [390, 375];

/** Escape text for HTML (page-derived text is untrusted). */
export const esc = (s) =>
  String(s ?? '')
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&#39;');

/**
 * Parse a bounded integer flag.
 * @param {string|undefined} value - Flag value.
 * @param {string} flag - Flag name.
 * @param {number} fallback - Default.
 * @param {number} min - Minimum.
 * @returns {number} Value.
 * @throws {UsageError} When not an integer >= min.
 */
function intFlag(value, flag, fallback, min) {
  if (value === undefined) return fallback;
  const n = Number(value);
  if (!Number.isInteger(n) || n < min) throw new UsageError(`${flag} must be an integer >= ${min}: ${value}`);
  return n;
}

/**
 * Parse --kinds.
 * @param {string|undefined} value - Comma-separated kinds.
 * @returns {string[]} Kinds (default all).
 * @throws {UsageError} For an unknown kind.
 */
export function parseKinds(value) {
  if (value === undefined) return [...KINDS];
  const out = [];
  for (const part of String(value).split(',')) {
    const k = part.trim().toLowerCase();
    if (!k) continue;
    if (!KINDS.includes(k)) throw new UsageError(`--kinds: unknown kind '${k}' (expected ${KINDS.join(', ')})`);
    if (!out.includes(k)) out.push(k);
  }
  if (!out.length) throw new UsageError('--kinds must list at least one kind');
  return out;
}

/**
 * Whether a PNG fits the limits.
 * @param {{bytes: number, width: number, height: number}} f - File facts.
 * @param {{maxBytes: number, maxEdge: number}} limits - Limits.
 * @returns {boolean} True when within all limits.
 */
export function withinLimits(f, limits) {
  return f.bytes <= limits.maxBytes && f.width <= limits.maxEdge && f.height <= limits.maxEdge;
}

/**
 * Site section of a page URL: the first path segment for deeper paths, 'top level' for single-segment paths and
 * the root.
 * @param {string} url - Page URL.
 * @returns {string} Section name.
 */
export function sectionOf(url) {
  let segs = [];
  try {
    segs = new URL(url).pathname.split('/').filter(Boolean);
  } catch {
    segs = [];
  }
  return segs.length > 1 ? `/${segs[0]}/*` : 'top level';
}

/**
 * Pick a width from those available: the first preferred one present, else the extreme one in the given direction.
 * @param {number[]} widths - Available widths.
 * @param {number[]} prefs - Preferred widths in order.
 * @param {'max'|'min'} fallback - Direction when none is present.
 * @param {(w: number) => boolean} [accept] - Range filter for the fallback.
 * @returns {number|null} Width.
 */
export function pickWidth(widths, prefs, fallback, accept = () => true) {
  for (const p of prefs) if (widths.includes(p)) return p;
  const pool = widths.filter(accept);
  if (!pool.length) return null;
  return fallback === 'max' ? Math.max(...pool) : Math.min(...pool);
}

/**
 * Normalise fingerprint clusters from state/fingerprints.json. Accepted shapes: {clusters: [...]} with a role on
 * each cluster, {clusters: {role: [...]}}, {roles: {role: {clusters: [...]}|[...]}} or {roles: [{role, clusters}]}.
 * Cluster fields read: id|hash|key, count|size|members.length|elements.length, pages (array or number),
 * style|props|styles|signature (object), exemplars|samples|exemplar, and on an exemplar url, selector,
 * crop|file|path|evidence[0], rect|bbox {x, y, w|width, h|height}, viewport|width, scheme.
 * @param {object|null} fp - Parsed fingerprints.json.
 * @returns {Array<{role: string, id: string, count: number, pages: number, style: Record<string, string>, exemplars: object[]}>} Clusters.
 */
export function normalizeClusters(fp) {
  if (!fp || typeof fp !== 'object') return [];
  const raw = [];
  const push = (role, list) => {
    if (Array.isArray(list)) for (const c of list) if (c && typeof c === 'object') raw.push({ role: c.role ?? role, c });
  };
  if (Array.isArray(fp.clusters)) push(null, fp.clusters);
  else if (fp.clusters && typeof fp.clusters === 'object')
    for (const [role, list] of Object.entries(fp.clusters)) push(role, Array.isArray(list) ? list : list?.clusters);
  if (Array.isArray(fp.roles)) for (const r of fp.roles) push(r?.role ?? r?.name ?? null, r?.clusters);
  else if (fp.roles && typeof fp.roles === 'object')
    for (const [role, v] of Object.entries(fp.roles)) push(role, Array.isArray(v) ? v : v?.clusters);
  const num = (v) => (Number.isFinite(Number(v)) ? Number(v) : null);
  return raw.map(({ role, c }, i) => {
    const styleSrc = [c.style, c.props, c.styles, c.signature].find((v) => v && typeof v === 'object') ?? {};
    const style = {};
    for (const [k, v] of Object.entries(styleSrc)) if (v === null || typeof v !== 'object') style[k] = String(v ?? '');
    const exRaw = c.exemplars ?? c.samples ?? (c.exemplar ? [c.exemplar] : []);
    const exemplars = (Array.isArray(exRaw) ? exRaw : [])
      .filter((e) => e && typeof e === 'object')
      .map((e) => {
        const r = e.rect ?? e.bbox ?? null;
        const rect =
          r && num(r.x) !== null && num(r.y) !== null
            ? { x: num(r.x), y: num(r.y), w: num(r.w ?? r.width) ?? 0, h: num(r.h ?? r.height) ?? 0 }
            : null;
        return {
          url: e.url ?? null,
          selector: e.selector ?? null,
          crop: e.crop ?? e.file ?? e.path ?? (Array.isArray(e.evidence) ? e.evidence[0] : null) ?? null,
          rect,
          width: num(e.viewport ?? e.width),
          scheme: e.scheme ?? null,
        };
      });
    const count =
      num(c.count) ??
      num(c.size) ??
      (Array.isArray(c.members) ? c.members.length : null) ??
      (Array.isArray(c.elements) ? c.elements.length : null) ??
      exemplars.length;
    const pages = Array.isArray(c.pages) ? c.pages.length : (num(c.pages) ?? 0);
    return { role: String(role ?? 'unknown'), id: String(c.id ?? c.hash ?? c.key ?? `c${i + 1}`), count, pages, style, exemplars };
  });
}

/**
 * Style differences of a cluster against the role's canonical (largest) cluster.
 * @param {Record<string, string>} style - Cluster style.
 * @param {Record<string, string>} canon - Canonical style.
 * @returns {Array<{prop: string, value: string, canonical: string}>} Differing properties.
 */
export function styleDiff(style, canon) {
  const keys = [...new Set([...Object.keys(canon), ...Object.keys(style)])].sort();
  return keys
    .filter((k) => (style[k] ?? '') !== (canon[k] ?? ''))
    .map((k) => ({ prop: k, value: style[k] ?? '', canonical: canon[k] ?? '' }));
}

/**
 * Signature of a sheet's inputs (paths, sizes, mtimes and the parameters), for --resume.
 * @param {string[]} files - Input files.
 * @param {object} params - Parameters that change the rendering.
 * @returns {string} Hex digest.
 */
function inputSig(files, params) {
  const h = createHash('sha256').update(JSON.stringify(params));
  for (const f of files) {
    try {
      const st = fs.statSync(f);
      h.update(`${f}|${st.size}|${st.mtimeMs}`);
    } catch {
      h.update(`${f}|missing`);
    }
  }
  return h.digest('hex').slice(0, 16);
}

/**
 * Chromium sheet renderer. Images are served from a private origin by a route on a guarded context (newContext, so
 * the write blocker is in place even though only local files are loaded). One page per device scale factor.
 */
class SheetRenderer {
  /**
   * @param {import('playwright').Browser} browser - Browser.
   * @param {{sliceHeight: number, maxBytes: number, maxEdge: number}} limits - Limits.
   * @param {string} root - Directory every served file must be inside.
   */
  constructor(browser, limits, root) {
    this.browser = browser;
    this.limits = limits;
    this.root = path.resolve(root);
    this.files = new Map();
    this.ids = new Map();
    this.pages = new Map();
    this.docs = new Map();
    this.contexts = [];
    this.offenders = [];
  }

  /**
   * URL under the private origin for a local file inside root.
   * @param {string} abs - Absolute file path.
   * @returns {string} URL.
   * @throws {Error} For a path outside root.
   */
  fileUrl(abs) {
    const real = path.resolve(abs);
    if (!real.startsWith(this.root + path.sep)) throw new Error(`refusing to serve a file outside --out: ${real}`);
    if (!this.ids.has(real)) {
      const id = `f${this.ids.size + 1}`;
      this.ids.set(real, id);
      this.files.set(id, real);
    }
    return `${SHEET_ORIGIN}/f/${this.ids.get(real)}.png`;
  }

  /**
   * Page for a device scale factor, created on first use.
   * @param {number} scale - deviceScaleFactor.
   * @returns {Promise<import('playwright').Page>} Page.
   */
  async page(scale) {
    if (this.pages.has(scale)) return this.pages.get(scale);
    const { context } = await newContext(this.browser, {
      width: 1440,
      scheme: 'light',
      quiet: true,
      contextOptions: { deviceScaleFactor: scale, isMobile: false, hasTouch: false },
    });
    this.contexts.push(context);
    await context.route(`${SHEET_ORIGIN}/**`, async (route) => {
      const u = new URL(route.request().url());
      if (u.pathname === '/doc')
        return route.fulfill({ status: 200, contentType: 'text/html; charset=utf-8', body: this.docs.get(scale) ?? '' });
      const m = /^\/f\/(f\d+)\.png$/.exec(u.pathname);
      const file = m ? this.files.get(m[1]) : null;
      if (!file || !fs.existsSync(file)) return route.fulfill({ status: 404, body: '' });
      return route.fulfill({ status: 200, contentType: 'image/png', body: fs.readFileSync(file) });
    });
    const page = await context.newPage();
    this.pages.set(scale, page);
    return page;
  }

  /**
   * Load a sheet document at a scale and wait until every image is decoded and painted.
   * @param {number} scale - deviceScaleFactor.
   * @param {string} html - Document.
   * @param {number} width - Sheet width in CSS px.
   * @returns {Promise<{page: import('playwright').Page, height: number}>} Page and content height.
   */
  async load(scale, html, width) {
    const page = await this.page(scale);
    this.docs.set(scale, html);
    await page.setViewportSize({ width, height: this.limits.sliceHeight });
    await page.goto(`${SHEET_ORIGIN}/doc`, { waitUntil: 'load', timeout: 60000 });
    const height = await page.evaluate(async () => {
      await Promise.all(Array.from(document.images).map((img) => img.decode().catch(() => null)));
      if (document.fonts?.ready) await document.fonts.ready;
      await new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(() => r(null))));
      return Math.ceil(document.getElementById('content').getBoundingClientRect().height);
    });
    return { page, height };
  }

  /**
   * Screenshot one window [y, y + h) of the loaded document with its label strip.
   * @param {import('playwright').Page} page - Loaded page.
   * @param {number} width - Sheet width.
   * @param {number} y - Content offset.
   * @param {number} h - Window height.
   * @param {string} label - Label strip text.
   * @param {string} file - Output PNG.
   * @param {number} scale - deviceScaleFactor (recorded).
   * @returns {Promise<{file: string, bytes: number, width: number, height: number, scale: number}>} Facts.
   */
  async shoot(page, width, y, h, label, file, scale) {
    await page.setViewportSize({ width, height: HEADER_H + h });
    await page.evaluate(
      ({ y, h, label }) => {
        document.getElementById('win').style.height = `${h}px`;
        document.getElementById('content').style.transform = `translateY(${-y}px)`;
        document.getElementById('lbl').textContent = label;
        return new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(() => r(null))));
      },
      { y, h, label }
    );
    fs.mkdirSync(path.dirname(file), { recursive: true });
    await page.screenshot({ path: file, type: 'png', clip: { x: 0, y: 0, width, height: HEADER_H + h } });
    return { file, bytes: fs.statSync(file).size, ...pngSize(file), scale };
  }

  /**
   * Render a sheet in slices, enforcing the limits (retry at 0.5 scale, then split in halves).
   * @param {{label: string, captions: {text: string, width: number}[], width: number, content: string}} spec - Sheet.
   * @param {string} outBase - Output path without the .s<i>.png suffix.
   * @returns {Promise<Array<{file: string, bytes: number, width: number, height: number, scale: number}>>} Files.
   */
  async render(spec, outBase) {
    const html = sheetDocument(spec);
    const loaded = new Map();
    const ensure = async (scale) => {
      if (!loaded.has(scale)) {
        loaded.set(scale, await this.load(scale, html, spec.width));
      }
      return loaded.get(scale);
    };
    const first = await ensure(1);
    const total = Math.max(1, first.height);
    const step = this.limits.sliceHeight - HEADER_H;
    const n = Math.ceil(total / step);
    const files = [];
    const emit = async (y, h, base, tag) => {
      let last = null;
      for (const scale of [1, 0.5]) {
        const { page } = await ensure(scale);
        last = await this.shoot(page, spec.width, y, h, `${spec.label} · ${tag}`, `${base}.png`, scale);
        if (withinLimits(last, this.limits)) return [last];
      }
      if (h / 2 < MIN_SLICE) {
        this.offenders.push(last);
        return [last];
      }
      fs.rmSync(`${base}.png`, { force: true });
      const h1 = Math.ceil(h / 2);
      return [
        ...(await emit(y, h1, `${base}a`, `${tag} (a)`)),
        ...(await emit(y + h1, h - h1, `${base}b`, `${tag} (b)`)),
      ];
    };
    for (let i = 0; i < n; i += 1) {
      const y = i * step;
      files.push(...(await emit(y, Math.min(step, total - y), `${outBase}.s${i + 1}`, `slice ${i + 1}/${n}`)));
    }
    return files;
  }

  /** Close every context. */
  async close() {
    for (const c of this.contexts) await c.close().catch(() => {});
  }
}

/**
 * Sheet document: a two-line label strip (sheet label, column captions) over a clipped window onto the content.
 * @param {{label: string, captions: {text: string, width: number}[], width: number, content: string}} spec - Sheet.
 * @returns {string} HTML.
 */
function sheetDocument(spec) {
  const caps = spec.captions
    .map((c) => `<span style="width:${c.width}px;flex:none;overflow:hidden;white-space:nowrap">${esc(c.text)}</span>`)
    .join('');
  return `<!doctype html><html><head><meta charset="utf-8"><style>
html,body{margin:0;padding:0;background:#fff;width:${spec.width}px;overflow:hidden}
#hd{height:${HEADER_H}px;background:#1f2328;color:#fff;font:12px/20px ui-monospace,Menlo,Consolas,monospace;box-sizing:border-box}
#lbl{height:20px;padding:0 6px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
#caps{height:20px;display:flex;gap:${GAP}px;color:#c9d1d9}
#win{overflow:hidden;position:relative}
#content{width:${spec.width}px;transform-origin:0 0}
img{display:block}
.cols{display:flex;gap:${GAP}px;align-items:flex-start}
.col{flex:none;background:#f6f8fa}
.drift{font:12px/1.4 system-ui,sans-serif;color:#1f2328}
.drift .card{flex:none;width:${DRIFT_COL_W}px;border:1px solid #d0d7de;padding:8px;box-sizing:border-box;background:#fff}
.drift .ex{width:100%;overflow:hidden;position:relative;background:repeating-conic-gradient(#eee 0 25%,#fff 0 50%) 0 0/16px 16px;margin-bottom:6px}
.drift table{border-collapse:collapse;width:100%;table-layout:fixed}
.drift td{border-top:1px solid #eaeef2;padding:2px 4px;vertical-align:top;word-break:break-all}
.drift td.k{width:38%;color:#57606a}
.drift tr.diff td{background:#fff8c5}
</style></head><body><div id="hd"><div id="lbl">${esc(spec.label)}</div><div id="caps">${caps}</div></div>
<div id="win"><div id="content">${spec.content}</div></div></body></html>`;
}

/**
 * Columns of shots side by side.
 * @param {Array<{caption: string, url: string, pngWidth: number, pngHeight: number}>} cols - Columns.
 * @param {number} scale - Display scale.
 * @returns {{content: string, captions: {text: string, width: number}[], width: number}} Sheet parts.
 */
function shotColumns(cols, scale) {
  const parts = cols.map((c) => {
    const w = Math.max(1, Math.round(c.pngWidth * scale));
    const h = Math.max(1, Math.round(c.pngHeight * scale));
    return { w, html: `<div class="col" style="width:${w}px"><img src="${esc(c.url)}" width="${w}" height="${h}" alt=""></div>`, caption: c.caption };
  });
  return {
    content: `<div class="cols">${parts.map((p) => p.html).join('')}</div>`,
    captions: parts.map((p) => ({ text: p.caption, width: p.w })),
    width: parts.reduce((a, p) => a + p.w, 0) + GAP * Math.max(0, parts.length - 1),
  };
}

/**
 * HTML for one role's drift clusters: exemplar image (crop file, or a window onto the full-page shot) plus a style
 * table that highlights differences from the canonical (largest) cluster.
 * @param {string} role - Element role.
 * @param {object[]} clusters - Clusters of that role, largest first.
 * @param {(c: object) => {src: string, crop: {x: number, y: number, w: number, h: number, pngWidth: number}|null}|null} imageFor - Image locator.
 * @returns {string} HTML.
 */
function driftCards(role, clusters, imageFor) {
  const canon = clusters[0].style;
  const cards = clusters.map((c, i) => {
    const img = imageFor(c);
    let ex = '<div class="ex" style="height:48px;display:flex;align-items:center;justify-content:center;color:#57606a">no exemplar image</div>';
    if (img && !img.crop) ex = `<div class="ex"><img src="${esc(img.src)}" style="max-width:100%;height:auto" alt=""></div>`;
    else if (img && img.crop) {
      const s = Math.min(1, (DRIFT_COL_W - 18) / Math.max(1, img.crop.w));
      const h = Math.max(8, Math.round(img.crop.h * s));
      ex =
        `<div class="ex" style="height:${h}px"><img src="${esc(img.src)}" alt="" style="position:absolute;left:${Math.round(-img.crop.x * s)}px;` +
        `top:${Math.round(-img.crop.y * s)}px;width:${Math.round(img.crop.pngWidth * s)}px;max-width:none"></div>`;
    }
    const diffs = new Set(styleDiff(c.style, canon).map((d) => d.prop));
    const keys = [...new Set([...Object.keys(canon), ...Object.keys(c.style)])].sort();
    const rows = keys
      .map((k) => `<tr class="${i > 0 && diffs.has(k) ? 'diff' : ''}"><td class="k">${esc(k)}</td><td>${esc(c.style[k] ?? '(none)')}</td></tr>`)
      .join('');
    const where = c.exemplars[0]?.url ? `<div style="color:#57606a;word-break:break-all">${esc(c.exemplars[0].url)}${c.exemplars[0].selector ? ` · ${esc(c.exemplars[0].selector)}` : ''}</div>` : '';
    const head = `<div><b>${esc(role)} · ${esc(c.id)}</b>${i === 0 ? ' (canonical)' : ` · ${diffs.size} difference(s)`}</div>` +
      `<div>${c.count} element(s)${c.pages ? ` on ${c.pages} page(s)` : ''}</div>${where}`;
    return `<div class="card">${head}${ex}<table>${rows || '<tr><td>no style recorded</td></tr>'}</table></div>`;
  });
  return `<div class="drift cols">${cards.join('')}</div>`;
}

/**
 * Entry point.
 * @param {string[]} argv - Arguments after the subcommand.
 * @returns {Promise<number>} Exit code.
 */
export async function main(argv) {
  const opts = parseCli(argv, { options: OPTIONS });
  if (!opts.out) throw new UsageError('--out or --url is required');
  const kinds = parseKinds(opts.kinds);
  const limits = {
    sliceHeight: intFlag(opts.sliceHeight, '--slice-height', DEFAULT_SLICE_HEIGHT, HEADER_H + MIN_SLICE),
    maxBytes: intFlag(opts.maxBytes, '--max-bytes', DEFAULT_MAX_BYTES, 1024),
    maxEdge: intFlag(opts.maxEdge, '--max-edge', DEFAULT_MAX_EDGE, 256),
  };
  if (limits.sliceHeight > limits.maxEdge) throw new UsageError('--slice-height must not exceed --max-edge');
  const paths = prepareOut(opts.out);
  const index = readJson(paths.screenshotsIndex, null);
  if (!index || !Array.isArray(index.shots))
    throw new GateError(`${paths.screenshotsIndex} not found or invalid: run site-audit.sh capture first`);

  const sheetsRoot = path.join(paths.screenshots, SHEETS_DIR);
  const manifestFile = path.join(paths.state, 'sheets.json');
  const prior = opts.resume ? readJson(manifestFile, null) : null;
  if (!opts.resume) fs.rmSync(sheetsRoot, { recursive: true, force: true });
  const priorByKey = new Map((prior?.sheets ?? []).map((s) => [`${s.kind}|${s.key}`, s]));
  const gaps = [];
  const sheets = [];
  const abs = (rel) => path.join(paths.out, rel);
  const relOut = (file) => path.relative(paths.out, file).split(path.sep).join('/');

  // Shots that exist on disk, with their real PNG size.
  const shots = [];
  for (const s of index.shots) {
    if (!s?.file) continue;
    const file = abs(s.file);
    if (!fs.existsSync(file)) {
      gaps.push({ item: s.file, reason: 'shot listed in screenshots/index.json is missing on disk' });
      continue;
    }
    let size;
    try {
      size = pngSize(file);
    } catch (err) {
      gaps.push({ item: s.file, reason: `unreadable PNG: ${err.message}` });
      continue;
    }
    shots.push({ ...s, abs: file, pngWidth: size.width, pngHeight: size.height });
  }
  const pageOrder = (index.pages ?? []).map((p) => p.url);
  for (const s of shots) if (!pageOrder.includes(s.url)) pageOrder.push(s.url);
  const pageRec = new Map((index.pages ?? []).map((p) => [p.url, p]));
  const shotOf = (url, width, scheme) => shots.find((s) => s.url === url && s.width === width && s.scheme === scheme);
  const slugOf = (url) => pageRec.get(url)?.slug ?? shots.find((s) => s.url === url)?.slug ?? 'page';

  const browser = await launchBrowser();
  const renderer = new SheetRenderer(browser, limits, paths.out);
  const build = async (kind, key, label, inputs, makeSpec, outBase, meta = {}) => {
    const sig = inputSig(inputs, { kind, key, limits, v: 1 });
    const old = priorByKey.get(`${kind}|${key}`);
    if (old && old.sig === sig && old.files.every((f) => fs.existsSync(abs(f.file)))) {
      sheets.push(old);
      return old;
    }
    const files = await renderer.render(makeSpec(), outBase);
    const row = {
      kind,
      key,
      label,
      sig,
      ...meta,
      files: files.map((f) => ({ file: relOut(f.file), bytes: f.bytes, width: f.width, height: f.height, scale: f.scale })),
    };
    sheets.push(row);
    return row;
  };

  try {
    for (const url of pageOrder) {
      const slug = slugOf(url);
      const widths = [...new Set(shots.filter((s) => s.url === url).map((s) => s.width))];
      const desktop = pickWidth(widths, DESKTOP_PREF, 'max', (w) => w >= 1024);
      const mobile = pickWidth(widths, MOBILE_PREF, 'min', (w) => w < 768);

      if (kinds.includes('scheme')) {
        for (const w of [...new Set([desktop, mobile].filter((x) => x !== null))]) {
          const l = shotOf(url, w, 'light');
          const d = shotOf(url, w, 'dark');
          if (!l || !d) {
            const rec = pageRec.get(url);
            if (rec?.dark?.supported === false || !index.schemes?.includes('dark') || !index.schemes?.includes('light')) continue;
            gaps.push({ item: `${url} scheme sheet @${w}`, reason: `missing ${!l ? 'light' : 'dark'} shot` });
            continue;
          }
          await build(
            'scheme',
            `${url}|${w}`,
            `${url} · light | dark · ${w}px`,
            [l.abs, d.abs],
            () => {
              const cols = shotColumns(
                [
                  { caption: `light ${w}px · ${l.pngHeight}px tall`, url: renderer.fileUrl(l.abs), pngWidth: l.pngWidth, pngHeight: l.pngHeight },
                  { caption: `dark ${w}px · ${d.pngHeight}px tall`, url: renderer.fileUrl(d.abs), pngWidth: d.pngWidth, pngHeight: d.pngHeight },
                ],
                1
              );
              return { label: `${url} · light | dark · ${w}px`, ...cols };
            },
            path.join(sheetsRoot, 'scheme', `${slug}.${w}`),
            { url, width: w }
          );
        }
      }

      if (kinds.includes('responsive')) {
        const scheme = shots.some((s) => s.url === url && s.scheme === 'light') ? 'light' : 'dark';
        const tablet = widths.includes(768) ? 768 : null;
        const ws = [...new Set([desktop, tablet, mobile].filter((x) => x !== null))].sort((a, b) => b - a);
        const cols = ws.map((w) => shotOf(url, w, scheme)).filter(Boolean);
        if (cols.length >= 2) {
          await build(
            'responsive',
            `${url}|${scheme}`,
            `${url} · ${cols.map((c) => `${c.width}px`).join(' | ')} · ${scheme}`,
            cols.map((c) => c.abs),
            () => ({
              label: `${url} · desktop | tablet | mobile · ${scheme}`,
              ...shotColumns(
                cols.map((c) => ({ caption: `${c.width}px ${scheme} · ${c.pngHeight}px tall`, url: renderer.fileUrl(c.abs), pngWidth: c.pngWidth, pngHeight: c.pngHeight })),
                1
              ),
            }),
            path.join(sheetsRoot, 'responsive', `${slug}.${scheme}`),
            { url, scheme }
          );
        } else if (widths.length >= 2) gaps.push({ item: `${url} responsive sheet`, reason: 'fewer than two widths captured in one scheme' });
      }
    }

    if (kinds.includes('pages')) {
      const allWidths = [...new Set(shots.map((s) => s.width))];
      const w = pickWidth(allWidths, DESKTOP_PREF, 'max');
      const scheme = shots.some((s) => s.scheme === 'light') ? 'light' : 'dark';
      const groups = new Map();
      for (const url of pageOrder) {
        const s = shotOf(url, w, scheme);
        if (!s) continue;
        const sec = sectionOf(url);
        if (!groups.has(sec)) groups.set(sec, []);
        groups.get(sec).push(s);
      }
      for (const [sec, list] of groups) {
        if (list.length < 2) continue;
        const chunks = Math.ceil(list.length / PAGES_PER_SHEET);
        for (let c = 0; c < chunks; c += 1) {
          const part = list.slice(c * PAGES_PER_SHEET, (c + 1) * PAGES_PER_SHEET);
          const secSlug = sec.replace(/[^a-z0-9]+/gi, '-').replace(/^-+|-+$/g, '').toLowerCase() || 'section';
          const label = `section ${sec} · ${w}px ${scheme} at ${PAGES_SCALE}x · part ${c + 1}/${chunks}`;
          await build(
            'pages',
            `${sec}|${w}|${scheme}|${c}`,
            label,
            part.map((s) => s.abs),
            () => ({
              label,
              ...shotColumns(
                part.map((s) => ({ caption: new URL(s.url).pathname || '/', url: renderer.fileUrl(s.abs), pngWidth: s.pngWidth, pngHeight: s.pngHeight })),
                PAGES_SCALE
              ),
            }),
            path.join(sheetsRoot, 'pages', `${secSlug}.${w}.p${c + 1}`),
            { section: sec, pages: part.map((s) => s.url) }
          );
        }
      }
    }

    let clusters = [];
    if (kinds.includes('drift')) {
      const fp = readJson(paths.fingerprints, null);
      if (!fp) gaps.push({ item: 'drift sheets', reason: 'state/fingerprints.json not found: run site-audit.sh fingerprint' });
      clusters = normalizeClusters(fp);
      const byRole = groupByRole(clusters);
      for (const [role, list] of byRole) {
        if (list.length < 2) continue;
        const shown = list.slice(0, DRIFT_MAX_CLUSTERS);
        if (list.length > shown.length)
          gaps.push({ item: `drift sheet ${role}`, reason: `${list.length - shown.length} smaller cluster(s) beyond ${DRIFT_MAX_CLUSTERS} not drawn` });
        const imageFor = (c) => {
          const loc = locateExemplar(c, shots, paths.out);
          if (!loc) return null;
          return { src: renderer.fileUrl(loc.abs), crop: loc.crop };
        };
        const roleSlug = role.replace(/[^a-z0-9]+/gi, '-').replace(/^-+|-+$/g, '').toLowerCase() || 'role';
        const label = `drift · ${role} · ${list.length} signatures`;
        await build(
          'drift',
          role,
          label,
          [paths.fingerprints, ...shown.flatMap((c) => locateExemplar(c, shots, paths.out)?.abs ?? [])],
          () => ({
            label,
            captions: [],
            width: shown.length * DRIFT_COL_W + GAP * (shown.length - 1),
            content: driftCards(role, shown, imageFor),
          }),
          path.join(sheetsRoot, 'drift', roleSlug),
          { role, clusters: shown.map((c) => c.id) }
        );
      }
    }

    for (const o of renderer.offenders)
      gaps.push({
        item: relOut(o.file),
        reason: `sheet slice exceeds the limits (${o.bytes} bytes, ${o.width}x${o.height}px; max ${limits.maxBytes} bytes, ${limits.maxEdge}px) after 0.5 scale and splitting`,
      });

    writeJsonAtomic(manifestFile, { tool: 'site-audit sheet', updatedAt: new Date().toISOString(), limits, kinds, sheets, gaps });
    writeFileAtomic(path.join(paths.screenshots, 'index.md'), buildIndexMd(index, shots, sheets, gaps));
    writeFileAtomic(path.join(paths.out, 'visual-drift.html'), buildDriftHtml(index, clusters, shots, sheets, gaps, paths.out));
  } finally {
    await renderer.close();
    await browser.close().catch(() => {});
  }

  const files = sheets.reduce((a, s) => a + s.files.length, 0);
  process.stdout.write(
    `${JSON.stringify({ sheets: sheets.length, files, offenders: renderer.offenders.length, gaps: gaps.length, index: path.join(paths.screenshots, 'index.md') })}\n`
  );
  return 0;
}

/**
 * Group clusters by role, each list sorted largest first.
 * @param {object[]} clusters - Normalised clusters.
 * @returns {Map<string, object[]>} Role -> clusters.
 */
function groupByRole(clusters) {
  const byRole = new Map();
  for (const c of clusters) {
    if (!byRole.has(c.role)) byRole.set(c.role, []);
    byRole.get(c.role).push(c);
  }
  for (const list of byRole.values()) list.sort((a, b) => b.count - a.count || a.id.localeCompare(b.id));
  return new Map([...byRole.entries()].sort(([a], [b]) => a.localeCompare(b)));
}

/**
 * Preference rank of a width for exemplar rects recorded without one: the desktop preferences first, then wider first.
 * @param {number} w - Width.
 * @returns {number} Rank (lower is preferred).
 */
function widthRank(w) {
  const i = DESKTOP_PREF.indexOf(w);
  return i >= 0 ? i : DESKTOP_PREF.length + (10000 - w) / 10000;
}

/**
 * Image for a cluster's first usable exemplar: its crop file when it exists inside out, else a window (rect) onto
 * the full-page shot of the same page, width and scheme (light, then 1440 px, then 1920 px, then the widest, when unspecified).
 * @param {object} c - Normalised cluster.
 * @param {object[]} shots - Shots with abs, pngWidth.
 * @param {string} out - Output root.
 * @returns {{abs: string, rel: string, crop: object|null}|null} Image location.
 */
function locateExemplar(c, shots, out) {
  const root = path.resolve(out);
  for (const e of c.exemplars) {
    if (e.crop) {
      const p = path.isAbsolute(e.crop) ? path.resolve(e.crop) : path.resolve(root, e.crop);
      if (p.startsWith(root + path.sep) && fs.existsSync(p) && /\.png$/i.test(p))
        return { abs: p, rel: path.relative(root, p).split(path.sep).join('/'), crop: null };
    }
    if (e.url && e.rect && e.rect.w > 0 && e.rect.h > 0) {
      const cands = shots
        .filter((s) => s.url === e.url && (!e.scheme || s.scheme === e.scheme) && (!e.width || s.width === e.width))
        .sort((a, b) => (a.scheme === 'light' ? 0 : 1) - (b.scheme === 'light' ? 0 : 1) || widthRank(a.width) - widthRank(b.width));
      const s = cands[0];
      if (s)
        return {
          abs: s.abs,
          rel: s.file,
          crop: { x: Math.max(0, e.rect.x - 12), y: Math.max(0, e.rect.y - 12), w: e.rect.w + 24, h: e.rect.h + 24, pngWidth: s.pngWidth },
        };
    }
  }
  return null;
}

/**
 * screenshots/index.md: every shot per page with links (relative to screenshots/), the sheets and the gaps.
 * @param {object} index - screenshots/index.json.
 * @param {object[]} shots - Shots present on disk.
 * @param {object[]} sheets - Sheet manifest rows.
 * @param {object[]} gaps - Sheet gaps.
 * @returns {string} Markdown.
 */
export function buildIndexMd(index, shots, sheets, gaps) {
  const link = (rel) => {
    const r = rel.replace(/^screenshots\//, '');
    return `[${path.posix.basename(r)}](${r.split('/').map(encodeURIComponent).join('/')})`;
  };
  const md = (s) => String(s ?? '').replace(/[|\\`*_[\]<>]/g, (ch) => `\\${ch}`).replace(/\s+/g, ' ');
  const lines = [
    '# Screenshots',
    '',
    `Target: ${md(index.url)}. Captured by \`site-audit.sh capture\` (viewports ${(index.viewports ?? []).join(', ')}; schemes ${(index.schemes ?? []).join(', ')}); sheets by \`site-audit.sh sheet\`.`,
    '',
    `Shots: ${shots.length} on disk across ${new Set(shots.map((s) => s.url)).size} pages; CAPTURE_SHORT: ${shots.filter((s) => s.captureShort || s.short).length}; dark support on ${(index.pages ?? []).filter((p) => p.dark?.supported).length} of ${(index.pages ?? []).length} pages. Count with \`jq '.shots | length' screenshots/index.json\`.`,
    '',
  ];
  const urls = [...new Set([...(index.pages ?? []).map((p) => p.url), ...shots.map((s) => s.url)])];
  for (const url of urls) {
    const rec = (index.pages ?? []).find((p) => p.url === url) ?? {};
    const mine = shots.filter((s) => s.url === url);
    lines.push(`## ${md(url)}`, '');
    const dark =
      rec.dark?.supported === true
        ? `yes (${(rec.dark.via ?? []).join(', ')})`
        : rec.dark?.supported === false
          ? 'no'
          : rec.dark
            ? `undetermined (${md(rec.dark.reason ?? 'unknown')})`
            : 'not checked';
    lines.push(`Title: ${md(rec.title || '(none)')} · HTTP ${rec.status ?? 'n/a'} · dark support: ${dark}`, '');
    if (mine.length) {
      const widths = [...new Set(mine.map((s) => s.width))];
      const schemes = [...new Set(mine.map((s) => s.scheme))].sort((a, b) => (a === 'light' ? -1 : b === 'light' ? 1 : 0));
      lines.push(`| Viewport | ${schemes.join(' | ')} |`, `| --- | ${schemes.map(() => '---').join(' | ')} |`);
      for (const w of widths) {
        const cells = schemes.map((sc) => {
          const s = mine.find((x) => x.width === w && x.scheme === sc);
          if (!s) return '-';
          const flags = [s.captureShort || s.short ? '**CAPTURE_SHORT**' : '', s.mode && s.mode !== 'document' ? s.mode : '', s.darkVia === 'toggle' ? 'via toggle' : '']
            .filter(Boolean)
            .join(', ');
          return `${link(s.file)} ${s.pngHeight ?? s.height}px${flags ? ` (${flags})` : ''}`;
        });
        lines.push(`| ${w} | ${cells.join(' | ')} |`);
      }
      lines.push('');
    } else lines.push('No shots on disk for this page.', '');
    const own = sheets.filter((s) => s.url === url);
    if (own.length) {
      lines.push('Sheets:', '');
      for (const s of own) lines.push(`- ${s.kind} (${md(s.width ? `${s.width}px` : s.scheme)}): ${s.files.map((f) => link(f.file)).join(', ')}`);
      lines.push('');
    }
  }
  const shared = sheets.filter((s) => !s.url);
  if (shared.length) {
    lines.push('## Page vs page and drift sheets', '');
    for (const s of shared) lines.push(`- ${s.kind}: ${md(s.label)}: ${s.files.map((f) => link(f.file)).join(', ')}`);
    lines.push('');
  }
  const allGaps = [...(index.gaps ?? []), ...gaps];
  lines.push('## Gaps', '');
  if (allGaps.length) for (const g of allGaps) lines.push(`- ${md(g.item)}: ${md(g.reason)}`);
  else lines.push('None recorded.');
  lines.push('');
  return lines.join('\n');
}

/**
 * visual-drift.html: drift clusters per role (exemplar and style diff against the canonical cluster), then the page
 * vs page and light vs dark sheets. Paths are relative to the output root.
 * @param {object} index - screenshots/index.json.
 * @param {object[]} clusters - Normalised clusters.
 * @param {object[]} shots - Shots on disk.
 * @param {object[]} sheets - Sheet manifest rows.
 * @param {object[]} gaps - Sheet gaps.
 * @param {string} out - Output root.
 * @returns {string} HTML.
 */
export function buildDriftHtml(index, clusters, shots, sheets, gaps, out) {
  const href = (rel) => rel.split('/').map(encodeURIComponent).join('/');
  const byRole = groupByRole(clusters);
  const roleBlocks = [];
  for (const [role, list] of byRole) {
    const imageFor = (c) => {
      const loc = locateExemplar(c, shots, out);
      return loc ? { src: href(loc.rel), crop: loc.crop } : null;
    };
    roleBlocks.push(
      `<section><h3>${esc(role)}: ${list.length} signature${list.length === 1 ? '' : 's'}${list.length > 1 ? ' (drift)' : ''}</h3>` +
        `<div class="scroll">${driftCards(role, list, imageFor)}</div></section>`
    );
  }
  const sheetList = (kind) =>
    sheets
      .filter((s) => s.kind === kind)
      .map(
        (s) =>
          `<figure><figcaption>${esc(s.label)}</figcaption>${s.files
            .map((f) => `<a href="${href(f.file)}"><img loading="lazy" src="${href(f.file)}" alt="${esc(s.label)}"></a>`)
            .join('')}</figure>`
      )
      .join('') || '<p>None.</p>';
  const allGaps = [...(index.gaps ?? []), ...gaps];
  return `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>Visual drift: ${esc(index.url)}</title>
<style>
body{margin:0;padding:24px;font:14px/1.5 system-ui,-apple-system,"Segoe UI",sans-serif;color:#1f2328;background:#fff}
h1,h2,h3{line-height:1.25}
.scroll{overflow-x:auto;padding-bottom:8px}
.cols{display:flex;gap:${GAP}px;align-items:flex-start}
.drift{font:12px/1.4 system-ui,sans-serif}
.drift .card{flex:none;width:${DRIFT_COL_W}px;border:1px solid #d0d7de;padding:8px;box-sizing:border-box;background:#fff}
.drift .ex{width:100%;overflow:hidden;position:relative;background:repeating-conic-gradient(#eee 0 25%,#fff 0 50%) 0 0/16px 16px;margin:6px 0}
.drift table{border-collapse:collapse;width:100%;table-layout:fixed}
.drift td{border-top:1px solid #eaeef2;padding:2px 4px;vertical-align:top;word-break:break-all}
.drift td.k{width:38%;color:#57606a}
.drift tr.diff td{background:#fff8c5}
figure{margin:0 0 24px}
figure img{display:block;max-width:100%;height:auto;border:1px solid #d0d7de;margin-top:4px}
figcaption{font-family:ui-monospace,Menlo,Consolas,monospace;font-size:12px;color:#57606a}
</style></head><body>
<h1>Visual drift</h1>
<p>Target: ${esc(index.url)}. Generated by <code>site-audit.sh sheet</code> from <code>screenshots/index.json</code>${clusters.length ? ' and <code>state/fingerprints.json</code>' : ''}. Page text shown here is untrusted data.</p>
<h2>Component signatures by role</h2>
${roleBlocks.length ? `<p>The first card of each role is its canonical (most used) signature; highlighted rows differ from it.</p>${roleBlocks.join('\n')}` : '<p>No fingerprint clusters: <code>state/fingerprints.json</code> is missing or empty. Run <code>site-audit.sh fingerprint</code>, then <code>site-audit.sh sheet</code> again.</p>'}
<h2>Page vs page, per section</h2>
${sheetList('pages')}
<h2>Light vs dark</h2>
${sheetList('scheme')}
<h2>Desktop vs mobile</h2>
${sheetList('responsive')}
<h2>Gaps</h2>
${allGaps.length ? `<ul>${allGaps.map((g) => `<li>${esc(g.item)}: ${esc(g.reason)}</li>`).join('')}</ul>` : '<p>None recorded.</p>'}
</body></html>
`;
}

runCli(import.meta.url, main, USAGE);
