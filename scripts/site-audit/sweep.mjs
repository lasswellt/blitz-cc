/**
 * site-audit sweep: find every panel and control on each page, read its visual states, press it in a fresh page and
 * record exactly one outcome per control.
 *
 *   site-audit.sh sweep --url https://example.com [--out <dir>] [--pages /a,/b] [--resume] [--rate <req/s>]
 *                       [--width 1440] [--scheme light|dark] [--max-controls N] [--max-states N] [--max-depth N]
 *                       [--crops all|default|none]
 *
 * Per page, starting from the loaded page (the base state):
 *  1. Inventory. Controls are `a, button, [role=button|tab|menuitem|...], summary, select, input, textarea, [onclick]`
 *     plus elements with a click, pointer or key listener found through CDP (DOMDebugger.getEventListeners); only
 *     visible, outermost ones count. Panel triggers are labelled: [role=tab] not selected, same-page #hash links,
 *     tab-like groups of 2-12 sibling buttons, [aria-expanded] and details/summary.
 *  2. States. With a transition-off stylesheet, each control's default, hover and focus (keyboard modality) styles
 *     are read, and its disabled flag; each state gets an element crop (bounding box + 12 px).
 *  3. Press. Each control is pressed in a fresh page (the state is replayed first), with full-page shots before and
 *     after. Forms are filled with clearly fake data before their submit button is pressed; the write blocker turns
 *     the submission into blocked_write. Destructive, unnamed and disabled controls are never pressed: they get
 *     skipped:<reason> and a gap. Main-frame GET navigations caused by a press are recorded and cancelled, so a press
 *     never leaves the page.
 *  4. Fixed point. A press that opens a panel, expands something or opens a dialog creates a new state, explored the
 *     same way up to --max-depth; states and same-origin URLs nobody has crawled yet go into pages.json (frontier).
 *
 * Outcomes: navigated:<url> | popup | download | dialog | panel | expanded | form_validation | blocked_write |
 * external | no_op | console_error | skipped:<reason>.
 *
 * Writes <out>/state/interactions.jsonl (one row per control and page), updates <out>/state/pages.json (frontier,
 * frontierMeta, states, swept, gaps) and writes crops and shots under <out>/screenshots/sweep/.
 *
 * Exit: 0 ok · 2 usage · 3 Playwright or Chromium missing · 4 no page could be loaded.
 */
import { createHash } from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import {
  GateError,
  UsageError,
  appendJsonl,
  clickVerdict,
  createRateLimiter,
  flushRunEvents,
  fullPageShot,
  gotoWithRetry,
  launchBrowser,
  newContext,
  normalizeUrl,
  parseCli,
  prepareOut,
  readJsonl,
  runCli,
  settle,
  sleep,
  updateJson,
  urlVerdict,
  writeJsonlAtomic,
} from './lib.mjs';
import { emptyPagesDoc, loadPagesDoc } from './crawl.mjs';

export const USAGE = `Usage: site-audit.sh sweep --url <url> [--out <dir>] [--rate <req/s>] [--max-pages N] [--resume]
                         [--stub-writes] [--allow-third-party]
                         [--pages <list>] [--width N] [--scheme light|dark] [--max-controls N]
                         [--max-states N] [--max-depth N] [--crops all|default|none]
  Presses every control on each page in a fresh page and records one outcome per control.
  --pages <list>     comma-separated paths or same-origin URLs (default: the crawled pages, else --url)
  --width N          viewport width (default 1440)            --scheme light|dark   (default light)
  --max-controls N   controls per page (default 150)          --max-states N        states per page (default 20)
  --max-depth N      state depth below the page (default 2)   --crops all|default|none  (default all)
  --resume           skip pages already swept
  Writes <out>/state/interactions.jsonl and updates <out>/state/pages.json.`;

const SUB = 'sweep';
const CROP_PAD = 12;
const NAME_MAX = 120;

/** Outcome vocabulary (CONTRACT.md § crawl and sweep). */
export const OUTCOME_RE =
  /^(?:navigated:\S+|popup|download|dialog|panel|expanded|form_validation|blocked_write|external|no_op|console_error|skipped:\S.*)$/;

/** Elements that count as controls. [data-sa-listener] marks CDP-detected listeners. */
export const CONTROL_SELECTOR = [
  'a[href]',
  'area[href]',
  'button',
  'summary',
  'select',
  'textarea',
  'input:not([type="hidden"])',
  '[role="button"]',
  '[role="tab"]',
  '[role="menuitem"]',
  '[role="menuitemcheckbox"]',
  '[role="menuitemradio"]',
  '[role="link"]',
  '[role="checkbox"]',
  '[role="switch"]',
  '[role="radio"]',
  '[role="option"]',
  '[role="combobox"]',
  '[onclick]',
  '[data-sa-listener]',
].join(', ');

/** Stylesheet that removes transitions, smooth scrolling and the caret, so states are read at their end values. */
const TRANSITION_OFF_CSS =
  '*,*::before,*::after{transition-duration:0s!important;transition-delay:0s!important;scroll-behavior:auto!important;caret-color:transparent!important}';

/** Listener types that make an element interactive. */
const LISTENER_TYPES = new Set(['click', 'mousedown', 'mouseup', 'pointerdown', 'pointerup', 'touchstart', 'touchend', 'keydown', 'keyup', 'dblclick']);
const LISTENER_SCAN_MAX = 2500;

/**
 * In-page sweep kit, serialised into every frame as window.__saSweep. Self-contained.
 * @param {{controlSelector: string, css: string}} cfg - Selector and transition-off CSS.
 * @returns {void}
 */
