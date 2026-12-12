/**
 * site-audit a11y: accessibility probes used by probe.mjs. Not a subcommand (site-audit.sh never dispatches it).
 *
 * - axe-core: resolved from the current directory's node_modules only (the target project). When it resolves,
 *   its bundle is injected with page.evaluate (CDP evaluation, so a strict CSP does not block it) and run with the
 *   wcag2a, wcag2aa, wcag21a, wcag21aa, wcag22aa and best-practice tags. When it does not, the engine is "builtin"
 *   and the caller records "axe: not run"; the built-in probes never claim an axe pass.
 * - Built-in page facts: lang, main landmark count, skip link, live regions, colour-only links, endless animations.
 * - Dialog focus management: open, focus inside, Tab stays inside, Escape closes, focus returns to the trigger.
 * - Reduced motion: endless animations still running under prefers-reduced-motion: reduce.
 * - Reflow: horizontal scrolling at 200% zoom of a 1280 px window (640 CSS px) and at 320 CSS px (WCAG 1.4.10).
 *
 * In-page functions here are serialised by Playwright, so each is self-contained and uses window.__siteAudit
 * (installed by newContext) only through the guarded `kit` lookup.
 */
import fs from 'node:fs';
import path from 'node:path';
import { createRequire } from 'node:module';
import { clickVerdict, gotoWithRetry, guardedPress, newContext, settle, sleep } from './lib.mjs';