function sweepKit(cfg) {
  if (window.__saSweep) return;
  const DIALOG_SEL = '[role="dialog"], [role="alertdialog"], dialog[open], [aria-modal="true"]';
  const LEAF_SEL =
    'a[href], area[href], button, summary, select, textarea, input, [role="button"], [role="tab"], [role="menuitem"], [role="menuitemcheckbox"], [role="menuitemradio"], [role="link"], [role="checkbox"], [role="switch"], [role="radio"], [role="option"]';
  const ACTIVE_RE = /(^|[-_:])(active|selected|current|is-active)($|[-_])|--active\b/i;
  const addStyle = () => {
    if (!document.head || document.getElementById('__sa_sweep_style')) return;
    const s = document.createElement('style');
    s.id = '__sa_sweep_style';
    s.textContent = cfg.css;
    document.head.appendChild(s);
  };
  if (document.head) addStyle();
  else document.addEventListener('DOMContentLoaded', addStyle, { once: true });

  const norm = (s) => String(s ?? '').replace(/\s+/g, ' ').trim();
  const visible = (el) => {
    const r = el.getBoundingClientRect();
    if (r.width < 2 || r.height < 2) return false;
    if (el.checkVisibility && !el.checkVisibility({ opacityProperty: true, visibilityProperty: true })) return false;
    return !el.closest('[aria-hidden="true"], [inert]');
  };
  const nameOf = (el) => {
    const byIds = (attr) =>
      norm(
        (el.getAttribute(attr) || '')
          .split(/\s+/)
          .map((id) => (id ? document.getElementById(id)?.innerText || '' : ''))
          .join(' ')
      );
    const isField = el.matches('input, select, textarea');
    const labels = isField && el.labels ? norm(Array.from(el.labels).map((l) => l.innerText).join(' ')) : '';
    return (
      norm(el.getAttribute('aria-label')) ||
      byIds('aria-labelledby') ||
      labels ||
      (isField ? '' : norm(el.innerText)) ||
      norm(el.getAttribute('title')) ||
      (el.matches('input[type="submit"], input[type="button"], input[type="reset"]') ? norm(el.value) : '') ||
      norm(el.getAttribute('alt')) ||
      norm(el.querySelector('img[alt]')?.getAttribute('alt')) ||
      norm(el.querySelector('svg title')?.textContent) ||
      (isField ? norm(el.getAttribute('placeholder')) : '') ||
      ''
    ).slice(0, 120);
  };
  let seq = 0;
  const tag = (el) => {
    if (!el.hasAttribute('data-sa-id')) el.setAttribute('data-sa-id', String(++seq));
    return el.getAttribute('data-sa-id');
  };
  const byId = (id) => document.querySelector(`[data-sa-id="${id}"]`);
  const pathOf = (el) => window.__siteAudit?.cssPath?.(el) ?? '';
  const samePageHash = (a) => {
    try {
      const u = new URL(a.getAttribute('href'), location.href);
      return u.origin === location.origin && u.pathname === location.pathname && u.search === location.search && u.hash.length > 1;
    } catch {
      return false;
    }
  };
  const kindOf = (el) => {
    const t = el.localName;
    const role = el.getAttribute('role');
    const type = (el.getAttribute('type') || '').toLowerCase();
    if (t === 'a' || t === 'area') return /^\s*javascript:/i.test(el.getAttribute('href') || '') ? 'button' : 'link';
    if (t === 'select') return 'select';
    if (t === 'textarea') return 'field';
    if (t === 'summary') return 'summary';
    if (t === 'input') {
      if (type === 'submit' || type === 'image') return el.form ? 'submit' : 'button';
      if (type === 'button' || type === 'reset') return 'button';
      if (type === 'checkbox' || type === 'radio') return 'toggle';
      if (type === 'file') return 'file';
      return 'field';
    }
    if (t === 'button') return el.form && (el.getAttribute('type') || 'submit').toLowerCase() === 'submit' ? 'submit' : 'button';
    if (role === 'tab') return 'tab';
    if (role === 'menuitem' || role === 'menuitemcheckbox' || role === 'menuitemradio') return 'menuitem';
    if (role === 'checkbox' || role === 'switch' || role === 'radio') return 'toggle';
    if (role === 'option') return 'option';
    if (role === 'combobox') return 'field';
    if (role === 'link') return 'link';
    if (role === 'button') return 'button';
    return 'listener';
  };
  const tabGroups = () => {
    const out = new Set();
    const groups = new Map();
    for (const b of document.querySelectorAll('button, [role="button"]')) {
      if (!visible(b) || b.closest(`${DIALOG_SEL}, tr, [role="menu"], form`)) continue;
      const parent = b.parentElement?.localName === 'li' ? b.parentElement.parentElement : b.parentElement;
      if (!parent) continue;
      if (!groups.has(parent)) groups.set(parent, []);
      groups.get(parent).push(b);
    }
    for (const [parent, btns] of groups) {
      if (btns.length < 2 || btns.length > 12) continue;
      const marked = (b) =>
        b.hasAttribute('aria-pressed') ||
        b.hasAttribute('aria-selected') ||
        b.hasAttribute('aria-current') ||
        Array.from(b.classList).some((c) => ACTIVE_RE.test(c));
      const container =
        parent.matches('nav, [role="toolbar"], [role="group"], [role="radiogroup"], ul, ol, menu') ||
        Boolean(parent.parentElement?.matches('nav, [role="toolbar"], [role="tablist"]'));
      const classSets = new Set(btns.map((b) => b.className));
      if (btns.some(marked) || (container && classSets.size > 1)) for (const b of btns) out.add(b);
    }
    return out;
  };
  const panelTypeOf = (el, groups) => {
    if (el.getAttribute('role') === 'tab') return 'tab';
    if (el.localName === 'summary') return 'details';
    if (el.hasAttribute('aria-expanded')) return 'expanded';
    if (el.localName === 'a' && samePageHash(el)) return 'hash';
    if (groups.has(el)) return 'group';
    return null;
  };
  const isActive = (el) =>
    el.getAttribute('aria-selected') === 'true' ||
    el.getAttribute('aria-pressed') === 'true' ||
    (el.getAttribute('aria-current') ?? 'false') !== 'false' ||
    Array.from(el.classList).some((c) => ACTIVE_RE.test(c));
  const hashText = (t) => {
    let h = 5381;
    for (let i = 0; i < t.length; i += 1) h = ((h * 33) ^ t.charCodeAt(i)) >>> 0;
    return `${t.length}.${h.toString(36)}`;
  };
  const dialogCount = () => Array.from(document.querySelectorAll(DIALOG_SEL)).filter(visible).length;
  const invalidCount = (scope) =>
    Array.from((scope || document).querySelectorAll(':invalid, [aria-invalid="true"]')).filter(
      (e) => e.localName !== 'form' && e.localName !== 'fieldset'
    ).length;

  window.__saSweep = {
    inventory() {
      const all = Array.from(document.querySelectorAll(cfg.controlSelector)).filter(visible);
      const leaves = new Set(all.filter((el) => el.matches(LEAF_SEL)));
      const outer = all.filter((el) => {
        for (let p = el.parentElement; p; p = p.parentElement) if (leaves.has(p)) return false;
        return true;
      });
      const groups = tabGroups();
      return outer.map((el) => {
        const r = el.getBoundingClientRect();
        const href = el.matches('a[href], area[href]') ? el.href : null;
        const form = el.form || el.closest('form');
        return {
          id: tag(el),
          selector: pathOf(el),
          name: nameOf(el),
          tag: el.localName,
          role: el.getAttribute('role'),
          type: el.getAttribute('type'),
          kind: kindOf(el),
          href,
          hrefRaw: href ? (el.getAttribute('href') || '').slice(0, 300) : null,
          target: el.getAttribute('target'),
          disabled: el.disabled === true || el.getAttribute('aria-disabled') === 'true' || el.matches(':disabled'),
          panelType: panelTypeOf(el, groups),
          active: isActive(el),
          expanded: el.getAttribute('aria-expanded'),
          listener: el.hasAttribute('data-sa-listener') && !el.matches(LEAF_SEL) && !el.hasAttribute('onclick'),
          form: form ? pathOf(form) : null,
          rect: { x: Math.round(r.x + scrollX), y: Math.round(r.y + scrollY), w: Math.round(r.width), h: Math.round(r.height) },
        };
      });
    },
    find(ref) {
      let el = null;
      try {
        el = ref.selector ? document.querySelector(ref.selector) : null;
      } catch {
        el = null;
      }
      if (el && visible(el) && nameOf(el) === ref.name) return tag(el);
      const cands = Array.from(document.querySelectorAll(ref.tag || '*')).filter(
        (e) => (e.matches(cfg.controlSelector) || e === el) && visible(e) && nameOf(e) === ref.name
      );
      return cands.length ? tag(cands[0]) : null;
    },
    sig() {
      const text = document.body?.innerText ?? '';
      return [
        hashText(text),
        document.querySelectorAll('[aria-expanded="true"]').length,
        document.querySelectorAll('details[open]').length,
        dialogCount(),
        document.getElementsByTagName('*').length,
      ].join(':');
    },
    probe(id) {
      const el = id ? byId(id) : null;
      const details = el?.closest('details');
      return {
        url: location.href,
        hash: location.hash,
        sig: this.sig(),
        dialogs: dialogCount(),
        expanded: el ? el.getAttribute('aria-expanded') : null,
        detailsOpen: details ? details.open : null,
        invalid: invalidCount(el?.form || el?.closest('form')),
        present: Boolean(el && el.isConnected),
      };
    },
    links() {
      return Array.from(document.querySelectorAll('a[href], area[href]'))
        .map((a) => a.href)
        .filter(Boolean);
    },
    snap(id) {
      const el = byId(id);
      if (!el) return null;
      const cs = getComputedStyle(el);
      let contrast = null;
      try {
        const c = window.__siteAudit?.color?.textContrast?.(el);
        if (c) contrast = { ratio: Math.round(c.ratio * 100) / 100, threshold: c.threshold, pass: c.pass, uncertain: c.uncertain };
      } catch {
        contrast = null;
      }
      return {
        color: cs.color,
        backgroundColor: cs.backgroundColor,
        backgroundImage: cs.backgroundImage === 'none' ? 'none' : cs.backgroundImage.slice(0, 200),
        borderColor: cs.borderTopColor,
        borderWidth: cs.borderTopWidth,
        outline: `${cs.outlineStyle} ${cs.outlineWidth} ${cs.outlineColor}`,
        outlineOffset: cs.outlineOffset,
        boxShadow: cs.boxShadow,
        textDecoration: cs.textDecorationLine,
        opacity: cs.opacity,
        cursor: cs.cursor,
        transform: cs.transform,
        filter: cs.filter,
        fontWeight: cs.fontWeight,
        focused: document.activeElement === el,
        focusVisible: el.matches(':focus-visible'),
        hovered: el.matches(':hover'),
        contrast,
      };
    },
    blur() {
      document.activeElement?.blur?.();
    },
    formFields(id) {
      const el = byId(id);
      const form = el?.form || el?.closest('form');
      if (!form) return [];
      return Array.from(form.elements)
        .filter((f) => f.matches('input, select, textarea') && !f.disabled && !f.readOnly)
        .map((f) => ({
          id: tag(f),
          tag: f.localName,
          type: (f.getAttribute('type') || (f.localName === 'input' ? 'text' : f.localName)).toLowerCase(),
          name: f.getAttribute('name') || '',
          label: nameOf(f),
          autocomplete: f.getAttribute('autocomplete') || '',
          required: f.required,
          minLength: f.minLength > 0 ? f.minLength : null,
          maxLength: f.maxLength > 0 ? f.maxLength : null,
          min: f.getAttribute('min'),
          max: f.getAttribute('max'),
          pattern: f.getAttribute('pattern'),
          checked: f.checked === true,
          value: f.localName === 'select' ? f.value : null,
          options:
            f.localName === 'select'
              ? Array.from(f.options).map((o, i) => ({ i, value: o.value, disabled: o.disabled, selected: o.selected }))
              : null,
          visible: visible(f),
        }));
    },
    selectOptions(id) {
      const el = byId(id);
      if (!el || el.localName !== 'select') return null;
      return Array.from(el.options).map((o, i) => ({ i, value: o.value, disabled: o.disabled, selected: o.selected }));
    },
  };
}

/** Script injected into every frame of a sweep context. */
const SWEEP_INIT_SCRIPT = `(${sweepKit.toString()})(${JSON.stringify({ controlSelector: CONTROL_SELECTOR, css: TRANSITION_OFF_CSS })});`;

/**
 * Short, stable hash.
 * @param {...string} parts - Parts.
 * @returns {string} 8 hex chars.
 */
function hash8(...parts) {
  return createHash('sha256').update(parts.join('\0')).digest('hex').slice(0, 8);
}

/**
 * Directory-safe slug of a page URL.
 * @param {string} url - Page URL.
 * @returns {string} Slug.
 */
export function pageSlug(url) {
  const u = new URL(url);
  const trimmed = u.pathname.replace(/^\/+|\/+$/g, '');
  const p = trimmed.replace(/[^a-z0-9._-]+/gi, '_') || 'home';
  // Paths that lose characters (or carry a query) get a hash, so /a/b and /a_b never share a directory.
  return p === trimmed && !u.search ? p.slice(0, 80) : `${p.slice(0, 60)}-${hash8(u.pathname, u.search)}`;
}

/**
 * Identity of a control within a page: state path, selector and name.
 * @param {string} page - Page URL.
 * @param {Array<{selector: string, name: string}>} statePath - Triggers leading to the state.
 * @param {{selector: string, name: string}} c - Control.
 * @returns {string} Row id.
 */
export function controlId(page, statePath, c) {
  return `I-${hash8(page, statePath.map((s) => `${s.selector}|${s.name}`).join('>'), c.selector, c.name)}`;
}

/**
 * Clearly fake value for a form field, by type, autocomplete hint and name.
 * @param {{type: string, name: string, label: string, autocomplete: string, minLength: number|null, maxLength: number|null, min: string|null, max: string|null}} f - Field facts.
 * @returns {string|null} Value, or null when the field cannot be filled with a plain value.
 */
export function fakeValue(f) {
  const hint = `${f.autocomplete} ${f.name} ${f.label}`.toLowerCase();
  const num = (v, d) => (v !== null && v !== '' && Number.isFinite(Number(v)) ? Number(v) : d);
  let v;
  switch (f.type) {
    case 'email':
      v = 'site-audit.test@example.com';
      break;
    case 'tel':
      v = '+15550100';
      break;
    case 'url':
      v = 'https://example.com/site-audit-test';
      break;
    case 'number':
    case 'range': {
      const lo = num(f.min, 1);
      const hi = num(f.max, lo + 10);
      v = String(Math.min(Math.max(lo, 1), hi));
      break;
    }
    case 'date':
      v = '2030-01-15';
      break;
    case 'time':
      v = '12:00';
      break;
    case 'datetime-local':
      v = '2030-01-15T12:00';
      break;
    case 'month':
      v = '2030-01';
      break;
    case 'week':
      v = '2030-W03';
      break;
    case 'color':
      v = '#336699';
      break;
    case 'password':
      v = 'Site-Audit-Test-Only-1';
      break;
    case 'search':
      v = 'site audit test';
      break;
    case 'textarea':
      v = 'Site audit test message. This is automated test data; please ignore it.';
      break;
    default:
      if (/e-?mail/.test(hint)) v = 'site-audit.test@example.com';
      else if (/phone|tel|mobile/.test(hint)) v = '+15550100';
      else if (/postal|zip/.test(hint)) v = '00000';
      else if (/url|website|homepage/.test(hint)) v = 'https://example.com/site-audit-test';
      else if (/company|organi[sz]ation|business/.test(hint)) v = 'Site Audit Test Org';
      else if (/family|last|surname/.test(hint)) v = 'Test';
      else if (/given|first/.test(hint)) v = 'Site Audit';
      else if (/name/.test(hint)) v = 'Site Audit Test';
      else if (/city|town/.test(hint)) v = 'Testville';
      else if (/address|street/.test(hint)) v = '1 Test Street';
      else if (/message|comment|question|enquiry|inquiry|details|description/.test(hint))
        v = 'Site audit test message. This is automated test data; please ignore it.';
      else v = 'Site audit test';
  }
  if (f.minLength && v.length < f.minLength) v = v.padEnd(f.minLength, '.');
  if (f.maxLength && v.length > f.maxLength) v = v.slice(0, f.maxLength);
  return v;
}

/**
 * Pre-press verdict: why a control must not be pressed, or the outcome it gets without a press.
 * @param {object} c - Inventory row.
 * @param {string} origin - Audited origin.
 * @returns {{press: boolean, outcome: string|null, signals: string[]}} Verdict.
 */