/** axe-core tags run: WCAG 2.0, 2.1 and 2.2 A and AA, plus best practice. */
export const AXE_TAGS = Object.freeze(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa', 'wcag22aa', 'best-practice']);

/** Severity of an AXE_VIOLATION row by axe impact (the registry entry says severity follows impact). */
export const AXE_IMPACT_SEVERITY = Object.freeze({ critical: 'P0', serious: 'P1', moderate: 'P2', minor: 'P3' });

/** Dialog triggers tested per page; more are recorded as gaps. */
export const DIALOG_LIMIT = 5;

/**
 * Locate axe-core in the target project: <dir>/node_modules/axe-core/axe.min.js, resolved with Node's own
 * algorithm from `dir` (default process.cwd()), so a parent node_modules also counts.
 * @param {string} [dir] - Project directory.
 * @returns {{engine: 'axe-core'|'builtin', path: string|null, version: string|null, reason: string|null}} Engine facts.
 */
export function resolveAxe(dir = process.cwd()) {
  const req = createRequire(path.join(path.resolve(dir), 'noop.js'));
  let file;
  try {
    file = req.resolve('axe-core/axe.min.js');
  } catch {
    try {
      file = req.resolve('axe-core/axe.js');
    } catch {
      return {
        engine: 'builtin',
        path: null,
        version: null,
        reason: `axe-core not installed in ${path.resolve(dir)}/node_modules: axe not run, built-in probes only`,
      };
    }
  }
  let version = null;
  try {
    version = JSON.parse(fs.readFileSync(path.join(path.dirname(file), 'package.json'), 'utf8')).version ?? null;
  } catch {
    version = null;
  }
  return { engine: 'axe-core', path: file, version, reason: null };
}

/**
 * Inject axe (once per document) and run it.
 * @param {import('playwright').Page} page - Settled page.
 * @param {string} source - axe bundle source.
 * @returns {Promise<{version: string|null, incomplete: number, violations: Array<{id: string, impact: string|null, help: string, helpUrl: string, nodes: Array<{selector: string, summary: string, rect: object|null}>}>}>} Results.
 * @throws {Error} When injection or the run fails (the caller records a gap).
 */
export async function runAxe(page, source) {
  const present = await page.evaluate(() => typeof window.axe?.run === 'function');
  if (!present) await page.evaluate(`${source}\n;void 0;`);
  return page.evaluate(async (tags) => {
    if (typeof window.axe?.run !== 'function') throw new Error('axe bundle did not define window.axe.run');
    const res = await window.axe.run(document, { runOnly: { type: 'tag', values: tags }, resultTypes: ['violations'] });
    const rectOf = (target) => {
      let el = null;
      try {
        el = Array.isArray(target) && target.length === 1 ? document.querySelector(String(target[0])) : null;
      } catch {
        el = null;
      }
      if (!el) return null;
      const b = el.getBoundingClientRect();
      return { x: Math.round(b.x + scrollX), y: Math.round(b.y + scrollY), w: Math.round(b.width), h: Math.round(b.height) };
    };
    return {
      version: window.axe.version ?? null,
      incomplete: Array.isArray(res?.incomplete) ? res.incomplete.length : 0,
      violations: (res?.violations ?? []).map((v) => ({
        id: String(v.id),
        impact: v.impact ?? null,
        help: String(v.help ?? ''),
        helpUrl: String(v.helpUrl ?? ''),
        nodes: (v.nodes ?? []).map((n) => ({
          selector: Array.isArray(n.target) ? n.target.flat().join(' ') : String(n.target ?? ''),
          summary: String(n.failureSummary ?? '').replace(/\s+/g, ' ').slice(0, 200),
          rect: rectOf(n.target),
        })),
      })),
    };
  }, AXE_TAGS);
}

/**
 * In-page: widest element sticking out past the layout viewport, ignoring content inside its own horizontal
 * scroller (those scroll by design). Uses documentElement.clientWidth, which mobile emulation keeps at the device
 * width even when the visual viewport zooms out. A viewport with overflow-x hidden or clip cannot scroll sideways:
 * overflow is then false and clipped true.
 * @returns {{viewport: number, scrollWidth: number, overflow: boolean, clipped: boolean, offender: {selector: string, right: number, rect: object}|null}} Facts.
 */
export function hscrollFacts() {
  const kit = window.__siteAudit;
  const vw = document.documentElement.clientWidth || window.innerWidth;
  const scrollWidth = Math.max(document.documentElement.scrollWidth, document.body ? document.body.scrollWidth : 0);
  const out = { viewport: vw, scrollWidth, overflow: scrollWidth > vw + 1, offender: null, clipped: false };
  // overflow-x: hidden or clip on the viewport (html, or body when html is visible: CSS propagates it) means the
  // user cannot scroll sideways; the wider content is cut off by the page itself, not a scroll defect.
  const htmlX = getComputedStyle(document.documentElement).overflowX;
  const viewportX = htmlX === 'visible' && document.body ? getComputedStyle(document.body).overflowX : htmlX;
  if (out.overflow && /^(?:hidden|clip)$/.test(viewportX)) {
    out.overflow = false;
    out.clipped = true;
  }
  if (!out.overflow || !document.body) return out;
  const clipX = (n) => /^(auto|scroll|hidden|clip)$/.test(getComputedStyle(n).overflowX);
  let best = vw + 1;
  for (const el of document.body.querySelectorAll('*')) {
    const r = el.getBoundingClientRect();
    if (r.width === 0 || r.height === 0 || r.right + scrollX <= best) continue;
    const st = getComputedStyle(el);
    if (st.position === 'fixed' || st.visibility === 'hidden') continue;
    let contained = false;
    for (let a = el.parentElement; a && a !== document.body && a !== document.documentElement; a = a.parentElement) {
      if (clipX(a)) {
        contained = true;
        break;
      }
    }
    if (contained) continue;
    best = r.right + scrollX;
    out.offender = {
      selector: kit ? kit.cssPath(el) : el.localName,
      right: Math.round(best),
      rect: { x: Math.round(r.x + scrollX), y: Math.round(r.y + scrollY), w: Math.round(r.width), h: Math.round(r.height) },
    };
  }
  return out;
}

/**
 * In-page: page-wide accessibility facts. Rows use the probe row shape without url/viewport/scheme.
 * @param {{maxPerCode: number}} opts - Row cap per code.
 * @returns {{rows: Array<{code: string, selector: string, detail: string, rect: object|null}>, capped: Record<string, number>, endless: Array<{selector: string, name: string}>, dialogs: Array<{selector: string, name: string, how: string}>}} Facts.
 */
export function a11yFacts(opts) {
  const kit = window.__siteAudit;
  const sel = (el) => (kit ? kit.cssPath(el) : el.localName);
  const rows = [];
  const capped = {};
  const counts = {};
  const rectOf = (el) => {
    if (!el) return null;
    const b = el.getBoundingClientRect();
    return { x: Math.round(b.x + scrollX), y: Math.round(b.y + scrollY), w: Math.round(b.width), h: Math.round(b.height) };
  };
  const add = (code, el, detail) => {
    counts[code] = (counts[code] ?? 0) + 1;
    if (counts[code] > opts.maxPerCode) {
      capped[code] = (capped[code] ?? 0) + 1;
      return;
    }
    rows.push({ code, selector: el ? sel(el) : 'html', detail, rect: el ? rectOf(el) : null });
  };
  const shown = (el) => {
    if (!el || el.closest('[hidden], template')) return false;
    const st = getComputedStyle(el);
    return st.display !== 'none' && st.visibility !== 'hidden';
  };
  const focusableSel =
    'a[href], area[href], button, input:not([type="hidden"]), select, textarea, summary, iframe, [contenteditable=""], [contenteditable="true"], [tabindex]';

  // lang (WCAG 3.1.1)
  const lang = (document.documentElement.getAttribute('lang') ?? '').trim();
  if (!lang) add('A11Y_LANG_MISSING', null, 'html element has no lang attribute');
  else if (!/^[a-z]{2,3}(?:-[a-z0-9]{1,8})*$/i.test(lang)) add('A11Y_LANG_MISSING', null, `html lang "${lang.slice(0, 40)}" is not a valid language tag`);

  // exactly one main landmark
  const mains = Array.from(document.querySelectorAll('main, [role="main"]')).filter(shown);
  if (mains.length !== 1) add('A11Y_LANDMARK_MAIN', mains[1] ?? null, `${mains.length} main landmarks (expected exactly one)`);

  // skip link before repeated navigation
  const navs = Array.from(document.querySelectorAll('nav, [role="navigation"], header, [role="banner"]')).filter(
    (n) => n.querySelectorAll('a[href]').length >= 3
  );
  if (navs.length) {
    const firsts = Array.from(document.querySelectorAll(focusableSel))
      .filter((el) => el.tabIndex >= 0 && !el.disabled && !el.closest('[hidden], [inert]') && getComputedStyle(el).display !== 'none')
      .slice(0, 3);
    const skip = firsts.find((el) => {
      if (el.localName !== 'a') return false;
      const href = el.getAttribute('href') ?? '';
      if (!href.startsWith('#') || href.length < 2) return false;
      let id;
      try {
        id = decodeURIComponent(href.slice(1));
      } catch {
        id = href.slice(1);
      }
      return Boolean(document.getElementById(id) || document.getElementsByName(id).length);
    });
    if (!skip) add('A11Y_SKIP_LINK', navs[0], 'repeated navigation with no skip link among the first three focusable elements');
  }

  // live regions for dynamic status and validation messages
  const live = document.querySelectorAll(
    '[aria-live]:not([aria-live="off"]), [role="status"], [role="alert"], [role="log"], [role="marquee"], [role="timer"], output'
  );
  if (!live.length) {
    const STATUS = /(?:^|[\s_-])(?:status|toast|snackbar|alert|notice|notification|flash|feedback|error-message|form-error|success-message|validation-message|invalid-feedback)(?:$|[\s_-])/i;
    const statusLike = Array.from(document.querySelectorAll('body [class], body [id]')).find((el) => {
      if (el.closest('svg, script, style, template')) return false;
      return STATUS.test(String(el.getAttribute('class') ?? '')) || STATUS.test(String(el.id ?? ''));
    });
    const novalidate = document.querySelector('form[novalidate]');
    if (statusLike) add('A11Y_LIVE_REGION', statusLike, 'status or message element with no aria-live, role=status or role=alert region on the page');
    else if (novalidate) add('A11Y_LIVE_REGION', novalidate, 'form with custom validation (novalidate) and no live region for its messages');
  }

  // colour-only links inside running text (WCAG 1.4.1)
  if (kit) {
    for (const a of document.querySelectorAll('a[href]')) {
      if (!shown(a)) continue;
      const st = getComputedStyle(a);
      if (st.display !== 'inline') continue;
      const block = a.parentElement;
      if (!block) continue;
      const around = Array.from(block.childNodes)
        .filter((n) => n !== a)
        .map((n) => n.textContent ?? '')
        .join('')
        .trim();
      if (around.length < 3 || !(a.textContent ?? '').trim()) continue;
      const ps = getComputedStyle(block);
      const cue =
        /underline/.test(st.textDecorationLine) ||
        (parseFloat(st.borderBottomWidth) > 0 && st.borderBottomStyle !== 'none') ||
        Math.abs((parseFloat(st.fontWeight) || 400) - (parseFloat(ps.fontWeight) || 400)) >= 200 ||
        st.fontStyle !== ps.fontStyle ||
        kit.color.parseColor(st.backgroundColor)[3] > 0.05 ||
        a.querySelector('img, svg');
      if (cue) continue;
      const fgA = kit.color.composite(a, kit.color.parseColor(st.color));
      const fgP = kit.color.composite(block, kit.color.parseColor(ps.color));
      const ratio = kit.color.contrastRatio(fgA.fg, fgP.fg);
      if (ratio < 3)
        add('A11Y_COLOR_ONLY', a, `link "${(a.textContent ?? '').trim().slice(0, 40)}" differs from surrounding text by colour only, ${ratio.toFixed(2)}:1 (needs 3:1 or a non-colour cue)`);
    }
  }

  // endless animations (checked again under reduced motion by the caller)
  const endless = [];
  for (const anim of document.getAnimations ? document.getAnimations() : []) {
    const t = anim.effect?.getComputedTiming?.();
    const target = anim.effect?.target;
    if (anim.playState !== 'running' || !t || t.iterations !== Infinity || !target || target.nodeType !== 1) continue;
    if (!shown(target)) continue;
    const r = target.getBoundingClientRect();
    if (r.width === 0 || r.height === 0) continue;
    endless.push({ selector: sel(target), name: String(anim.animationName ?? anim.id ?? '') });
    if (endless.length >= 10) break;
  }

  // dialog triggers
  const dialogs = [];
  const seen = new Set();
  const isDialog = (el) => el && (el.localName === 'dialog' || /^(?:dialog|alertdialog)$/.test(el.getAttribute('role') ?? '') || el.getAttribute('aria-modal') === 'true');
  for (const el of document.querySelectorAll('[aria-haspopup="dialog"], [aria-controls], [popovertarget], [commandfor], [data-toggle="modal"], [data-bs-toggle="modal"]')) {
    if (!shown(el)) continue;
    let how = null;
    if (el.getAttribute('aria-haspopup') === 'dialog') how = 'aria-haspopup';
    for (const attr of ['aria-controls', 'popovertarget', 'commandfor']) {
      const ids = (el.getAttribute(attr) ?? '').split(/\s+/).filter(Boolean);
      if (ids.some((id) => isDialog(document.getElementById(id)))) how = attr;
    }
    if (!how && /modal/.test(el.getAttribute('data-toggle') ?? el.getAttribute('data-bs-toggle') ?? '')) how = 'data-toggle';
    if (!how) continue;
    const selector = sel(el);
    if (seen.has(selector)) continue;
    seen.add(selector);
    const name = (el.getAttribute('aria-label') || el.textContent || el.getAttribute('title') || '').replace(/\s+/g, ' ').trim().slice(0, 80);
    dialogs.push({ selector, name, how, rect: rectOf(el) });
  }
  return { rows, capped, endless, dialogs };
}

/**
 * Exercise each dialog trigger on a page: open it, check focus moves inside, Tab stays inside (leaving to the
 * browser chrome is allowed), Escape closes it and focus returns to the trigger. Triggers whose name fails
 * clickVerdict are never pressed, and neither are links whose target urlVerdict refuses or form submit buttons
 * (guardedPress); a navigation a press starts is cancelled. The page is reloaded between triggers when a dialog stays open.
 * @param {import('playwright').Page} page - Settled page.
 * @param {string} url - Page URL (for reloads and gap items).
 * @param {Array<{selector: string, name: string, how: string, rect: object|null}>} triggers - From a11yFacts.
 * @returns {Promise<{rows: Array<{code: string, selector: string, detail: string, rect: object|null}>, gaps: Array<{item: string, reason: string}>, tested: number}>} Results.
 */
export async function testDialogs(page, url, triggers) {
  const rows = [];
  const gaps = [];
  let tested = 0;
  let dirty = false;
  let origin;
  try {
    origin = new URL(url).origin;
  } catch {
    origin = undefined;
  }
  for (const [i, trigger] of triggers.entries()) {
    const item = `${url} dialog trigger ${trigger.selector}`;
    if (i >= DIALOG_LIMIT) {
      gaps.push({ item, reason: `dialog focus not tested: limit of ${DIALOG_LIMIT} triggers per page reached` });
      continue;
    }
    const verdict = clickVerdict(trigger.name);
    if (!verdict.press) {
      gaps.push({ item, reason: `dialog focus not tested: trigger not pressed (${verdict.reason})` });
      continue;
    }
    if (dirty) {
      try {
        await gotoWithRetry(page, url);
        await settle(page, { scroll: false, stableMs: 2000, idleMs: 2000 });
      } catch (error) {
        gaps.push({ item, reason: `dialog focus not tested: reload failed (${String(error?.message ?? error).split('\n')[0].slice(0, 120)})` });
        break;
      }
      dirty = false;
    }
    const before = page.url();
    await page.evaluate(() => {
      for (const el of document.querySelectorAll('[data-site-audit-dialog]')) el.removeAttribute('data-site-audit-dialog');
      window.__saDialogsBefore = new Set(
        Array.from(document.querySelectorAll('dialog[open], [role="dialog"], [role="alertdialog"], [aria-modal="true"]')).filter((d) => {
          const st = getComputedStyle(d);
          const r = d.getBoundingClientRect();
          return st.display !== 'none' && st.visibility !== 'hidden' && r.width > 0 && r.height > 0;
        })
      );
    });
    // Links to skip-pattern or deny-pattern URLs and form submit buttons are never pressed, and a navigation the
    // press starts is cancelled before it is sent.
    const press = await guardedPress(page, trigger.selector, { origin, timeout: 3000, waitMs: 400 });
    if (!press.pressed) {
      const why = press.reason?.startsWith('click failed') ? press.reason.replace(/^click failed: /, 'click failed (') + ')' : `trigger not pressed (${press.reason})`;
      gaps.push({ item, reason: `dialog focus not tested: ${why}` });
      if (press.reason?.startsWith('click failed')) dirty = true;
      continue;
    }
    dirty = true;
    if (press.navigations.length || page.url() !== before) {
      gaps.push({ item, reason: `dialog focus not tested: trigger tried to navigate to ${(press.navigations[0] ?? page.url()).slice(0, 200)} (cancelled)` });
      continue;
    }
    const opened = await page.evaluate(() => {
      const open = Array.from(document.querySelectorAll('dialog[open], [role="dialog"], [role="alertdialog"], [aria-modal="true"]')).filter((d) => {
        const st = getComputedStyle(d);
        const r = d.getBoundingClientRect();
        return st.display !== 'none' && st.visibility !== 'hidden' && r.width > 0 && r.height > 0 && !window.__saDialogsBefore.has(d);
      });
      if (!open.length) return null;
      const d = open[open.length - 1];
      d.setAttribute('data-site-audit-dialog', '1');
      const focusables = d.querySelectorAll('a[href], button:not([disabled]), input:not([disabled]):not([type="hidden"]), select:not([disabled]), textarea:not([disabled]), [tabindex]:not([tabindex="-1"])');
      return { focusables: focusables.length };
    });
    if (!opened) {
      gaps.push({ item, reason: 'dialog focus not tested: pressing the trigger opened no visible dialog' });
      continue;
    }
    tested += 1;
    const where = () =>
      page.evaluate(() => {
        const d = document.querySelector('[data-site-audit-dialog]');
        const a = document.activeElement;
        if (!d) return 'closed';
        if (!a || a === document.body || a === document.documentElement) return 'none';
        return d.contains(a) ? 'inside' : 'outside';
      });
    const failures = [];
    let pos = await where();
    for (let t = 0; t < 4 && pos !== 'inside'; t += 1) {
      await sleep(150);
      pos = await where();
    }
    if (pos !== 'inside') failures.push('focus did not move into the dialog when it opened');
    const presses = Math.min(30, opened.focusables + 3);
    for (let t = 0; t < presses; t += 1) {
      await page.keyboard.press('Tab');
      if ((await where()) === 'outside') {
        failures.push('Tab moved focus out of the open dialog');
        break;
      }
    }
    await page.keyboard.press('Escape');
    await sleep(350);
    const closed = await page.evaluate(() => {
      const d = document.querySelector('[data-site-audit-dialog]');
      if (!d || !d.isConnected) return true;
      const st = getComputedStyle(d);
      const r = d.getBoundingClientRect();
      return st.display === 'none' || st.visibility === 'hidden' || r.width === 0 || r.height === 0 || (d.localName === 'dialog' && !d.open);
    });
    if (!closed) failures.push('Escape did not close the dialog');
    else {
      const restored = await page.evaluate((selector) => {
        const t = document.querySelector(selector);
        const a = document.activeElement;
        return Boolean(t && a && (t === a || t.contains(a)));
      }, trigger.selector);
      if (!restored) failures.push('focus was not returned to the trigger after closing');
      dirty = false;
    }
    if (failures.length)
      rows.push({
        code: 'A11Y_DIALOG_FOCUS',
        selector: trigger.selector,
        detail: `dialog opened by "${trigger.name.slice(0, 40)}": ${failures.join('; ')}`,
        rect: trigger.rect,
      });
  }
  return { rows, gaps, tested };
}

/**
 * Load a page under prefers-reduced-motion: reduce and list the endless animations still running.
 * @param {import('playwright').Browser} browser - Browser.
 * @param {string} url - Page URL.
 * @param {{width: number, ctxOpts: object, sinks: object[]}} opts - Viewport width, newContext options (limiter,
 *   origin, stubWrites, allowThirdParty) and the list the event sink is pushed to for flushing.
 * @returns {Promise<Array<{selector: string, name: string}>>} Animations that ignore the preference.
 */
export async function checkReducedMotion(browser, url, opts) {
  const { context, events } = await newContext(browser, {
    ...opts.ctxOpts,
    width: opts.width,
    scheme: 'light',
    contextOptions: { reducedMotion: 'reduce' },
  });
  opts.sinks.push(events);
  try {
    const page = await context.newPage();
    await gotoWithRetry(page, url);
    await settle(page, { scroll: false, stableMs: 2000 });
    return await page.evaluate(() => {
      const kit = window.__siteAudit;
      const out = [];
      for (const anim of document.getAnimations ? document.getAnimations() : []) {
        const t = anim.effect?.getComputedTiming?.();
        const target = anim.effect?.target;
        if (anim.playState !== 'running' || !t || t.iterations !== Infinity || !target || target.nodeType !== 1) continue;
        const st = getComputedStyle(target);
        const r = target.getBoundingClientRect();
        if (st.display === 'none' || st.visibility === 'hidden' || r.width === 0 || r.height === 0) continue;
        out.push({ selector: kit ? kit.cssPath(target) : target.localName, name: String(anim.animationName ?? anim.id ?? '') });
        if (out.length >= 10) break;
      }
      return out;
    });
  } finally {
    await context.close().catch(() => {});
  }
}

/** Reflow checkpoints: 200% zoom of a 1280 x 800 window, then 320 CSS px (400%, the WCAG 1.4.10 width). */
export const REFLOW_STEPS = Object.freeze([
  { label: '200% zoom (640 CSS px)', width: 640, height: 400 },
  { label: '320 CSS px (400% zoom, WCAG 1.4.10)', width: 320, height: 256 },
]);

/**
 * Check reflow: the page must not scroll horizontally at REFLOW_STEPS widths (desktop emulation, scale 2).
 * @param {import('playwright').Browser} browser - Browser.
 * @param {string} url - Page URL.
 * @param {{ctxOpts: object, sinks: object[]}} opts - newContext options and the sink list.
 * @returns {Promise<{failures: Array<{label: string, width: number, scrollWidth: number, offender: object|null}>}>} Steps that scrolled.
 */
export async function checkZoomReflow(browser, url, opts) {
  const first = REFLOW_STEPS[0];
  const { context, events } = await newContext(browser, {
    ...opts.ctxOpts,
    width: first.width,
    scheme: 'light',
    contextOptions: { viewport: { width: first.width, height: first.height }, isMobile: false, hasTouch: false, deviceScaleFactor: 2 },
  });
  opts.sinks.push(events);
  const failures = [];
  try {
    const page = await context.newPage();
    await gotoWithRetry(page, url);
    await settle(page, { stableMs: 2000 });
    for (const step of REFLOW_STEPS) {
      await page.setViewportSize({ width: step.width, height: step.height });
      await sleep(250);
      const facts = await page.evaluate(hscrollFacts);
      if (facts.overflow) failures.push({ label: step.label, width: step.width, scrollWidth: facts.scrollWidth, offender: facts.offender });
    }
  } finally {
    await context.close().catch(() => {});
  }
  return { failures };
}