export function pressVerdict(c, origin) {
  if (c.disabled) return { press: false, outcome: 'skipped:disabled', signals: [] };
  const cv = clickVerdict(c.name);
  if (!cv.press) return { press: false, outcome: `skipped:${cv.reason}`, signals: [] };
  if (c.kind === 'file') return { press: false, outcome: 'skipped:file-input', signals: [] };
  if (c.kind === 'link' && c.href) {
    const v = urlVerdict(c.href, { origin });
    if (v.reason === 'mailto' || v.reason === 'tel') return { press: false, outcome: 'external', signals: [v.reason] };
    if (v.reason === 'off-site') return { press: false, outcome: 'external', signals: ['off-site'] };
    if (v.reason === 'non-http') return { press: false, outcome: 'skipped:non-http-link', signals: [] };
    if (v.reason === 'skip-pattern' || v.reason === 'deny-pattern') return { press: false, outcome: `skipped:${v.reason}`, signals: [] };
  }
  return { press: true, outcome: null, signals: [] };
}

/**
 * Pick the single outcome of a press from everything observed (priority order, most specific first).
 * @param {object} o - Observations.
 * @returns {string} Outcome.
 */
export function classifyOutcome(o) {
  if (o.popups > 0) return 'popup';
  if (o.downloads > 0) return 'download';
  if (o.nativeDialogs > 0 || o.dialogsAfter > o.dialogsBefore) return 'dialog';
  if (o.blockedWrites > 0) return 'blocked_write';
  if (o.navigatedTo) return o.navigatedOffSite ? 'external' : `navigated:${o.navigatedTo}`;
  if (o.external > 0) return 'external';
  if (o.consoleErrors > 0) return 'console_error';
  if (o.kind === 'submit' && o.invalidAfter > 0) return 'form_validation';
  if (o.kind === 'field' && o.invalidAfter > o.invalidBefore) return 'form_validation';
  if (o.expandedChanged) return 'expanded';
  if (o.sigChanged) return 'panel';
  return 'no_op';
}

/**
 * Clear what earlier presses stored: every cookie of the context, and the target origin's local storage,
 * IndexedDB, cache storage and service-worker registrations (CDP Storage.clearDataForOrigin). Session storage
 * is per tab, so a fresh page already starts without it. Failures are ignored: a reset is best effort and the
 * press still runs.
 * @param {import('playwright').BrowserContext} context - Context.
 * @param {import('playwright').Page} page - A fresh page of that context (any CDP target of it will do).
 * @param {string} origin - Target origin.
 * @returns {Promise<void>} Resolves when cleared.
 */
async function resetStorage(context, page, origin) {
  await context.clearCookies().catch(() => {});
  let cdp = null;
  try {
    cdp = await context.newCDPSession(page);
    await cdp.send('Storage.clearDataForOrigin', {
      origin,
      storageTypes: 'local_storage,indexeddb,websql,cache_storage,service_workers',
    });
  } catch {
    // Non-Chromium browsers have no CDP; cookies are still cleared.
  } finally {
    if (cdp) await cdp.detach().catch(() => {});
  }
}

/**
 * Mark elements that carry click, pointer or key listeners but match no control selector (CDP getEventListeners).
 * @param {import('playwright').BrowserContext} context - Context.
 * @param {import('playwright').Page} page - Page.
 * @returns {Promise<{scanned: number, marked: number, capped: boolean, error: string|null}>} Scan facts.
 */
async function markListeners(context, page) {
  let cdp = null;
  const res = { scanned: 0, marked: 0, capped: false, error: null };
  try {
    cdp = await context.newCDPSession(page);
    const { result } = await cdp.send('Runtime.evaluate', {
      expression: `(() => {
        const sel = ${JSON.stringify(CONTROL_SELECTOR)};
        const out = [];
        for (const el of document.body ? document.body.querySelectorAll('*') : []) {
          if (el.matches(sel) || el.closest('a[href], button, summary, select, textarea, label')) continue;
          const r = el.getBoundingClientRect();
          if (r.width < 2 || r.height < 2) continue;
          out.push(el);
        }
        return out;
      })()`,
      objectGroup: 'sa-listeners',
    });
    const { result: props } = await cdp.send('Runtime.getProperties', { objectId: result.objectId, ownProperties: true });
    const els = props.filter((p) => /^\d+$/.test(p.name) && p.value?.objectId);
    res.capped = els.length > LISTENER_SCAN_MAX;
    for (const p of els.slice(0, LISTENER_SCAN_MAX)) {
      res.scanned += 1;
      const { listeners } = await cdp.send('DOMDebugger.getEventListeners', { objectId: p.value.objectId, depth: 0 });
      if (!listeners.some((l) => LISTENER_TYPES.has(l.type))) continue;
      await cdp.send('Runtime.callFunctionOn', {
        objectId: p.value.objectId,
        functionDeclaration: 'function () { this.setAttribute("data-sa-listener", "1"); }',
      });
      res.marked += 1;
    }
    await cdp.send('Runtime.releaseObjectGroup', { objectGroup: 'sa-listeners' }).catch(() => {});
  } catch (error) {
    res.error = String(error?.message ?? error).split('\n')[0].slice(0, 200);
  } finally {
    await cdp?.detach().catch(() => {});
  }
  return res;
}

/**
 * Screenshot of an element's bounding box plus CROP_PAD on each side, clamped to the viewport.
 * @param {import('playwright').Page} page - Page.
 * @param {string} id - data-sa-id.
 * @param {string} file - PNG path.
 * @returns {Promise<string|null>} File, or null when the element has no visible box.
 */
async function cropElement(page, id, file) {
  const loc = page.locator(`[data-sa-id="${id}"]`).first();
  await loc.scrollIntoViewIfNeeded({ timeout: 2000 }).catch(() => {});
  const box = await loc.boundingBox().catch(() => null);
  const vp = page.viewportSize();
  if (!box || !vp) return null;
  const x = Math.max(0, Math.floor(box.x - CROP_PAD));
  const y = Math.max(0, Math.floor(box.y - CROP_PAD));
  const w = Math.min(vp.width, Math.ceil(box.x + box.width + CROP_PAD)) - x;
  const h = Math.min(vp.height, Math.ceil(box.y + box.height + CROP_PAD)) - y;
  if (w < 2 || h < 2) return null;
  fs.mkdirSync(path.dirname(file), { recursive: true });
  await page.screenshot({ path: file, clip: { x, y, width: w, height: h }, timeout: 10000 });
  return file;
}

/**
 * Parse a positive integer flag.
 * @param {string|undefined} v - Raw value.
 * @param {number} d - Default.
 * @param {string} flag - Flag name for the error.
 * @param {number} [min] - Minimum.
 * @returns {number} Value.
 */
function intFlag(v, d, flag, min = 1) {
  if (v === undefined) return d;
  const n = Number(v);
  if (!Number.isInteger(n) || n < min) throw new UsageError(`${flag} must be an integer >= ${min}: ${v}`);
  return n;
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
      pages: { type: 'string' },
      width: { type: 'string' },
      scheme: { type: 'string' },
      'max-controls': { type: 'string' },
      'max-states': { type: 'string' },
      'max-depth': { type: 'string' },
      crops: { type: 'string' },
    },
  });
  const width = intFlag(opts.width, 1440, '--width', 200);
  const scheme = opts.scheme ?? 'light';
  if (scheme !== 'light' && scheme !== 'dark') throw new UsageError(`--scheme must be light or dark: ${scheme}`);
  const maxControls = intFlag(opts.maxControls, 150, '--max-controls');
  const maxStates = intFlag(opts.maxStates, 20, '--max-states');
  const maxDepth = intFlag(opts.maxDepth, 2, '--max-depth', 0);
  const crops = opts.crops ?? 'all';
  if (!['all', 'default', 'none'].includes(crops)) throw new UsageError(`--crops must be all, default or none: ${crops}`);
  const origin = opts.origin;

  const paths = prepareOut(opts.out);
  const doc = fs.existsSync(paths.pages) ? loadPagesDoc(paths.pages) : emptyPagesDoc();
  const round = doc.round || 1;
  const pageMeta = new Map(doc.pages.map((p) => [p.url, p]));

  // Pages to sweep.
  let targets;
  if (opts.pages !== undefined) {
    targets = [];
    for (const raw of opts.pages.split(',').map((s) => s.trim()).filter(Boolean)) {
      const v = urlVerdict(raw, { origin, base: origin });
      if (!v.visit) throw new UsageError(`--pages entry cannot be swept (${v.reason}): ${raw}`);
      if (!targets.includes(v.url)) targets.push(v.url);
    }
    if (!targets.length) throw new UsageError('--pages is empty');
  } else {
    targets = doc.pages
      .filter(
        (p) =>
          !p.error &&
          !p.redirectedTo &&
          (p.status === null || (p.status >= 200 && p.status < 400)) &&
          (!p.contentType || /html/i.test(p.contentType))
      )
      .map((p) => p.url);
    if (!targets.length) targets = [opts.url];
  }
  const alreadySwept = new Set(doc.swept ?? []);
  if (opts.resume) targets = targets.filter((u) => !alreadySwept.has(u));
  const overCap = targets.slice(opts.maxPages);
  targets = targets.slice(0, opts.maxPages);

  // Without --resume, rows and gaps of the pages swept now are replaced.
  const targetSet = new Set(targets);
  if (!opts.resume && fs.existsSync(paths.interactions)) {
    const keep = readJsonl(paths.interactions).filter((r) => !targetSet.has(r.page));
    writeJsonlAtomic(paths.interactions, keep);
  }
  updateJson(paths.pages, emptyPagesDoc(), (d) => {
    const base = emptyPagesDoc();
    for (const k of Object.keys(base)) if (d[k] === undefined || d[k] === null) d[k] = base[k];
    d.gaps = d.gaps.filter((g) => !(g.sub === SUB && (targetSet.has(g.page) || g.reason === 'max-pages cap reached')));
    for (const u of overCap) d.gaps.push({ item: u, reason: 'max-pages cap reached', sub: SUB, page: u, round });
    if (!opts.resume) d.states = d.states.filter((s) => !targetSet.has(s.url));
  });

  // Link outcomes are deterministic: a link with the same href and name pressed on an earlier page is reused.
  const linkOutcomes = new Map();
  for (const r of readJsonl(paths.interactions))
    if (r.kind === 'link' && r.href && r.statePath?.length === 0 && r.outcome && !r.reusedFrom)
      linkOutcomes.set(`${r.href}|${r.name}`, r);

  const limiter = createRateLimiter(opts.rate);
  const totals = { pages: 0, failed: 0, controls: 0, pressed: 0, outcomes: {}, newUrls: 0, newStates: 0, gaps: overCap.length };
  const browser = await launchBrowser();
  try {
    for (const url of targets) {
      const res = await sweepPage({ browser, url, opts, origin, limiter, width, scheme, maxControls, maxStates, maxDepth, crops, paths, round, linkOutcomes });
      totals.pages += res.loaded ? 1 : 0;
      totals.failed += res.loaded ? 0 : 1;
      totals.controls += res.rows.length;
      totals.pressed += res.rows.filter((r) => r.pressed).length;
      for (const r of res.rows) totals.outcomes[r.outcome.split(':')[0]] = (totals.outcomes[r.outcome.split(':')[0]] ?? 0) + 1;
      appendJsonl(paths.interactions, res.rows);

      // Merge into pages.json: new URLs into the frontier, states, the swept list and this page's gaps.
      updateJson(paths.pages, emptyPagesDoc(), (d) => {
        const base = emptyPagesDoc();
        for (const k of Object.keys(base)) if (d[k] === undefined || d[k] === null) d[k] = base[k];
        const known = new Set([...d.pages.map((p) => p.url), ...d.pages.map((p) => p.redirectedTo).filter(Boolean), ...d.frontier]);
        const depth = (pageMeta.get(url)?.depth ?? 0) + 1;
        for (const [nu, from] of res.newUrls) {
          if (known.has(nu)) continue;
          known.add(nu);
          d.frontier.push(nu);
          d.frontierMeta[nu] = { depth, discoveredFrom: url, via: 'sweep', inSitemap: false, linkedFrom: [url], control: from };
          totals.newUrls += 1;
        }
        const haveState = new Set(d.states.map((s) => s.key));
        for (const s of res.states) {
          if (haveState.has(s.key)) continue;
          d.states.push(s);
          totals.newStates += 1;
        }
        if (res.loaded && !d.swept.includes(url)) d.swept.push(url);
        d.gaps = d.gaps.filter((g) => !(g.sub === SUB && g.page === url));
        for (const g of res.gaps) d.gaps.push({ ...g, sub: SUB, page: url, round });
        d.updatedAt = new Date().toISOString();
      });
      totals.gaps += res.gaps.length;
      process.stderr.write(`[sweep] ${url}: ${res.rows.length} controls, ${res.states.length} states, ${res.newUrls.size} same-origin URLs seen\n`);
    }
  } finally {
    await browser.close().catch(() => {});
  }
  updateJson(paths.run, {}, (run) => {
    run.updatedAt = new Date().toISOString();
    run.sweep = { round, pages: totals.pages, failed: totals.failed, controls: totals.controls, width, scheme, at: run.updatedAt };
  });
  process.stdout.write(`${JSON.stringify({ sub: SUB, round, width, scheme, ...totals, out: paths.out }, null, 2)}\n`);
  if (targets.length && totals.pages === 0) throw new GateError('no page could be loaded for the sweep');
  return 0;
}

/**
 * Sweep one page: explore its states breadth-first, inventory and read every control once, press each.
 * @param {object} p - Inputs.
 * @returns {Promise<{loaded: boolean, rows: object[], states: object[], gaps: object[], newUrls: Map<string, string>}>} Results.
 */
async function sweepPage(p) {
  const { browser, url, opts, origin, limiter, width, scheme, maxControls, maxStates, maxDepth, crops, paths, round, linkOutcomes } = p;
  const slug = pageSlug(url);
  const shotDir = path.join(paths.screenshots, 'sweep', slug);
  const rel = (f) => (f ? path.relative(paths.out, f) : null);
  const rows = [];
  const states = [];
  const gaps = [];
  const newUrls = new Map();
  const seenKeys = new Set();
  const seenSigs = new Set();
  let loaded = false;

  const { context, events } = await newContext(browser, {
    width,
    scheme,
    stubWrites: opts.stubWrites,
    allowThirdParty: opts.allowThirdParty,
    limiter,
    origin,
  });
  await context.addInitScript({ content: SWEEP_INIT_SCRIPT });
  // Press guard: while a press is armed on a page, main-frame GET navigations are recorded and cancelled, so the
  // press reports where it would go without leaving (or loading) anything. Writes fall through to the blocker.
  const armed = new Map();
  await context.route('**/*', (route) => {
    const req = route.request();
    let pg = null;
    try {
      pg = req.frame().page();
    } catch {
      pg = null;
    }
    const st = pg ? armed.get(pg) : null;
    if (st && req.isNavigationRequest() && req.method() === 'GET' && req.frame() === pg.mainFrame()) {
      st.navigations.push(req.url());
      return route.abort('aborted').catch(() => {});
    }
    return route.fallback().catch(() => {});
  });

  const addUrl = (raw, from) => {
    const v = urlVerdict(raw, { origin });
    if (v.visit && v.url !== url && !newUrls.has(v.url)) newUrls.set(v.url, from);
  };

  /**
   * Open the page in a fresh tab and replay a state path.
   * @param {Array<{selector: string, name: string, tag: string}>} statePath - Triggers.
   * @param {{scroll?: boolean}} [o] - Scroll while settling (inventory pages).
   * @returns {Promise<{page: import('playwright').Page|null, error: string|null, console: string[]}>} Page.
   */
  const open = async (statePath, o = {}) => {
    const page = await context.newPage();
    // Every fresh page starts as a first visit: a press that stored something (a consent banner's choice, a
    // dismissed promo) must not hide controls or break state replay for the presses after it.
    await resetStorage(context, page, origin);
    const consoleErrors = [];
    page.on('console', (m) => {
      if (m.type() === 'error') consoleErrors.push(m.text().slice(0, 300));
    });
    page.on('pageerror', (e) => consoleErrors.push(String(e?.message ?? e).slice(0, 300)));
    try {
      const { response } = await gotoWithRetry(page, url, { timeout: 30000 });
      if (response && response.status() >= 400) throw new Error(`HTTP ${response.status()}`);
      await settle(page, { readyMs: 8000, idleMs: 2000, scroll: o.scroll === true, stableMs: 2000, animMs: 500 });
      for (const step of statePath) {
        const id = await page.evaluate((ref) => window.__saSweep.find(ref), step);
        if (!id) throw new Error(`state replay: control not found: ${step.name}`);
        await page.locator(`[data-sa-id="${id}"]`).first().click({ timeout: 5000 });
        await settle(page, { readyMs: 3000, idleMs: 1000, scroll: false, stableMs: 1500, animMs: 300 });
      }
      return { page, error: null, console: consoleErrors };
    } catch (error) {
      await page.close().catch(() => {});
      return { page: null, error: String(error?.message ?? error).split('\n')[0].slice(0, 300), console: consoleErrors };
    }
  };

  /**
   * Press one control in a fresh page and observe what happens.
   * @param {object} row - Interaction row (mutated).
   * @param {Array<object>} statePath - State path.
   * @returns {Promise<{afterSig: string|null}>} Signature after the press.
   */
  const press = async (row, statePath) => {
    const { page, error, console: consoleErrors } = await open(statePath);
    if (!page) {
      row.outcome = 'skipped:state-unavailable';
      row.error = error;
      gaps.push({ item: `${row.selector} (${row.name})`, reason: `skipped:state-unavailable: ${error}` });
      return { afterSig: null };
    }
    try {
      const ref = { selector: row.selector, name: row.name, tag: row.tag };
      let id = await page.evaluate((r) => window.__saSweep.find(r), ref);
      if (!id) {
        await settle(page, { readyMs: 2000, idleMs: 1000, scroll: true, stableMs: 1000, animMs: 300 });
        id = await page.evaluate((r) => window.__saSweep.find(r), ref);
      }
      if (!id) {
        row.outcome = 'skipped:not-found';
        gaps.push({ item: `${row.selector} (${row.name})`, reason: 'skipped:not-found: control absent after reload' });
        return { afterSig: null };
      }
      const loc = page.locator(`[data-sa-id="${id}"]`).first();
      // Forms: fill every field with fake data before the submit button is pressed.
      if (row.kind === 'submit') row.form = await fillForm(page, id);
      const before = await page.evaluate((x) => window.__saSweep.probe(x), id);
      const counts = {
        blockedWrites: events.blockedWrites.length,
        popups: events.popups.length,
        downloads: events.downloads.length,
        dialogs: events.dialogs.length,
        external: events.external.length,
        console: consoleErrors.length,
      };
      const beforeFile = path.join(shotDir, `${row.id}-before.png`);
      const beforeShot = await fullPageShot(page, beforeFile).catch(() => null);
      await page.evaluate(() => window.scrollTo(0, 0)).catch(() => {});
      const st = { navigations: [] };
      armed.set(page, st);
      let actionError = null;
      try {
        actionError = await act(page, loc, row, id);
        await sleep(250);
        await page.waitForLoadState('domcontentloaded', { timeout: 3000 }).catch(() => {});
        await settle(page, { readyMs: 3000, idleMs: 1500, scroll: false, stableMs: 1500, animMs: 300 });
      } finally {
        armed.delete(page);
      }
      if (actionError) {
        row.outcome = `skipped:press-failed`;
        row.error = actionError;
        gaps.push({ item: `${row.selector} (${row.name})`, reason: `skipped:press-failed: ${actionError}` });
        return { afterSig: null };
      }
      const after = page.isClosed() ? null : await page.evaluate((x) => window.__saSweep.probe(x), id).catch(() => null);
      const httpNavs = st.navigations.filter((u) => /^https?:/i.test(u));
      // A same-document URL change (history.pushState) counts as a navigation too; a hash change does not.
      let navRaw = httpNavs[0] ?? null;
      if (!navRaw && after && /^https?:/i.test(after.url) && stripHash(after.url) !== stripHash(before.url)) navRaw = after.url;
      const navigatedTo = navRaw ? (normalizeUrl(navRaw) ?? navRaw) : null;
      let navigatedOffSite = false;
      if (navigatedTo) {
        try {
          navigatedOffSite = new URL(navigatedTo).origin !== origin;
        } catch {
          navigatedOffSite = false;
        }
      }
      const obs = {
        kind: row.kind,
        popups: events.popups.length - counts.popups,
        downloads: events.downloads.length - counts.downloads,
        nativeDialogs: events.dialogs.length - counts.dialogs,
        dialogsBefore: before.dialogs,
        dialogsAfter: after?.dialogs ?? before.dialogs,
        blockedWrites: events.blockedWrites.length - counts.blockedWrites,
        navigatedTo,
        navigatedOffSite,
        external: events.external.length - counts.external,
        consoleErrors: consoleErrors.length - counts.console,
        invalidBefore: before.invalid,
        invalidAfter: after?.invalid ?? 0,
        expandedChanged:
          Boolean(after) && ((before.expanded !== null && after.expanded !== before.expanded) || (before.detailsOpen !== null && after.detailsOpen !== before.detailsOpen)),
        sigChanged: Boolean(after) && after.sig !== before.sig,
      };
      row.outcome = classifyOutcome(obs);
      row.pressed = true;
      row.signals = Object.entries(obs)
        .filter(([k, v]) => !['kind', 'dialogsBefore', 'dialogsAfter', 'invalidBefore', 'navigatedOffSite'].includes(k) && v)
        .map(([k, v]) => (v === true ? k : `${k}:${v}`));
      if (after && after.hash !== before.hash) row.signals.push(`hash:${after.hash || '(none)'}`);
      if (navigatedTo) row.navigatedTo = navigatedTo;
      if (obs.blockedWrites) row.blockedWrites = events.blockedWrites.slice(counts.blockedWrites).map((w) => ({ method: w.method, url: w.url, action: w.action }));
      if (obs.popups) row.popups = events.popups.slice(counts.popups);
      if (obs.nativeDialogs) row.dialogs = events.dialogs.slice(counts.dialogs);
      if (obs.consoleErrors) row.consoleErrors = consoleErrors.slice(counts.console, counts.console + 10);
      if (navigatedTo && !navigatedOffSite) addUrl(navigatedTo, row.id);
      for (const pop of row.popups ?? []) if (pop.url) addUrl(pop.url, row.id);
      if (after && ['panel', 'expanded', 'dialog'].includes(row.outcome)) {
        for (const l of await page.evaluate(() => window.__saSweep.links()).catch(() => [])) addUrl(l, row.id);
      }
      let afterShot = null;
      if (!page.isClosed()) afterShot = await fullPageShot(page, path.join(shotDir, `${row.id}-after.png`)).catch(() => null);
      row.shots = { before: rel(beforeShot?.file), after: rel(afterShot?.file) };
      if (beforeShot?.code || afterShot?.code) row.signals.push('capture-short');
      return { afterSig: after?.sig ?? null };
    } catch (err) {
      // A page that reloads, redirects or tears down the sweep helpers mid-press rejects an evaluate. The control
      // still gets an outcome and a gap, and the sweep moves on to the next one.
      const msg = String(err?.message ?? err).split('\n')[0].slice(0, 300);
      row.error = msg;
      if (row.pressed) {
        row.signals.push('after-press-error');
        return { afterSig: null };
      }
      row.outcome = 'skipped:press-failed';
      gaps.push({ item: `${row.selector} (${row.name})`, reason: `skipped:press-failed: ${msg}` });
      return { afterSig: null };
    } finally {
      await page.close().catch(() => {});
    }
  };

  /**
   * Probe a submit control's form with nothing filled in, in its own fresh page: does the form validate?
   * @param {object} row - Submit row (mutated: row.validation).
   * @param {Array<object>} statePath - State path.
   * @returns {Promise<void>} Resolves when probed.
   */
  const probeEmptySubmit = async (row, statePath) => {
    const { page } = await open(statePath);
    if (!page) return;
    try {
      const id = await page.evaluate((r) => window.__saSweep.find(r), { selector: row.selector, name: row.name, tag: row.tag });
      if (!id) return;
      const fields = await page.evaluate((x) => window.__saSweep.formFields(x), id);
      if (!fields.length) return;
      const writes = events.blockedWrites.length;
      const st = { navigations: [] };
      armed.set(page, st);
      try {
        await page.locator(`[data-sa-id="${id}"]`).first().click({ timeout: 3000 });
        await sleep(400);
        await settle(page, { readyMs: 2000, idleMs: 1000, scroll: false, stableMs: 1000, animMs: 300 });
      } finally {
        armed.delete(page);
      }
      const after = await page.evaluate((x) => window.__saSweep.probe(x), id).catch(() => null);
      const wrote = events.blockedWrites.length > writes || st.navigations.length > 0;
      row.validation = {
        emptySubmit: wrote ? 'submitted' : after && after.invalid > 0 ? 'blocked_by_validation' : 'no_submission',
        invalidFields: after?.invalid ?? null,
        required: fields.filter((f) => f.required).length,
      };
    } catch (error) {
      row.validation = { emptySubmit: 'error', error: String(error?.message ?? error).split('\n')[0].slice(0, 200) };
    } finally {
      await page.close().catch(() => {});
    }
  };

  try {
    const queue = [{ path: [], depth: 0, key: 'base' }];
    let explored = 0;
    while (queue.length) {
      const state = queue.shift();
      explored += 1;
      const { page, error } = await open(state.path, { scroll: true });
      if (!page) {
        gaps.push({ item: state.depth ? `state ${state.key}` : url, reason: `${state.depth ? 'state' : 'page'} could not be loaded: ${error}` });
        if (state.depth === 0) break;
        continue;
      }
      if (state.depth === 0) loaded = true;
      const pending = [];
      try {
        const sig = await page.evaluate(() => window.__saSweep.sig());
        seenSigs.add(sig);
        const lst = await markListeners(context, page);
        if (lst.error) gaps.push({ item: `listener scan ${state.key}`, reason: `CDP listener detection failed: ${lst.error}` });
        if (lst.capped) gaps.push({ item: `listener scan ${state.key}`, reason: `CDP listener detection capped at ${LISTENER_SCAN_MAX} elements` });
        for (const l of await page.evaluate(() => window.__saSweep.links())) addUrl(l, state.key);
        const inventory = await page.evaluate(() => window.__saSweep.inventory());
        for (const c of inventory) {
          const key = `${c.selector}|${c.name}`;
          if (seenKeys.has(key)) continue;
          seenKeys.add(key);
          const row = {
            id: controlId(url, state.path, c),
            page: url,
            round,
            width,
            scheme,
            state: state.key,
            statePath: state.path,
            kind: c.kind,
            panelType: c.panelType,
            listener: c.listener,
            selector: c.selector,
            name: c.name,
            tag: c.tag,
            role: c.role,
            type: c.type,
            href: c.href ? (normalizeUrl(c.href) ?? c.href) : null,
            target: c.target,
            disabled: c.disabled,
            active: c.active,
            form: c.form,
            rect: c.rect,
            states: null,
            crops: {},
            outcome: null,
            pressed: false,
            signals: [],
            at: new Date().toISOString(),
            _sa: c.id,
          };
          if (rows.length + pending.length >= maxControls) {
            row.outcome = 'skipped:max-controls';
            gaps.push({ item: `${c.selector} (${c.name})`, reason: `skipped:max-controls: more than ${maxControls} controls on the page` });
          }
          pending.push(row);
        }
        await readStates(page, pending.filter((r) => !r.outcome), { shotDir, crops, rel });
      } catch (err) {
        // The state loaded but its inventory could not be read (a self-reload, a redirect, helpers torn down).
        // Its controls are dropped, so a later state may still inventory them; the base state counts as unloaded.
        const msg = String(err?.message ?? err).split('\n')[0].slice(0, 300);
        for (const r of pending) seenKeys.delete(`${r.selector}|${r.name}`);
        pending.length = 0;
        if (state.depth === 0) {
          loaded = false;
          gaps.push({ item: url, reason: `page could not be read: ${msg}` });
        } else gaps.push({ item: `state ${state.key}`, reason: `state could not be read: ${msg}` });
      } finally {
        await page.close().catch(() => {});
      }
      if (state.depth === 0 && !loaded) break;

      // Panel triggers first, so the states they open are explored before the rest of the queue.
      pending.sort((a, b) => Number(Boolean(b.panelType)) - Number(Boolean(a.panelType)));
      for (const row of pending) {
        delete row._sa;
        const t0 = Date.now();
        if (!row.outcome) {
          const v = pressVerdict(row, origin);
          if (!v.press) {
            row.outcome = v.outcome;
            row.signals.push(...v.signals);
            if (row.outcome.startsWith('skipped:')) gaps.push({ item: `${row.selector} (${row.name || 'unnamed'})`, reason: row.outcome });
          } else {
            const reuse = row.kind === 'link' && state.depth === 0 && !row.target ? linkOutcomes.get(`${row.href}|${row.name}`) : null;
            if (reuse && reuse.page !== url && reuse.outcome.startsWith('navigated:')) {
              row.outcome = reuse.outcome;
              row.reusedFrom = reuse.id;
              row.signals.push(`reused:${reuse.page}`);
              if (reuse.navigatedTo) row.navigatedTo = reuse.navigatedTo;
            } else {
              if (row.kind === 'submit') await probeEmptySubmit(row, state.path);
              const { afterSig } = await press(row, state.path);
              if (row.kind === 'link' && state.depth === 0 && row.outcome.startsWith('navigated:'))
                linkOutcomes.set(`${row.href}|${row.name}`, row);
              if (afterSig && ['panel', 'expanded', 'dialog'].includes(row.outcome) && !seenSigs.has(afterSig)) {
                seenSigs.add(afterSig);
                const statePath = [...state.path, { selector: row.selector, name: row.name, tag: row.tag }];
                const key = `S-${hash8(url, statePath.map((s) => `${s.selector}|${s.name}`).join('>'))}`;
                const depth = state.depth + 1;
                const canExplore = depth <= maxDepth && explored + queue.length < maxStates;
                states.push({ key, url, path: statePath, depth, sig: afterSig, type: row.outcome, from: row.id, explored: canExplore, round });
                row.opensState = key;
                if (canExplore) queue.push({ path: statePath, depth, key });
                else
                  gaps.push({
                    item: `state ${key} (${row.name})`,
                    reason: depth > maxDepth ? `state not explored: --max-depth ${maxDepth}` : `state not explored: --max-states ${maxStates}`,
                  });
              }
            }
          }
        }
        row.ms = Date.now() - t0;
        rows.push(row);
      }
      flushRunEvents(opts.out, events, SUB);
    }
  } finally {
    flushRunEvents(opts.out, events, SUB);
    await context.close().catch(() => {});
  }
  return { loaded, rows, states, gaps, newUrls };
}

/**
 * Whether a page-coordinate rect lies entirely above or left of the document (a skip link parked off-screen).
 * @param {{x: number, y: number, w: number, h: number}|null} r - Rect.
 * @returns {boolean} True when no pointer can reach it.
 */
function offScreen(r) {
  return Boolean(r) && (r.x + r.w <= 0 || r.y + r.h <= 0);
}

/**
 * URL without its fragment.
 * @param {string} u - URL.
 * @returns {string} URL before '#'.
 */
function stripHash(u) {
  const i = String(u).indexOf('#');
  return i === -1 ? String(u) : String(u).slice(0, i);
}

/**
 * Perform the press for a control's kind. Fields get a fake value then lose focus; selects get another option;
 * everything else is clicked.
 * @param {import('playwright').Page} page - Page.
 * @param {import('playwright').Locator} loc - Control.
 * @param {object} row - Interaction row.
 * @param {string} id - data-sa-id.
 * @returns {Promise<string|null>} Error message when the press could not be performed.
 */
async function act(page, loc, row, id) {
  try {
    if (row.kind === 'field') {
      const [f] = (await page.evaluate((x) => window.__saSweep.formFields(x), id)).filter((x) => x.id === id);
      const value = fakeValue(f ?? { type: row.type || 'text', name: '', label: row.name, autocomplete: '', minLength: null, maxLength: null, min: null, max: null });
      await loc.click({ timeout: 3000 });
      await loc.fill(value, { timeout: 3000 });
      await page.keyboard.press('Tab');
      row.filled = value;
      return null;
    }
    if (row.kind === 'select') {
      const options = (await page.evaluate((x) => window.__saSweep.selectOptions(x), id)) ?? [];
      const pick = options.find((o) => !o.selected && !o.disabled);
      if (!pick) return 'select has no other enabled option';
      await loc.selectOption({ index: pick.i }, { timeout: 3000 });
      row.filled = pick.value;
      return null;
    }
    try {
      if (offScreen(row.rect)) throw new Error('control is outside the page (shown on focus only)');
      await loc.click({ timeout: 2500 });
      row.activation = 'pointer';
    } catch (clickError) {
      // Off-screen until focused (skip links) or covered by another element: activate it the way a keyboard
      // user would. A control that cannot take focus either is reported as press-failed.
      await loc.focus({ timeout: 1500 });
      const focused = await page.evaluate((x) => document.activeElement?.getAttribute('data-sa-id') === x, id);
      if (!focused) throw clickError;
      await page.keyboard.press(row.kind === 'toggle' ? 'Space' : 'Enter');
      row.activation = 'keyboard';
    }
    return null;
  } catch (error) {
    return String(error?.message ?? error).split('\n')[0].slice(0, 200);
  }
}

/**
 * Fill the form that owns a submit control with clearly fake data. File inputs and fields with a pattern that the
 * fake value fails are left as they are and listed.
 * @param {import('playwright').Page} page - Page.
 * @param {string} id - Submit control's data-sa-id.
 * @returns {Promise<{filled: number, skipped: Array<{name: string, reason: string}>}>} What was filled.
 */
async function fillForm(page, id) {
  const fields = await page.evaluate((x) => window.__saSweep.formFields(x), id);
  const out = { filled: 0, skipped: [] };
  const radioGroups = new Set();
  for (const f of fields) {
    const loc = page.locator(`[data-sa-id="${f.id}"]`).first();
    const label = f.name || f.label || f.type;
    try {
      if (f.type === 'submit' || f.type === 'button' || f.type === 'reset' || f.type === 'image') continue;
      if (f.type === 'file') {
        out.skipped.push({ name: label, reason: 'file input' });
        continue;
      }
      if (!f.visible) {
        out.skipped.push({ name: label, reason: 'not visible' });
        continue;
      }
      if (f.type === 'checkbox') {
        if (f.required && !f.checked) await loc.check({ timeout: 3000 });
        out.filled += 1;
        continue;
      }
      if (f.type === 'radio') {
        if (radioGroups.has(f.name)) continue;
        radioGroups.add(f.name);
        if (!fields.some((g) => g.type === 'radio' && g.name === f.name && g.checked)) await loc.check({ timeout: 3000 });
        out.filled += 1;
        continue;
      }
      if (f.tag === 'select') {
        const opt = (f.options ?? []).find((o) => !o.disabled && o.value !== '');
        if (!f.value && opt) await loc.selectOption({ index: opt.i }, { timeout: 3000 });
        out.filled += 1;
        continue;
      }
      const value = fakeValue(f);
      if (f.pattern) {
        let ok = false;
        try {
          ok = new RegExp(`^(?:${f.pattern})$`, 'v').test(value);
        } catch {
          ok = false;
        }
        if (!ok) {
          out.skipped.push({ name: label, reason: `pattern ${f.pattern.slice(0, 60)}` });
          continue;
        }
      }
      await loc.fill(value, { timeout: 3000 });
      out.filled += 1;
    } catch (error) {
      out.skipped.push({ name: label, reason: String(error?.message ?? error).split('\n')[0].slice(0, 120) });
    }
  }
  return out;
}

/**
 * Read default, hover and focus styles for each control (transition-off stylesheet active), with element crops.
 * Defaults are all read before any hover, so a hovered neighbour never leaks into another control's default.
 * @param {import('playwright').Page} page - Inventory page.
 * @param {object[]} rows - Rows (mutated: states, crops). Each carries its live data-sa-id in _sa.
 * @param {{shotDir: string, crops: string, rel: (f: string|null) => string|null}} o - Output options.
 * @returns {Promise<void>} Resolves when read.
 */
async function readStates(page, rows, o) {
  const cropTo = async (row, state) => {
    if (o.crops === 'none' || (o.crops === 'default' && state !== 'default')) return;
    const file = await cropElement(page, row._sa, path.join(o.shotDir, 'crops', `${row.id}-${state}.png`)).catch(() => null);
    if (file) row.crops[state] = o.rel(file);
  };
  for (const row of rows) {
    row.states = { default: await page.evaluate((x) => window.__saSweep.snap(x), row._sa).catch(() => null), hover: null, focus: null, disabled: row.disabled };
    await cropTo(row, 'default');
  }
  for (const row of rows) {
    const loc = page.locator(`[data-sa-id="${row._sa}"]`).first();
    try {
      if (offScreen(row.rect)) throw new Error('control is outside the page (shown on focus only)');
      await loc.hover({ timeout: 2000 });
      row.states.hover = await page.evaluate((x) => window.__saSweep.snap(x), row._sa);
      await cropTo(row, 'hover');
    } catch (error) {
      row.states.hoverError = String(error?.message ?? error).split('\n')[0].slice(0, 160);
    }
    if (!row.disabled) {
      try {
        await loc.focus({ timeout: 2000 });
        row.states.focus = await page.evaluate((x) => window.__saSweep.snap(x), row._sa);
        await cropTo(row, 'focus');
      } catch (error) {
        row.states.focusError = String(error?.message ?? error).split('\n')[0].slice(0, 160);
      } finally {
        await page.evaluate(() => window.__saSweep.blur()).catch(() => {});
      }
    }
  }
  await page.mouse.move(0, 0).catch(() => {});
}

runCli(import.meta.url, main, USAGE);
