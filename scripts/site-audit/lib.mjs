/**
 * Shared library for the site-audit collectors (scripts/site-audit/<sub>.mjs).
 *
 * Every collector imports from here: Playwright loading, browser and context creation with the write blocker,
 * navigation and settling, full-page capture, colour maths, URL guards and normalisation, state-file I/O,
 * CLI parsing, rate limiting, selectors and finding ids. The interface is documented in CONTRACT.md.
 *
 * Node built-ins plus Playwright only. Nothing here installs packages or fetches code from the network.
 */
import { execFileSync, spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';
import { parseArgs as nodeParseArgs } from 'node:util';

export const HERE = path.dirname(fileURLToPath(import.meta.url));

// ---------------------------------------------------------------------------------------------------------------
// Exit codes and typed errors
// ---------------------------------------------------------------------------------------------------------------

/** Exit contract shared with scripts/site-audit.sh. 1 is reserved for unexpected internal errors. */
export const EXIT = Object.freeze({ OK: 0, INTERNAL: 1, USAGE: 2, TOOL_MISSING: 3, GATE: 4 });

/** Base error carrying the process exit code it maps to. */
export class SiteAuditError extends Error {
  /**
   * @param {string} message - Human-readable reason.
   * @param {number} exitCode - One of EXIT.
   */
  constructor(message, exitCode = EXIT.INTERNAL) {
    super(message);
    this.name = new.target.name;
    this.exitCode = exitCode;
  }
}

/** Bad flags or arguments, or a refused --out path. Exit 2. */
export class UsageError extends SiteAuditError {
  /**
   * @param {string} message - Reason.
   * @param {{help?: boolean}} [opts] - help: the user asked for --help (exit 0, usage on stdout).
   */
  constructor(message, opts = {}) {
    super(message, opts.help ? EXIT.OK : EXIT.USAGE);
    this.help = Boolean(opts.help);
  }
}

/** A required tool (Playwright, Chromium) is unavailable. Exit 3: the caller records a skip. */
export class ToolMissingError extends SiteAuditError {
  constructor(message) {
    super(message, EXIT.TOOL_MISSING);
  }
}

/** A gate or precondition failed (coverage --check, unreachable target). Exit 4. */
export class GateError extends SiteAuditError {
  constructor(message) {
    super(message, EXIT.GATE);
  }
}

export const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

// ---------------------------------------------------------------------------------------------------------------
// Playwright loading and browser creation
// ---------------------------------------------------------------------------------------------------------------

const PLAYWRIGHT_NAMES = ['playwright', '@playwright/test', 'playwright-core'];
const PREINSTALLED_DIRS = [
  '/opt/node-tools/node_modules',
  '/usr/local/lib/node_modules_global',
  '/usr/local/lib/node_modules',
  '/usr/lib/node_modules',
  path.join(os.homedir(), '.node_modules'),
];
let playwrightCache = null;

/**
 * Global npm root (`npm root -g`), or null when npm is absent or slow.
 * @returns {string|null} Absolute directory.
 */
function npmGlobalRoot() {
  try {
    const out = execFileSync('npm', ['root', '-g'], {
      encoding: 'utf8',
      timeout: 8000,
      stdio: ['ignore', 'pipe', 'ignore'],
    }).trim();
    return out && fs.existsSync(out) ? out : null;
  } catch {
    return null;
  }
}

/**
 * Resolve Playwright: the target project's node_modules first (process.cwd() or projectDir), then the global npm
 * install, then preinstalled locations (NODE_PATH, the plugin's own resolution paths, well-known tool dirs).
 * @param {{projectDir?: string}} [opts] - Directory whose node_modules is searched first.
 * @returns {{playwright: object, chromium: object, source: string, name: string, path: string, version: string|null}} Loaded module facts.
 * @throws {ToolMissingError} When no Playwright package with a chromium export resolves.
 */
export function loadPlaywright(opts = {}) {
  if (playwrightCache) return playwrightCache;
  const projectDir = path.resolve(opts.projectDir ?? process.cwd());
  const candidates = [{ source: 'project', base: path.join(projectDir, 'package.json'), paths: [projectDir] }];
  const globalRoot = npmGlobalRoot();
  if (globalRoot) candidates.push({ source: 'global', base: path.join(globalRoot, 'noop.js'), paths: [globalRoot] });
  candidates.push({ source: 'preinstalled', base: fileURLToPath(import.meta.url), paths: null });
  for (const dir of PREINSTALLED_DIRS)
    if (fs.existsSync(dir)) candidates.push({ source: 'preinstalled', base: path.join(dir, 'noop.js'), paths: [dir] });
  const tried = [];
  for (const cand of candidates) {
    const req = createRequire(cand.base);
    for (const name of PLAYWRIGHT_NAMES) {
      let resolved;
      try {
        resolved = cand.paths ? req.resolve(name, { paths: cand.paths }) : req.resolve(name);
      } catch {
        continue;
      }
      try {
        const mod = req(resolved);
        if (!mod?.chromium) continue;
        let version = null;
        try {
          version = req(`${name}/package.json`).version ?? null;
        } catch {
          version = null;
        }
        const source =
          cand.source === 'project' && !resolved.startsWith(projectDir + path.sep) ? 'preinstalled' : cand.source;
        playwrightCache = { playwright: mod, chromium: mod.chromium, source, name, path: resolved, version };
        return playwrightCache;
      } catch (error) {
        tried.push(`${name} at ${resolved}: ${String(error?.message ?? error).slice(0, 120)}`);
      }
    }
  }
  throw new ToolMissingError(
    `Playwright not found (searched the project node_modules, the global npm root and preinstalled paths)${
      tried.length ? `; load errors: ${tried.join('; ')}` : ''
    }. Install it in the target project (npm i -D playwright) or globally.`
  );
}

/**
 * Launch headless Chromium. Honours PLAYWRIGHT_CHROMIUM_EXECUTABLE.
 * @param {{headless?: boolean, args?: string[]}} [opts] - Launch options.
 * @returns {Promise<import('playwright').Browser>} Browser.
 * @throws {ToolMissingError} When Playwright or a launchable Chromium is unavailable.
 */
export async function launchBrowser(opts = {}) {
  const { chromium } = loadPlaywright();
  const executablePath = process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE?.trim() || undefined;
  if (executablePath && !fs.existsSync(executablePath))
    throw new ToolMissingError(`PLAYWRIGHT_CHROMIUM_EXECUTABLE points at a missing file: ${executablePath}`);
  try {
    return await chromium.launch({
      headless: opts.headless ?? true,
      executablePath,
      args: ['--disable-dev-shm-usage', ...(opts.args ?? [])],
    });
  } catch (error) {
    throw new ToolMissingError(
      `Chromium could not be launched: ${String(error?.message ?? error).split('\n')[0].slice(0, 300)}`
    );
  }
}

/** Viewport profiles by width. Widths at or below MOBILE_MAX_WIDTH are touch devices. */
export const VIEWPORTS = Object.freeze({
  1920: { width: 1920, height: 1080 },
  1440: { width: 1440, height: 900 },
  768: { width: 768, height: 1024 },
  390: { width: 390, height: 844 },
  375: { width: 375, height: 812 },
});
export const VIEWPORT_WIDTHS = Object.freeze([1920, 1440, 768, 390, 375]);
export const SCHEMES = Object.freeze(['light', 'dark']);
export const MOBILE_MAX_WIDTH = 480;

/**
 * Context options for a viewport width and colour scheme.
 * @param {number} width - One of VIEWPORT_WIDTHS (any other width gets a 16:10 height).
 * @param {'light'|'dark'} scheme - prefers-color-scheme to emulate.
 * @returns {object} Playwright BrowserContext options.
 */
export function viewportProfile(width, scheme = 'light') {
  const w = Number(width);
  if (!Number.isFinite(w) || w < 200) throw new UsageError(`invalid viewport width: ${width}`);
  if (!SCHEMES.includes(scheme)) throw new UsageError(`invalid colour scheme: ${scheme}`);
  const viewport = VIEWPORTS[w] ? { ...VIEWPORTS[w] } : { width: w, height: Math.round(w * 0.625) };
  const mobile = w <= MOBILE_MAX_WIDTH;
  return {
    viewport,
    isMobile: mobile,
    hasTouch: mobile,
    deviceScaleFactor: 1,
    colorScheme: scheme,
    serviceWorkers: 'block',
    acceptDownloads: false,
  };
}

// ---------------------------------------------------------------------------------------------------------------
// URL guards and normalisation
// ---------------------------------------------------------------------------------------------------------------

/** URL paths never visited: sign-out and session-ending endpoints, auth callbacks. */
export const SKIP_RE =
  /\/(?:log[-_]?out|sign[-_]?out|log[-_]?off|sign[-_]?off|end[-_]?session)(?:[/?#.]|$)|\/(?:oauth2?|auth)\/(?:callback|logout|revoke)(?:[/?#]|$)|[?&](?:action|do|op)=(?:logout|signout|delete|remove)(?:&|$)/i;

/** URL paths that would change state: delete, unsubscribe, payment and checkout submission. */
export const DENY_RE =
  /(?:^|[/_.-])(?:delete|remove|destroy|unsubscribe|deactivate|revoke)(?:[/_.?#-]|$)|\/(?:payment|payments|pay)(?:[/?#]|$)|\/checkout\/(?:submit|complete|confirm|place[-_]?order|pay|process)(?:[/?#]|$)|\/(?:cart|basket)\/(?:add|remove|update|clear)(?:[/?#]|$)/i;

/** File extensions never crawled as pages (downloads and media). */
export const FILE_EXT_RE =
  /\.(?:pdf|zip|gz|tgz|tar|rar|7z|bz2|xz|dmg|exe|msi|pkg|deb|rpm|apk|ipa|iso|csv|tsv|xlsx?|docx?|pptx?|odt|ods|odp|rtf|ics|vcf|json|xml|txt|md|png|jpe?g|gif|svg|webp|avif|ico|bmp|tiff?|mp3|mp4|m4a|m4v|mov|avi|mkv|webm|ogg|ogv|wav|flac|woff2?|ttf|otf|eot|css|js|mjs|map)$/i;

/**
 * Accessible names never pressed. Substring match, case-insensitive, deliberately broad: "Unpublish",
 * "Resend", "Payments", "Display" are skipped too, erring towards not pressing.
 */
export const DESTRUCTIVE_RE =
  /delete|remove|revoke|archive|cancel|reject|approve|publish|send|pay|refund|merge|reset|import|sign[\s-]?out|log[\s-]?out|subscribe|purchase|buy|checkout/i;

/** Query parameters removed during normalisation (tracking and referral markers). */
export const TRACKING_PARAM_RE = /^(?:utm_[a-z0-9_]*|gclid|fbclid|msclkid|dclid|gbraid|wbraid|mc_cid|mc_eid|ref)$/i;

/**
 * Normalise a URL for de-duplication: strip the hash, tracking params, credentials and a trailing slash (root
 * excepted), lowercase the host, drop default ports, sort the remaining params.
 * @param {string} input - Absolute or relative URL.
 * @param {string} [base] - Base for relative input.
 * @returns {string|null} Normalised absolute http(s) URL, or null when unparseable or not http(s).
 */
export function normalizeUrl(input, base) {
  let u;
  try {
    u = base === undefined ? new URL(String(input)) : new URL(String(input), base);
  } catch {
    return null;
  }
  if (u.protocol !== 'http:' && u.protocol !== 'https:') return null;
  u.hash = '';
  u.username = '';
  u.password = '';
  u.hostname = u.hostname.toLowerCase();
  const kept = [...u.searchParams.entries()].filter(([k]) => !TRACKING_PARAM_RE.test(k));
  kept.sort(([a, av], [b, bv]) => (a === b ? (av < bv ? -1 : av > bv ? 1 : 0) : a < b ? -1 : 1));
  u.search = kept.length ? new URLSearchParams(kept).toString() : '';
  if (u.pathname.length > 1) u.pathname = u.pathname.replace(/\/+$/, '') || '/';
  return u.toString();
}

/**
 * Decide whether a URL may be visited as a page of the audited site.
 * @param {string} url - Absolute URL (or relative with base).
 * @param {{origin?: string, base?: string}} [opts] - origin: the audited origin (off-site links are reported as such).
 * @returns {{visit: boolean, reason: string|null, url: string|null}} reason is one of non-http, mailto, tel,
 *   off-site, file-extension:<ext>, skip-pattern, deny-pattern; url is the normalised URL.
 */
export function urlVerdict(url, opts = {}) {
  const raw = String(url ?? '').trim();
  const scheme = /^([a-z][a-z0-9+.-]*):/i.exec(raw)?.[1]?.toLowerCase();
  if (scheme === 'mailto') return { visit: false, reason: 'mailto', url: null };
  if (scheme === 'tel' || scheme === 'sms') return { visit: false, reason: 'tel', url: null };
  const norm = normalizeUrl(raw, opts.base);
  if (!norm) return { visit: false, reason: 'non-http', url: null };
  const u = new URL(norm);
  if (opts.origin && u.origin !== new URL(opts.origin).origin) return { visit: false, reason: 'off-site', url: norm };
  const ext = FILE_EXT_RE.exec(u.pathname);
  if (ext) return { visit: false, reason: `file-extension:${ext[0].slice(1).toLowerCase()}`, url: norm };
  const target = u.pathname + u.search;
  if (SKIP_RE.test(target)) return { visit: false, reason: 'skip-pattern', url: norm };
  if (DENY_RE.test(target)) return { visit: false, reason: 'deny-pattern', url: norm };
  return { visit: true, reason: null, url: norm };
}

/**
 * Decide whether a control may be pressed, from its accessible name. Unnamed controls are never pressed.
 * @param {string|null|undefined} name - Accessible name (or visible text).
 * @returns {{press: boolean, reason: string|null}} reason: unnamed or destructive:<matched word>.
 */
export function clickVerdict(name) {
  const n = String(name ?? '').replace(/\s+/g, ' ').trim();
  if (!n) return { press: false, reason: 'unnamed' };
  const m = DESTRUCTIVE_RE.exec(n);
  if (m) return { press: false, reason: `destructive:${m[0].toLowerCase()}` };
  return { press: true, reason: null };
}

/**
 * Whether an accessible name matches the destructive-name regex.
 * @param {string} name - Accessible name.
 * @returns {boolean} True when the control must not be pressed for that reason.
 */
export function isDestructiveName(name) {
  return DESTRUCTIVE_RE.test(String(name ?? ''));
}

// ---------------------------------------------------------------------------------------------------------------
// Write blocker, third-party blocking, rate limiting
// ---------------------------------------------------------------------------------------------------------------

/**
 * The only HTTP methods a guarded page may send. The blocker is an allowlist: every other method (POST, PUT, PATCH,
 * DELETE, and also PURGE, MKCOL, MOVE, COPY, LOCK, PROPPATCH or any custom verb) is treated as a write.
 */
export const SAFE_METHODS = Object.freeze(['GET', 'HEAD', 'OPTIONS']);

/**
 * Whether an HTTP method is read-only for the write blocker.
 * @param {string} method - Request method (any case).
 * @returns {boolean} True for GET, HEAD and OPTIONS.
 */
export function isSafeMethod(method) {
  return SAFE_METHODS.includes(String(method ?? '').toUpperCase());
}

/**
 * Path prefix the blocker answers itself on every origin, without touching the network: `record` (rows sent by the
 * in-page guard of a worker) and `worker-guard.js` (the guard as a module, imported first by module workers).
 */
export const GUARD_PATH = '/__site_audit__/';

/** Query parameter the in-page guard adds to a worker script URL so the route can prepend the guard to it. */
export const WORKER_PARAM = '__site_audit_worker';

/** Analytics, advertising and pixel hosts blocked unless --allow-third-party. Matched as host suffixes. */
export const THIRD_PARTY_BLOCKLIST = Object.freeze([
  'google-analytics.com',
  'analytics.google.com',
  'googletagmanager.com',
  'googleadservices.com',
  'googlesyndication.com',
  'doubleclick.net',
  'adservice.google.com',
  'connect.facebook.net',
  'facebook.com/tr',
  'hotjar.com',
  'hotjar.io',
  'clarity.ms',
  'segment.com',
  'segment.io',
  'mixpanel.com',
  'amplitude.com',
  'heapanalytics.com',
  'fullstory.com',
  'mouseflow.com',
  'crazyegg.com',
  'quantserve.com',
  'scorecardresearch.com',
  'bat.bing.com',
  'px.ads.linkedin.com',
  'snap.licdn.com',
  'analytics.tiktok.com',
  'ads-twitter.com',
  'analytics.twitter.com',
  'ct.pinterest.com',
  'sc-static.net',
  'criteo.com',
  'criteo.net',
  'taboola.com',
  'outbrain.com',
  'hs-analytics.net',
  'track.hubspot.com',
  'plausible.io',
  'posthog.com',
  'matomo.cloud',
  'newrelic.com',
  'nr-data.net',
  'adroll.com',
  'yandex.ru/metrika',
  'mc.yandex.ru',
]);

/**
 * Whether a URL belongs to a blocked analytics or pixel host.
 * @param {string} url - Request URL.
 * @returns {string|null} The matching blocklist entry, or null.
 */
export function thirdPartyMatch(url) {
  let u;
  try {
    u = new URL(url);
  } catch {
    return null;
  }
  const host = u.hostname.toLowerCase();
  const hostPath = `${host}${u.pathname}`;
  for (const entry of THIRD_PARTY_BLOCKLIST) {
    if (entry.includes('/')) {
      const [eh, ...rest] = entry.split('/');
      const ep = `/${rest.join('/')}`;
      if ((host === eh || host.endsWith(`.${eh}`)) && u.pathname.startsWith(ep)) return entry;
    } else if (host === entry || host.endsWith(`.${entry}`)) return entry;
    if (hostPath === entry) return entry;
  }
  return null;
}

/**
 * Rate limiter spacing calls evenly at `rate` per second. rate <= 0 or non-finite disables it.
 * @param {number} rate - Requests per second.
 * @returns {{rate: number, take: () => Promise<void>}} take() resolves when the next request may start.
 */
export function createRateLimiter(rate) {
  const r = Number(rate);
  if (!Number.isFinite(r) || r <= 0) return { rate: 0, take: async () => {} };
  const interval = 1000 / r;
  let next = 0;
  return {
    rate: r,
    async take() {
      const now = Date.now();
      const at = Math.max(now, next);
      next = at + interval;
      if (at > now) await sleep(at - now);
    },
  };
}

/**
 * Fresh event sink for one context. Collectors read and clear these arrays.
 * - blockedWrites: {method, url, page, action} for every write stopped at the route or inside the page (fetch,
 *   sendBeacon as method BEACON, WebSocket and WebTransport as WEBSOCKET and WEBTRANSPORT).
 * - popups: {url, opener} for every window.open call and every new window, none of which is loaded.
 * - blockedNavigations: {url, reason, page} for navigations to skip-pattern or deny-pattern URLs, never sent.
 * - workers: {url, action: 'guarded'|'refused', reason} for every worker script the guard was prepended to.
 * @returns {{blockedWrites: object[], thirdParty: object[], popups: object[], downloads: object[], dialogs: object[], external: object[], blockedNavigations: object[], workers: object[]}} Sink.
 */
export function newEventSink() {
  return {
    blockedWrites: [],
    thirdParty: [],
    popups: [],
    downloads: [],
    dialogs: [],
    external: [],
    blockedNavigations: [],
    workers: [],
  };
}

/**
 * The in-page half of the write blocker. Serialised with toString() and run before any page script, in every frame
 * (init script) and at the top of every worker (prepended by the route), so it must stay self-contained.
 *
 * Requests a page sends while it unloads (pagehide, visibilitychange, beforeunload) leave the renderer after the
 * frame is gone, so the context route never sees them. This guard stops them before they are made:
 * - fetch with a method outside cfg.safeMethods rejects at once with a TypeError (or resolves an empty 204 under
 *   cfg.stubWrites); `keepalive` is removed from every fetch and every Request;
 * - navigator.sendBeacon sends nothing and returns true;
 * - window.open loads nothing and returns null;
 * - WebSocket and WebTransport never connect (workers included, which context.routeWebSocket does not cover);
 * - Worker and SharedWorker get this guard first: http(s) scripts through WORKER_PARAM and the route, blob: and
 *   data: scripts by rebuilding their source in place. A worker started from inside a worker is refused, because
 *   Playwright routes none of its requests.
 * Each stop is reported through window.__siteAuditRecord, or from a worker as a GET to <origin>/__site_audit__/record
 * that the route answers itself. The overrides are non-configurable accessors: a page that assigns its own fetch
 * keeps working, and whatever it assigns is still called through the guard.
 * @param {{safeMethods: string[], stubWrites: boolean, guardPath: string, workerParam: string, worker?: boolean}} cfg - Policy.
 * @returns {void}
 */
function siteAuditInPageGuard(cfg) {
  const g = globalThis;
  if (g.__siteAuditGuard) return;
  try {
    Object.defineProperty(g, '__siteAuditGuard', { value: true, enumerable: false, configurable: false, writable: false });
  } catch (e) {
    return;
  }
  const SAFE = new Set(cfg.safeMethods);
  const nativeFetch = typeof g.fetch === 'function' ? g.fetch : null;
  const NativeRequest = typeof g.Request === 'function' ? g.Request : null;
  const NativeResponse = typeof g.Response === 'function' ? g.Response : null;
  const here = () => {
    try {
      return String(g.location.href);
    } catch (e) {
      return '';
    }
  };
  const guardBase = (() => {
    try {
      const o = g.location.origin;
      return o && o !== 'null' ? o + cfg.guardPath : null;
    } catch (e) {
      return null;
    }
  })();
  const abs = (u) => {
    try {
      return new URL(String(u), here() || undefined).href;
    } catch (e) {
      return String(u);
    }
  };
  const cut = (s) => String(s).slice(0, 500);
  const record = (row) => {
    const full = Object.assign({ where: cut(here()) }, row);
    try {
      if (typeof g.__siteAuditRecord === 'function') {
        Promise.resolve(g.__siteAuditRecord(full)).catch(() => {});
        return;
      }
      if (nativeFetch && guardBase)
        nativeFetch
          .call(g, guardBase + 'record?d=' + encodeURIComponent(JSON.stringify(full)), { cache: 'no-store', credentials: 'omit' })
          .catch(() => {});
    } catch (e) {
      // Nowhere to report to: the request was still stopped.
    }
  };
  const lock = (obj, prop, wrap) => {
    if (!obj || !(prop in obj)) return;
    let current = obj[prop];
    const cache = new WeakMap();
    try {
      Object.defineProperty(obj, prop, {
        enumerable: true,
        configurable: false,
        get() {
          if (typeof current !== 'function') return current;
          let w = cache.get(current);
          if (!w) {
            w = wrap(current);
            cache.set(current, w);
          }
          return w;
        },
        set(v) {
          current = v;
        },
      });
    } catch (e) {
      // Already locked by an earlier copy of the guard.
    }
  };
  const INIT_KEYS = ['method', 'headers', 'body', 'mode', 'credentials', 'cache', 'redirect', 'referrer', 'referrerPolicy', 'integrity', 'signal', 'priority', 'duplex'];
  const withoutKeepalive = (init) => {
    const out = {};
    if (init)
      for (const k of INIT_KEYS) {
        try {
          if (init[k] !== undefined) out[k] = init[k];
        } catch (e) {
          // An exotic getter: leave that key out.
        }
      }
    out.keepalive = false;
    return out;
  };
  const isRequest = (x) => !!NativeRequest && x instanceof NativeRequest;
  const wantsKeepalive = (input, init) => {
    try {
      return !!((init && init.keepalive) || (isRequest(input) && input.keepalive));
    } catch (e) {
      return false;
    }
  };

  if (nativeFetch)
    lock(g, 'fetch', (fn) =>
      function fetch(input, init) {
        let method = 'GET';
        let url = '';
        try {
          method = String((init && init.method) || (isRequest(input) ? input.method : 'GET')).toUpperCase();
          url = abs(isRequest(input) ? input.url : input);
        } catch (e) {
          method = 'UNKNOWN';
        }
        if (!SAFE.has(method)) {
          record({ kind: 'write', method, url: cut(url) });
          if (cfg.stubWrites && NativeResponse)
            return Promise.resolve(new NativeResponse(null, { status: 204, headers: { 'x-site-audit': 'stubbed-write' } }));
          return Promise.reject(new TypeError('Failed to fetch: ' + method + ' blocked by site-audit'));
        }
        let req = input;
        let opts = init;
        if (wantsKeepalive(input, init)) {
          opts = withoutKeepalive(init);
          if (isRequest(input) && input.keepalive) req = new NativeRequest(input, { keepalive: false });
        }
        return fn.call(this, req, opts);
      }
    );

  if (NativeRequest) {
    const GuardedRequest = function Request(input, init) {
      if (!new.target) return NativeRequest(input, init);
      const opts = wantsKeepalive(input, init) ? withoutKeepalive(init) : init;
      return Reflect.construct(NativeRequest, [input, opts], new.target === GuardedRequest ? NativeRequest : new.target);
    };
    GuardedRequest.prototype = NativeRequest.prototype;
    try {
      Object.defineProperty(g, 'Request', { value: GuardedRequest, writable: true, enumerable: false, configurable: true });
    } catch (e) {
      // fetch still strips keepalive from any Request it is given.
    }
  }

  if (g.Navigator && g.Navigator.prototype && 'sendBeacon' in g.Navigator.prototype)
    lock(g.Navigator.prototype, 'sendBeacon', () =>
      function sendBeacon(url) {
        record({ kind: 'beacon', method: 'BEACON', url: cut(abs(url)) });
        return true;
      }
    );

  if (!cfg.worker && typeof g.open === 'function')
    lock(g, 'open', () =>
      function open(url) {
        record({ kind: 'popup', url: url === undefined || url === null || url === '' ? 'about:blank' : cut(abs(url)) });
        return null;
      }
    );

  if (typeof g.WebSocket === 'function' && typeof g.EventTarget === 'function') {
    class BlockedWebSocket extends g.EventTarget {
      constructor(url) {
        super();
        let u = String(url);
        try {
          const p = new URL(u, here() || undefined);
          if (p.protocol === 'http:') p.protocol = 'ws:';
          if (p.protocol === 'https:') p.protocol = 'wss:';
          u = p.href;
        } catch (e) {
          // Keep the raw URL for the record.
        }
        Object.defineProperties(this, {
          url: { value: u },
          protocol: { value: '' },
          extensions: { value: '' },
          bufferedAmount: { value: 0 },
          readyState: { value: 3 },
        });
        this.binaryType = 'blob';
        this.onopen = null;
        this.onmessage = null;
        this.onerror = null;
        this.onclose = null;
        record({ kind: 'websocket', method: 'WEBSOCKET', url: cut(u) });
        setTimeout(() => {
          const err = new Event('error');
          this.dispatchEvent(err);
          if (typeof this.onerror === 'function') this.onerror(err);
          const close =
            typeof g.CloseEvent === 'function' ? new g.CloseEvent('close', { code: 1006, reason: '', wasClean: false }) : new Event('close');
          this.dispatchEvent(close);
          if (typeof this.onclose === 'function') this.onclose(close);
        }, 0);
      }
      send() {}
      close() {}
    }
    Object.defineProperty(BlockedWebSocket, 'name', { value: 'WebSocket' });
    ['CONNECTING', 'OPEN', 'CLOSING', 'CLOSED'].forEach((k, i) => {
      Object.defineProperty(BlockedWebSocket, k, { value: i });
      Object.defineProperty(BlockedWebSocket.prototype, k, { value: i });
    });
    lock(g, 'WebSocket', () => BlockedWebSocket);
  }

  if (typeof g.WebTransport === 'function')
    lock(g, 'WebTransport', () =>
      function WebTransport(url) {
        record({ kind: 'websocket', method: 'WEBTRANSPORT', url: cut(abs(url)) });
        throw new TypeError('WebTransport blocked by site-audit');
      }
    );

  const prelude = () =>
    '(' + siteAuditInPageGuard.toString() + ')(' + JSON.stringify(Object.assign({}, cfg, { worker: true })) + ');\n';
  const guardedWorkerUrl = (raw, type) => {
    if (cfg.worker) throw new Error('nested worker: Playwright does not route the requests of a worker started by a worker');
    const u = new URL(raw, here() || undefined);
    if (u.protocol === 'http:' || u.protocol === 'https:') {
      u.searchParams.set(cfg.workerParam, type);
      return u.href;
    }
    if (u.protocol === 'blob:' || u.protocol === 'data:') {
      const x = new g.XMLHttpRequest();
      x.open('GET', u.href, false);
      x.send();
      if (x.status !== 200 && x.status !== 0) throw new Error('worker source unreadable (' + x.status + ')');
      let src;
      if (type === 'module') {
        if (!guardBase) throw new Error('module worker without an origin for the guard');
        src = 'import ' + JSON.stringify(guardBase + 'worker-guard.js') + ';\n' + x.responseText;
      } else src = prelude() + x.responseText;
      return URL.createObjectURL(new Blob([src], { type: 'text/javascript' }));
    }
    throw new Error('unsupported worker URL scheme ' + u.protocol);
  };
  for (const name of ['Worker', 'SharedWorker']) {
    const Native = g[name];
    if (typeof Native !== 'function') continue;
    const Wrapped = function (scriptURL, options) {
      if (!new.target) return Native(scriptURL, options);
      const type = options && typeof options === 'object' && options.type === 'module' ? 'module' : 'classic';
      let target;
      try {
        target = guardedWorkerUrl(String(scriptURL), type);
      } catch (e) {
        record({ kind: 'worker-refused', url: cut(String(scriptURL)), reason: cut(e && e.message ? e.message : e) });
        throw new DOMException("Failed to construct '" + name + "': blocked by site-audit", 'SecurityError');
      }
      return Reflect.construct(Native, [target, options], new.target === Wrapped ? Native : new.target);
    };
    Object.defineProperty(Wrapped, 'name', { value: name });
    Wrapped.prototype = Native.prototype;
    lock(g, name, () => Wrapped);
  }
}

/** Source of the in-page guard, for suites that inline it (the generated regression spec). */
export const IN_PAGE_GUARD_SOURCE = siteAuditInPageGuard.toString();

/**
 * The in-page guard as a script for addInitScript (pages) or for the top of a worker (worker: true).
 * @param {{stubWrites?: boolean, worker?: boolean}} [opts] - stubWrites: blocked fetches resolve 204 instead of failing.
 * @returns {string} Script source.
 */
export function inPageGuardScript(opts = {}) {
  const cfg = {
    safeMethods: [...SAFE_METHODS],
    stubWrites: Boolean(opts.stubWrites),
    guardPath: GUARD_PATH,
    workerParam: WORKER_PARAM,
    worker: Boolean(opts.worker),
  };
  return `(${IN_PAGE_GUARD_SOURCE})(${JSON.stringify(cfg)});\n`;
}

/**
 * First line of an error message, capped.
 * @param {unknown} err - Error or value.
 * @param {number} max - Character cap.
 * @returns {string} Message line.
 */
function firstLine(err, max) {
  return String(err?.message ?? err).split('\n')[0].slice(0, max);
}

/**
 * URL of the page that issued a request, or '' (service and web workers have no frame).
 * @param {import('playwright').Request} req - Request.
 * @returns {string} Page URL.
 */
function requestPageUrl(req) {
  try {
    return req.frame().page().url();
  } catch {
    return '';
  }
}

/**
 * Whether a navigation request has no frame yet: the first navigation of a new window (popup, target=_blank link
 * or form), which Playwright routes before the page exists.
 * @param {import('playwright').Request} req - Navigation request.
 * @returns {boolean} True for a new window's first load.
 */
function isNewWindowNavigation(req) {
  try {
    req.frame();
    return false;
  } catch {
    return true;
  }
}

/**
 * Attach dialog and download handlers to a page: dialogs are dismissed, downloads cancelled, both recorded.
 * @param {import('playwright').Page} page - Page.
 * @param {ReturnType<typeof newEventSink>} events - Sink.
 * @returns {void}
 */
function guardPage(page, events) {
  page.on('dialog', (dialog) => {
    events.dialogs.push({ type: dialog.type(), message: dialog.message().slice(0, 300), page: page.url() });
    dialog.dismiss().catch(() => {});
  });
  page.on('download', (download) => {
    events.downloads.push({ url: download.url(), filename: download.suggestedFilename(), page: page.url() });
    download.cancel().catch(() => {});
  });
}

/** Gap item recorded when the loaded Playwright cannot route WebSockets. */
export const WEBSOCKET_GAP_ITEM = 'websocket blocking';

/** Set once the missing-routeWebSocket warning has been printed in this process. */
let warnedNoWebSocketRoute = false;

/**
 * The gap to record when a context cannot route WebSockets. Playwright added BrowserContext.routeWebSocket in 1.48;
 * on an older copy the in-page guard is the only WebSocket block, so the missing route layer is reported as a gap
 * instead of being claimed.
 * @param {{routeWebSocket?: unknown}|null|undefined} context - A browser context (or anything shaped like one).
 * @param {string|null} [version] - Playwright version, for the reason text.
 * @returns {{item: string, reason: string}|null} The gap, or null when routeWebSocket is available.
 */
export function websocketRoutingGap(context, version = null) {
  if (context && typeof context.routeWebSocket === 'function') return null;
  return {
    item: WEBSOCKET_GAP_ITEM,
    reason:
      `Playwright ${version || '(unknown version)'} lacks context.routeWebSocket (not supported before 1.48): ` +
      'only the in-page guard refuses WebSockets, so a socket opened before it loads would connect',
  };
}

/**
 * Install the write blocker and the page guards on a context. Covers every page, popup and worker of the context:
 * - Any method other than GET, HEAD and OPTIONS (SAFE_METHODS), to any origin: aborted with `blockedbyclient`, or
 *   fulfilled 204 when stubWrites; each recorded in events.blockedWrites {method, url, page, action} and logged as a
 *   BLOCKED_WRITE line on stderr.
 * - The in-page guard (inPageGuardScript) runs first in every frame and every worker, so writes sent while a page
 *   unloads (sendBeacon, keepalive fetch) and WebSockets opened from workers are stopped before they are made.
 * - WebSockets: never connected, recorded as method WEBSOCKET (the in-page guard, plus routeWebSocket when the
 *   Playwright version has it; without it a warning goes to stderr once and doctor records websocketRoutingGap).
 * - New windows: window.open returns null, and the first navigation of any other new window (target=_blank link or
 *   form) is aborted; both recorded in events.popups and the window closed.
 * - Navigations (any frame) to skip-pattern or deny-pattern URLs (urlVerdict) are aborted and recorded in
 *   events.blockedNavigations.
 * - Analytics and pixel hosts: aborted unless allowThirdParty, recorded in events.thirdParty.
 * - Same-origin navigations wait on the rate limiter.
 * - Dialogs dismissed, downloads cancelled, mailto:/tel: clicks recorded, never followed.
 * @param {import('playwright').BrowserContext} context - Context to protect.
 * @param {{stubWrites?: boolean, allowThirdParty?: boolean, limiter?: {take: () => Promise<void>}, origin?: string, events?: object, quiet?: boolean}} [opts] - Policy.
 * @returns {Promise<ReturnType<typeof newEventSink>>} The event sink.
 */
export async function installWriteBlocker(context, opts = {}) {
  const events = opts.events ?? newEventSink();
  for (const [k, v] of Object.entries(newEventSink())) if (!Array.isArray(events[k])) events[k] = v;
  const limiter = opts.limiter ?? createRateLimiter(0);
  const origin = opts.origin ? new URL(opts.origin).origin : null;
  const quiet = opts.quiet ?? process.env.SITE_AUDIT_QUIET === '1';
  const stub = Boolean(opts.stubWrites);
  const workerGuard = inPageGuardScript({ stubWrites: stub, worker: true });
  const logBlocked = (row) => {
    if (!quiet) process.stderr.write(`BLOCKED_WRITE ${JSON.stringify(row)}\n`);
  };
  const blockWrite = (row) => {
    events.blockedWrites.push(row);
    logBlocked(row);
  };
  const popupSeen = (url) => events.popups.some((p) => p.url === url);

  /** A row reported by the in-page guard (binding from a page, GET to GUARD_PATH/record from a worker). */
  const handleRecord = (payload, pageUrl) => {
    if (!payload || typeof payload !== 'object') return;
    const page = String(pageUrl || payload.where || '').slice(0, 500);
    const url = String(payload.url ?? '').slice(0, 500);
    switch (payload.kind) {
      case 'external':
        events.external.push({
          href: String(payload.href ?? '').slice(0, 300),
          scheme: String(payload.scheme ?? ''),
          page,
        });
        break;
      case 'write':
      case 'beacon':
        blockWrite({ method: String(payload.method ?? 'POST').toUpperCase().slice(0, 32), url, page, action: stub ? 'stubbed' : 'aborted' });
        break;
      case 'websocket':
        blockWrite({ method: String(payload.method ?? 'WEBSOCKET').toUpperCase().slice(0, 32), url, page, action: 'aborted' });
        break;
      case 'popup':
        if (!popupSeen(url)) events.popups.push({ url, opener: page });
        break;
      case 'worker-refused':
        events.workers.push({ url, action: 'refused', reason: String(payload.reason ?? '').slice(0, 300) });
        break;
      default:
        break;
    }
  };

  /** Requests to GUARD_PATH are answered here and never reach the network. */
  const answerGuardPath = async (route, req, u) => {
    const name = u.pathname.slice(GUARD_PATH.length);
    if (name === 'record') {
      try {
        handleRecord(JSON.parse(u.searchParams.get('d') ?? 'null'), requestPageUrl(req));
      } catch {
        // A malformed row is dropped; the stop it reports already happened.
      }
      return route.fulfill({ status: 204, headers: { 'access-control-allow-origin': '*' }, body: '' });
    }
    if (name === 'worker-guard.js')
      return route.fulfill({
        status: 200,
        headers: { 'content-type': 'text/javascript; charset=utf-8', 'access-control-allow-origin': '*', 'cache-control': 'no-store' },
        body: workerGuard,
      });
    return route.fulfill({ status: 404, headers: { 'access-control-allow-origin': '*' }, body: '' });
  };

  /** A worker script marked by the in-page guard: fetch the unmarked script and serve it with the guard first. */
  const serveGuardedWorker = async (route, u) => {
    const type = u.searchParams.get(WORKER_PARAM) === 'module' ? 'module' : 'classic';
    u.searchParams.delete(WORKER_PARAM);
    const clean = u.toString();
    let response;
    try {
      response = await route.fetch({ url: clean });
    } catch (error) {
      events.workers.push({ url: clean.slice(0, 500), action: 'refused', reason: `fetch failed: ${firstLine(error, 200)}` });
      return route.abort('failed');
    }
    const body = await response.text();
    const headers = { ...response.headers() };
    for (const h of ['content-length', 'content-encoding', 'transfer-encoding']) delete headers[h];
    headers['content-type'] = 'text/javascript; charset=utf-8';
    const prefix = type === 'module' ? `import ${JSON.stringify(`${u.origin}${GUARD_PATH}worker-guard.js`)};\n` : workerGuard;
    events.workers.push({ url: clean.slice(0, 500), action: 'guarded', reason: type });
    return route.fulfill({ status: response.status(), headers, body: prefix + body });
  };

  await context.route('**/*', async (route) => {
    const req = route.request();
    const method = req.method().toUpperCase();
    const url = req.url();
    let parsed = null;
    try {
      parsed = new URL(url);
    } catch {
      parsed = null;
    }
    try {
      if (parsed && /^https?:$/.test(parsed.protocol) && parsed.pathname.startsWith(GUARD_PATH))
        return await answerGuardPath(route, req, parsed);
      if (!isSafeMethod(method)) {
        const row = { method: method.slice(0, 32), url: url.slice(0, 500), page: requestPageUrl(req), action: stub ? 'stubbed' : 'aborted' };
        blockWrite(row);
        if (stub) {
          const reqOrigin = req.headers().origin;
          const headers = { 'access-control-allow-origin': reqOrigin || '*', 'x-site-audit': 'stubbed-write' };
          if (reqOrigin) headers['access-control-allow-credentials'] = 'true';
          return await route.fulfill({ status: 204, headers, body: '' });
        }
        return await route.abort('blockedbyclient');
      }
      if (!opts.allowThirdParty) {
        const hit = thirdPartyMatch(url);
        if (hit) {
          events.thirdParty.push({ host: hit, url: url.slice(0, 300), page: requestPageUrl(req) });
          return await route.abort('blockedbyclient');
        }
      }
      if (parsed && parsed.searchParams.has(WORKER_PARAM) && !req.isNavigationRequest())
        return await serveGuardedWorker(route, parsed);
      if (req.isNavigationRequest()) {
        if (isNewWindowNavigation(req)) {
          if (!popupSeen(url.slice(0, 500))) events.popups.push({ url: url.slice(0, 500), opener: '' });
          return await route.abort('blockedbyclient');
        }
        const verdict = urlVerdict(url);
        if (verdict.reason === 'skip-pattern' || verdict.reason === 'deny-pattern') {
          events.blockedNavigations.push({ url: url.slice(0, 500), reason: verdict.reason, page: requestPageUrl(req) });
          return await route.abort('blockedbyclient');
        }
        if (origin && parsed && parsed.origin === origin) await limiter.take();
      }
      return await route.continue();
    } catch {
      // The page or context closed while the request was in flight: nothing left to route.
      return undefined;
    }
  });
  if (typeof context.routeWebSocket === 'function') {
    await context.routeWebSocket(/.*/, (ws) => {
      blockWrite({ method: 'WEBSOCKET', url: ws.url().slice(0, 500), page: '', action: 'aborted' });
      ws.close({ code: 1008, reason: 'site-audit: websocket blocked' }).catch(() => {});
    });
  } else if (!quiet && !warnedNoWebSocketRoute) {
    warnedNoWebSocketRoute = true;
    process.stderr.write(`site-audit: warning: ${websocketRoutingGap(context).reason}\n`);
  }
  await context.exposeBinding('__siteAuditRecord', (source, payload) => {
    let pageUrl = '';
    try {
      pageUrl = source.page?.url() ?? '';
    } catch {
      pageUrl = '';
    }
    handleRecord(payload, pageUrl);
  });
  await context.addInitScript({ content: inPageGuardScript({ stubWrites: stub }) });
  context.on('page', async (page) => {
    guardPage(page, events);
    let opener = null;
    try {
      opener = await page.opener();
    } catch {
      opener = null;
    }
    if (!opener) return;
    // A new window opened by a page: its first navigation was aborted by the route; close it.
    const url = page.url();
    if (url && url !== 'about:blank' && !url.startsWith('chrome-error:') && !popupSeen(url.slice(0, 500)))
      events.popups.push({ url: url.slice(0, 500), opener: opener.url() });
    await page.close().catch(() => {});
  });
  for (const page of context.pages()) guardPage(page, events);
  return events;
}

/**
 * Press a control without letting it navigate or submit anything. Before the press: a control inside a link is
 * pressed only when urlVerdict(href, {origin}) allows a visit (same-page fragments and javascript: links pass);
 * a submit button of a form is never pressed. During the press: a page route aborts every main-frame navigation
 * and records its URL; writes still fall through to the context's blocker.
 * @param {import('playwright').Page} page - Page in a guarded context.
 * @param {string} selector - Control selector (the first match is pressed).
 * @param {{origin?: string, timeout?: number, waitMs?: number}} [opts] - origin: audited origin; waitMs: how long the
 *   navigation guard stays on after the click (default 400).
 * @returns {Promise<{pressed: boolean, reason: string|null, navigations: string[]}>} reason: `link:<urlVerdict reason>`,
 *   `form-submit`, or `click failed: ...`.
 */
export async function guardedPress(page, selector, opts = {}) {
  const locator = page.locator(selector).first();
  const timeout = opts.timeout ?? 5000;
  let info;
  try {
    info = await locator.evaluate(
      (el) => {
        const a = el.closest('a[href]');
        let submit = false;
        const btn = el.closest('button, input');
        if (btn && btn.form) {
          const type = (btn.getAttribute('type') || (btn.localName === 'button' ? 'submit' : 'text')).toLowerCase();
          submit = type === 'submit' || type === 'image';
        }
        return { href: a ? a.href : null, raw: a ? a.getAttribute('href') : null, submit, here: location.href };
      },
      null,
      { timeout }
    );
  } catch (error) {
    return { pressed: false, reason: `click failed: ${firstLine(error, 120)}`, navigations: [] };
  }
  if (info.submit) return { pressed: false, reason: 'form-submit', navigations: [] };
  if (info.href !== null) {
    const raw = String(info.raw ?? '').trim();
    const samePage = raw.startsWith('#') || normalizeUrl(info.href) === normalizeUrl(info.here);
    if (!/^javascript:/i.test(raw) && !samePage) {
      const v = urlVerdict(info.href, { origin: opts.origin });
      if (!v.visit) return { pressed: false, reason: `link:${v.reason}`, navigations: [] };
    }
  }
  const navigations = [];
  const mainFrame = page.mainFrame();
  const guard = (route) => {
    const req = route.request();
    let frame = null;
    try {
      frame = req.frame();
    } catch {
      frame = null;
    }
    if (req.isNavigationRequest() && frame === mainFrame) {
      navigations.push(req.url().slice(0, 500));
      return route.abort('aborted').catch(() => {});
    }
    return route.fallback().catch(() => {});
  };
  await page.route('**/*', guard);
  try {
    await locator.click({ timeout, noWaitAfter: true });
    await sleep(opts.waitMs ?? 400);
  } catch (error) {
    return { pressed: false, reason: `click failed: ${firstLine(error, 120)}`, navigations };
  } finally {
    await page.unroute('**/*', guard).catch(() => {});
  }
  return { pressed: true, reason: null, navigations };
}

/**
 * Create a guarded context: viewport profile, colour scheme, service workers blocked, downloads refused, the write
 * blocker installed and the in-page kit (window.__siteAudit) injected into every frame.
 * @param {import('playwright').Browser} browser - Browser from launchBrowser().
 * @param {{width?: number, scheme?: 'light'|'dark', stubWrites?: boolean, allowThirdParty?: boolean, limiter?: object, origin?: string, contextOptions?: object, quiet?: boolean}} [opts] - Options.
 * @returns {Promise<{context: import('playwright').BrowserContext, events: ReturnType<typeof newEventSink>, profile: object}>} Context and sink.
 */
export async function newContext(browser, opts = {}) {
  const profile = viewportProfile(opts.width ?? 1440, opts.scheme ?? 'light');
  const context = await browser.newContext({ ...profile, ...(opts.contextOptions ?? {}), serviceWorkers: 'block' });
  await context.addInitScript({ content: PAGE_KIT_SCRIPT });
  const events = await installWriteBlocker(context, opts);
  return { context, events, profile };
}

// ---------------------------------------------------------------------------------------------------------------
// Navigation and settling
// ---------------------------------------------------------------------------------------------------------------

/**
 * Whether an error is a Playwright navigation timeout (the only kind worth retrying).
 * @param {unknown} err - Error from page.goto.
 * @returns {boolean} True for "Timeout NNNms exceeded".
 */
export function isNavTimeout(err) {
  return /Timeout \d+ms exceeded/.test(String(err?.message ?? err));
}

/**
 * page.goto with timeout-only retries and linear backoff (backoffMs * attempt).
 * @param {import('playwright').Page} page - Page.
 * @param {string} url - Absolute URL.
 * @param {{retries?: number, timeout?: number, waitUntil?: string, backoffMs?: number, wait?: (ms: number) => Promise<unknown>}} [opts] - Options.
 * @returns {Promise<{response: import('playwright').Response|null, retried: number}>} Response and retries used.
 * @throws The last timeout once retries are exhausted, or any non-timeout error at once.
 */
export async function gotoWithRetry(page, url, opts = {}) {
  const retries = opts.retries ?? 2;
  const wait = opts.wait ?? sleep;
  const backoff = opts.backoffMs ?? 3000;
  for (let retried = 0; ; retried += 1) {
    try {
      const response = await page.goto(url, {
        waitUntil: opts.waitUntil ?? 'domcontentloaded',
        timeout: opts.timeout ?? 30000,
      });
      return { response, retried };
    } catch (err) {
      if (!isNavTimeout(err) || retried >= retries) throw err;
      await wait(backoff * (retried + 1));
    }
  }
}

/** Busy markers the readiness wait looks for. */
export const BUSY_SELECTOR = '[aria-busy="true"], .skeleton, [data-loading]:not([data-loading="false"])';

/**
 * Settle a freshly loaded page, in five steps:
 * 1. readiness: no [aria-busy=true], .skeleton or [data-loading] (up to readyMs, default 15 s);
 * 2. a bounded networkidle attempt (up to idleMs, default 5 s);
 * 3. scroll down in 600 px steps to trigger lazy loading, then back to the top;
 * 4. settle assets: pending images (3 s cap), document.fonts.ready, finite animations finished (animMs cap);
 * 5. stability poll every 500 ms until text length and a rect hash repeat (up to stableMs, default 6 s).
 * @param {import('playwright').Page} page - Page after navigation.
 * @param {{readyMs?: number, idleMs?: number, scroll?: boolean, maxScrollSteps?: number, animMs?: number, stableMs?: number}} [opts] - Caps.
 * @returns {Promise<{ready: boolean, networkIdle: boolean, scrolled: number, assets: boolean, stable: boolean, ms: number}>} What settled.
 */
export async function settle(page, opts = {}) {
  const t0 = Date.now();
  const readyMs = opts.readyMs ?? 15000;
  const result = { ready: false, networkIdle: false, scrolled: 0, assets: false, stable: false, ms: 0 };
  result.ready = await page
    .waitForFunction((sel) => !document.querySelector(sel), BUSY_SELECTOR, { timeout: readyMs, polling: 250 })
    .then(() => true)
    .catch(() => false);
  result.networkIdle = await page
    .waitForLoadState('networkidle', { timeout: opts.idleMs ?? 5000 })
    .then(() => true)
    .catch(() => false);
  if (opts.scroll !== false) {
    result.scrolled = await page
      .evaluate(async (maxSteps) => {
        let steps = 0;
        for (let y = 0; y < document.documentElement.scrollHeight && steps < maxSteps; y += 600, steps += 1) {
          window.scrollTo(0, y);
          await new Promise((r) => setTimeout(r, 120));
        }
        window.scrollTo(0, 0);
        await new Promise((r) => requestAnimationFrame(() => r()));
        return steps;
      }, opts.maxScrollSteps ?? 60)
      .catch(() => 0);
  }
  result.assets = await page
    .evaluate(async (animMs) => {
      const withCap = (p, ms) => Promise.race([p, new Promise((r) => setTimeout(r, ms))]);
      const imgs = Array.from(document.images)
        .filter((i) => !i.complete)
        .map(
          (i) =>
            new Promise((r) => {
              i.addEventListener('load', r, { once: true });
              i.addEventListener('error', r, { once: true });
            })
        );
      await withCap(Promise.all(imgs), 3000);
      if (document.fonts?.ready) await withCap(document.fonts.ready, 3000);
      const finite = (document.getAnimations?.() ?? []).filter((a) => {
        const t = a.effect?.getComputedTiming?.();
        return a.playState === 'running' && t && Number.isFinite(t.endTime);
      });
      await withCap(Promise.all(finite.map((a) => a.finished.catch(() => null))), animMs);
      return true;
    }, opts.animMs ?? 2000)
    .catch(() => false);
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
          const s = `${Math.round(r.x)},${Math.round(r.y)},${Math.round(r.width)},${Math.round(r.height)};`;
          for (let j = 0; j < s.length; j += 1) h = (Math.imul(h, 31) + s.charCodeAt(j)) | 0;
        }
        return `${(body.innerText ?? '').length}|${els.length}|${h}`;
      })
      .catch(() => null);
  const stableDeadline = Date.now() + (opts.stableMs ?? 6000);
  let prev = await sample();
  while (Date.now() < stableDeadline) {
    await sleep(500);
    const cur = await sample();
    if (cur !== null && cur === prev) {
      result.stable = true;
      break;
    }
    prev = cur;
  }
  result.ms = Date.now() - t0;
  return result;
}

// ---------------------------------------------------------------------------------------------------------------
// Full-page capture
// ---------------------------------------------------------------------------------------------------------------

const PNG_SIGNATURE = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);

/**
 * Width and height from a PNG's IHDR chunk.
 * @param {string|Buffer} fileOrBuffer - PNG path or bytes.
 * @returns {{width: number, height: number}} Pixel size.
 * @throws {Error} When the data is not a PNG.
 */
export function pngSize(fileOrBuffer) {
  let buf;
  if (Buffer.isBuffer(fileOrBuffer)) buf = fileOrBuffer.subarray(0, 24);
  else {
    const fd = fs.openSync(fileOrBuffer, 'r');
    try {
      buf = Buffer.alloc(24);
      fs.readSync(fd, buf, 0, 24, 0);
    } finally {
      fs.closeSync(fd);
    }
  }
  if (buf.length < 24 || !buf.subarray(0, 8).equals(PNG_SIGNATURE) || buf.toString('latin1', 12, 16) !== 'IHDR')
    throw new Error('not a PNG (missing signature or IHDR)');
  return { width: buf.readUInt32BE(16), height: buf.readUInt32BE(20) };
}

/**
 * Full-page screenshot that also captures apps whose content scrolls inside an inner container.
 * The tallest inner scroll container (taller than the document) and its ancestors are expanded (overflow visible,
 * height auto); inline styles are restored in `finally`. The shot is taken with fullPage and scale 'css'; its
 * IHDR height is checked, and a capture that stayed viewport-sized while content is taller is flagged
 * CAPTURE_SHORT. When the full-page shot throws, a viewport shot is taken instead and recorded.
 * @param {import('playwright').Page} page - Settled page.
 * @param {string} file - Output PNG path (directories are created).
 * @param {{timeout?: number}} [opts] - Screenshot timeout (default 30 s).
 * @returns {Promise<{file: string, mode: 'document'|'expanded'|'viewport-fallback', width: number, height: number, contentHeight: number, short: boolean, code: string|null, error: string|null}>} Capture facts.
 */
export async function fullPageShot(page, file, opts = {}) {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  const viewport = page.viewportSize() ?? { width: 0, height: 0 };
  const expanded = await page
    .evaluate(() => {
      const docH = document.documentElement.scrollHeight;
      let best = null;
      for (const el of document.querySelectorAll('body *')) {
        const oy = getComputedStyle(el).overflowY;
        if ((oy !== 'auto' && oy !== 'scroll') || el.scrollHeight <= el.clientHeight + 2) continue;
        const isMain = el.matches('main, [role="main"]');
        if (!best || el.scrollHeight > best.h || (el.scrollHeight === best.h && isMain && !best.isMain))
          best = { el, h: el.scrollHeight, isMain };
      }
      if (!best || best.h <= docH + 2) return null;
      const saved = [];
      for (let n = best.el; n && n !== document.documentElement; n = n.parentElement) {
        saved.push([n, n.getAttribute('style')]);
        const r = n.getBoundingClientRect();
        const shell =
          getComputedStyle(n).position === 'fixed' && r.width >= innerWidth - 2 && r.height >= innerHeight - 2;
        for (const [k, v] of [
          ['height', 'auto'],
          ['max-height', 'none'],
          ['min-height', '0'],
          ['overflow', 'visible'],
        ])
          n.style.setProperty(k, v, 'important');
        if (shell) n.style.setProperty('position', 'static', 'important');
      }
      Object.defineProperty(window, '__siteAuditSavedStyles', { value: saved, configurable: true });
      window.scrollTo(0, 0);
      return { scrollHeight: best.h };
    })
    .catch(() => null);
  let mode = expanded ? 'expanded' : 'document';
  let error = null;
  try {
    if (expanded) await page.evaluate(() => new Promise((r) => requestAnimationFrame(() => r()))).catch(() => {});
    try {
      await page.screenshot({ path: file, fullPage: true, scale: 'css', timeout: opts.timeout ?? 30000 });
    } catch (err) {
      error = String(err?.message ?? err).split('\n')[0].slice(0, 200);
      mode = 'viewport-fallback';
      await page.screenshot({ path: file, scale: 'css', timeout: 15000 });
    }
  } finally {
    if (expanded) {
      await page
        .evaluate(() => {
          for (const [n, st] of window.__siteAuditSavedStyles ?? []) {
            if (st === null) n.removeAttribute('style');
            else n.setAttribute('style', st);
          }
          delete window.__siteAuditSavedStyles;
          window.scrollTo(0, 0);
        })
        .catch(() => {});
    }
  }
  const { width, height } = pngSize(file);
  const docHeight = await page.evaluate(() => document.documentElement.scrollHeight).catch(() => 0);
  const contentHeight = Math.max(docHeight, expanded?.scrollHeight ?? 0);
  const short = viewport.height > 0 && contentHeight > viewport.height + 2 && height <= viewport.height;
  return {
    file,
    mode,
    width,
    height,
    contentHeight,
    short,
    code: short || mode === 'viewport-fallback' ? 'CAPTURE_SHORT' : null,
    error,
  };
}

// ---------------------------------------------------------------------------------------------------------------
// Colour maths (shared between Node and the page through the serialised kit)
// ---------------------------------------------------------------------------------------------------------------

/**
 * Colour kit factory. Self-contained so it can be serialised into the page with toString(); `parse` turns any
 * CSS colour string into [r, g, b, a] (0-255, alpha 0-1) or null. Element helpers use the page's getComputedStyle.
 * @param {(s: string) => number[]|null} parse - Colour parser.
 * @returns {object} Kit: parseColor, over, overRgba, mix, luminance, contrastRatio, gradientStops, gradientAverage,
 *   isLargeText, thresholdFor, layerOf, composite, textContrast, groupOpacity.
 */
export function colorKit(parse) {
  const cache = new Map();
  const parseColor = (str) => {
    const s = String(str ?? '').trim();
    if (!s) return [0, 0, 0, 0];
    if (cache.has(s)) return cache.get(s);
    const c = parse(s) ?? [0, 0, 0, 0];
    cache.set(s, c);
    return c;
  };
  /** fg (rgba) over an opaque bg (rgb): opaque result. */
  const over = (fg, bg) => {
    const a = fg[3] ?? 1;
    return [fg[0] * a + bg[0] * (1 - a), fg[1] * a + bg[1] * (1 - a), fg[2] * a + bg[2] * (1 - a), 1];
  };
  /** Porter-Duff source-over for two translucent colours. */
  const overRgba = (top, bottom) => {
    const at = top[3];
    const ab = bottom[3];
    const a = at + ab * (1 - at);
    if (a <= 0) return [0, 0, 0, 0];
    const ch = (i) => (top[i] * at + bottom[i] * ab * (1 - at)) / a;
    return [ch(0), ch(1), ch(2), a];
  };
  /** Weighted mix: t of a, (1 - t) of b (group opacity over what lies beneath). */
  const mix = (a, b, t) => [a[0] * t + b[0] * (1 - t), a[1] * t + b[1] * (1 - t), a[2] * t + b[2] * (1 - t), 1];
  const lin = (v) => {
    const s = v / 255;
    return s <= 0.04045 ? s / 12.92 : ((s + 0.055) / 1.055) ** 2.4;
  };
  const luminance = (c) => 0.2126 * lin(c[0]) + 0.7152 * lin(c[1]) + 0.0722 * lin(c[2]);
  const contrastRatio = (a, b) => {
    const la = luminance(a);
    const lb = luminance(b);
    return (Math.max(la, lb) + 0.05) / (Math.min(la, lb) + 0.05);
  };
  const STOP_RE =
    /(?:rgba?|hsla?|hwb|lab|lch|oklab|oklch|color)\([^()]*\)|#[0-9a-fA-F]{3,8}\b|\btransparent\b/g;
  /** Every colour stop of the gradients in a background-image value, in order. Empty without a gradient. */
  const gradientStops = (bgImage) => {
    const value = String(bgImage ?? '');
    if (!/gradient\(/i.test(value)) return [];
    return (value.match(STOP_RE) ?? []).map((s) => parseColor(s));
  };
  /** Average of every gradient stop in a background-image value, premultiplied by alpha. null without stops. */
  const gradientAverage = (bgImage) => {
    const stops = gradientStops(bgImage);
    if (!stops.length) return null;
    let r = 0;
    let g = 0;
    let b = 0;
    let a = 0;
    for (const c of stops) {
      r += c[0] * c[3];
      g += c[1] * c[3];
      b += c[2] * c[3];
      a += c[3];
    }
    if (a <= 0) return [0, 0, 0, 0];
    return [r / a, g / a, b / a, a / stops.length];
  };
  /** WCAG large text: at least 24 px, or at least 18.66 px (14 pt) and bold. */
  const isLargeText = (fontSizePx, fontWeight) => {
    const px = parseFloat(fontSizePx);
    const w = fontWeight === 'bold' ? 700 : parseFloat(fontWeight) || 400;
    return px >= 24 || (px >= 18.66 && w >= 700);
  };
  /** Minimum ratio: 4.5 normal text, 3 large text and non-text. */
  const thresholdFor = (kind, large) => (kind === 'nontext' || large ? 3 : 4.5);
  /**
   * Background layer of one element: colour with any gradient average painted over it; url() images flagged.
   * `stops` lists each gradient stop painted over the background colour (null without a gradient), so a caller
   * can test text against every colour the gradient really paints instead of an average it never paints.
   */
  const layerOf = (style) => {
    const base = parseColor(style.backgroundColor);
    let color = base;
    const img = style.backgroundImage;
    let image = false;
    let stops = null;
    if (img && img !== 'none') {
      if (/url\(/i.test(img)) image = true;
      const g = gradientAverage(img);
      if (g && g[3] > 0) {
        color = base[3] > 0 ? overRgba(g, base) : g;
        stops = gradientStops(img).map((c) => (base[3] > 0 ? overRgba(c, base) : c));
      }
    }
    return { color, image, stops };
  };
  /** Border box of an absolutely or fixed positioned pseudo-element of `node`, from its resolved style. */
  const pseudoBox = (node, ps) => {
    let ox = 0;
    let oy = 0;
    if (ps.position === 'absolute') {
      // The usual scrim sits in a positioned host; any other containing block cannot be located cheaply.
      const hs = getComputedStyle(node);
      if (hs.position === 'static') return null;
      const r = node.getBoundingClientRect();
      ox = r.left + (parseFloat(hs.borderLeftWidth) || 0);
      oy = r.top + (parseFloat(hs.borderTopWidth) || 0);
    }
    const px = (v) => parseFloat(v);
    const left = px(ps.left);
    const top = px(ps.top);
    const extraW = (px(ps.paddingLeft) || 0) + (px(ps.paddingRight) || 0) + (px(ps.borderLeftWidth) || 0) + (px(ps.borderRightWidth) || 0);
    const extraH = (px(ps.paddingTop) || 0) + (px(ps.paddingBottom) || 0) + (px(ps.borderTopWidth) || 0) + (px(ps.borderBottomWidth) || 0);
    const width = px(ps.width) + (ps.boxSizing === 'border-box' ? 0 : extraW);
    const height = px(ps.height) + (ps.boxSizing === 'border-box' ? 0 : extraH);
    if (![left, top, width, height].every(Number.isFinite)) return null;
    return { left: ox + left, top: oy + top, right: ox + left + width, bottom: oy + top + height };
  };
  /**
   * Overlay painted by an absolutely positioned ::before/::after of `node` over the `target` box (the scrim
   * pattern). A plain colour that covers the whole target is returned as `color`; a pseudo-element that misses the
   * target is ignored; anything else that paints there (an image, a gradient, a partial cover, a box that cannot
   * be located) makes the result uncertain. On the target itself a pseudo-element can paint over or under its
   * text, so one covering more than a quarter of it is uncertain and a smaller one (an underline bar) is ignored.
   */
  const pseudoOverlay = (node, target, self) => {
    let color = null;
    let uncertain = false;
    for (const which of ['::before', '::after']) {
      const ps = getComputedStyle(node, which);
      if (!ps || ps.content === 'none' || ps.content === 'normal' || ps.display === 'none') continue;
      if (ps.position !== 'absolute' && ps.position !== 'fixed') continue;
      const op = parseFloat(ps.opacity);
      const alpha = Number.isFinite(op) ? op : 1;
      if (alpha <= 0 || ps.visibility !== 'visible') continue;
      const bg = parseColor(ps.backgroundColor);
      const img = Boolean(ps.backgroundImage) && ps.backgroundImage !== 'none';
      if (bg[3] <= 0 && !img) continue;
      const box = pseudoBox(node, ps);
      if (!box) {
        uncertain = true;
        continue;
      }
      const w = Math.min(box.right, target.right) - Math.max(box.left, target.left);
      const h = Math.min(box.bottom, target.bottom) - Math.max(box.top, target.top);
      if (w <= 0 || h <= 0) continue;
      const area = Math.max(1, target.width * target.height);
      if (self) {
        if ((w * h) / area > 0.25) uncertain = true;
        continue;
      }
      const covers = box.left <= target.left + 1 && box.top <= target.top + 1 && box.right >= target.right - 1 && box.bottom >= target.bottom - 1;
      if (img || !covers) {
        uncertain = true;
        continue;
      }
      const c = [bg[0], bg[1], bg[2], bg[3] * alpha];
      color = color ? overRgba(c, color) : c;
    }
    return { color, uncertain };
  };
  /**
   * Final rendered colours at an element, composited over white along the ancestor chain, applying each
   * ancestor's opacity to its whole group and each ancestor's covering ::before/::after scrim. fg (optional) is
   * painted over the element's own background. When the chain holds a gradient, `variants` lists the result
   * against each stop of the innermost gradient (the one nearest the element); otherwise it is empty.
   */
  const composite = (el, fg) => {
    const chain = [];
    for (let n = el; n && n.nodeType === 1; n = n.parentElement) chain.unshift(n);
    if (!chain.length) return { bg: [255, 255, 255, 1], fg: fg ?? [0, 0, 0, 1], uncertain: true, variants: [] };
    let uncertain = false;
    const target = el.getBoundingClientRect();
    const info = chain.map((n, i) => {
      const st = getComputedStyle(n);
      const layer = layerOf(st);
      if (layer.image) uncertain = true;
      const overlay = pseudoOverlay(n, target, i === chain.length - 1);
      if (overlay.uncertain) uncertain = true;
      return { st, layer, overlay: overlay.color };
    });
    const render = (i, under, swap) => {
      const { st, layer, overlay } = info[i];
      const own = swap && swap.index === i ? swap.color : layer.color;
      let inner = own[3] > 0 ? over(own, under) : under;
      if (overlay && overlay[3] > 0) inner = over(overlay, inner);
      let res = i === chain.length - 1 ? { bg: inner, fg: fg ? over(fg, inner) : inner } : render(i + 1, inner, swap);
      const o = parseFloat(st.opacity);
      if (Number.isFinite(o) && o < 1) res = { bg: mix(res.bg, under, o), fg: mix(res.fg, under, o) };
      return res;
    };
    const white = [255, 255, 255, 1];
    const res = render(0, white, null);
    let variants = [];
    for (let i = chain.length - 1; i >= 0; i -= 1) {
      const stops = info[i].layer.stops;
      if (!stops || stops.length < 2) continue;
      variants = stops.map((color) => render(0, white, { index: i, color }));
      break;
    }
    return { ...res, uncertain, variants };
  };
  /** Product of opacity along the ancestor chain (the element's group opacity). */
  const groupOpacity = (el) => {
    let o = 1;
    for (let n = el; n && n.nodeType === 1; n = n.parentElement) o *= parseFloat(getComputedStyle(n).opacity) || 0;
    return o;
  };
  const round2 = (v) => Math.round(v * 100) / 100;
  const rgbOut = (c) => [Math.round(c[0]), Math.round(c[1]), Math.round(c[2])];
  /**
   * Text contrast of an element against its composited background, with the WCAG threshold that applies.
   * Over a gradient the text is tested against every stop: it passes when every stop passes, fails (reporting the
   * best stop) when every stop fails, and is uncertain when the stops straddle the threshold.
   */
  const textContrast = (el) => {
    const st = getComputedStyle(el);
    const fg = parseColor(st.color);
    const res = composite(el, fg);
    const large = isLargeText(st.fontSize, st.fontWeight);
    const threshold = thresholdFor('text', large);
    let pick = res;
    let ratio = round2(contrastRatio(res.fg, res.bg));
    let uncertain = res.uncertain;
    if (res.variants.length) {
      const scored = res.variants.map((v) => ({ v, r: round2(contrastRatio(v.fg, v.bg)) }));
      const passing = scored.filter((x) => x.r >= threshold).length;
      if (passing > 0 && passing < scored.length) uncertain = true;
      const best = scored.reduce((a, b) => (b.r > a.r ? b : a));
      pick = best.v;
      ratio = passing === scored.length ? Math.min(...scored.map((x) => x.r)) : best.r;
    }
    return { ratio, threshold, pass: ratio >= threshold, large, fg: rgbOut(pick.fg), bg: rgbOut(pick.bg), uncertain };
  };
  return {
    parseColor,
    over,
    overRgba,
    mix,
    luminance,
    contrastRatio,
    gradientAverage,
    gradientStops,
    isLargeText,
    thresholdFor,
    layerOf,
    composite,
    groupOpacity,
    textContrast,
  };
}

/**
 * In-page parser: rgb()/rgba() fast path, otherwise the canvas fillStyle round-trip, which accepts every colour
 * syntax the browser supports (hsl, oklch, color(), named colours) and returns sRGB. null when invalid.
 * @param {string} str - CSS colour.
 * @returns {number[]|null} [r, g, b, a].
 */
export function canvasParseColor(str) {
  const s = String(str).trim();
  const m = /^rgba?\(\s*([\d.]+)[,\s]+([\d.]+)[,\s]+([\d.]+)(?:\s*[,/]\s*([\d.]+)(%?))?\s*\)$/i.exec(s);
  if (m) {
    const a = m[4] === undefined ? 1 : m[5] ? parseFloat(m[4]) / 100 : parseFloat(m[4]);
    return [parseFloat(m[1]), parseFloat(m[2]), parseFloat(m[3]), a];
  }
  if (s.toLowerCase() === 'transparent') return [0, 0, 0, 0];
  if (!canvasParseColor.ctx) {
    const canvas = document.createElement('canvas');
    canvas.width = 1;
    canvas.height = 1;
    canvasParseColor.ctx = canvas.getContext('2d', { willReadFrequently: true });
  }
  const ctx = canvasParseColor.ctx;
  ctx.fillStyle = '#010203';
  ctx.fillStyle = s;
  if (ctx.fillStyle === '#010203' && !/^#010203$/i.test(s) && s.replace(/\s/g, '') !== 'rgb(1,2,3)') return null;
  ctx.clearRect(0, 0, 1, 1);
  ctx.fillRect(0, 0, 1, 1);
  const d = ctx.getImageData(0, 0, 1, 1).data;
  return [d[0], d[1], d[2], d[3] / 255];
}

/**
 * Node-side parser for the syntaxes computed styles serialise to: rgb(), rgba(), #hex, transparent.
 * @param {string} str - CSS colour.
 * @returns {number[]|null} [r, g, b, a] or null when unsupported.
 */
export function parseCssColor(str) {
  const s = String(str ?? '').trim().toLowerCase();
  if (s === 'transparent') return [0, 0, 0, 0];
  let m = /^#([0-9a-f]{3,8})$/.exec(s);
  if (m) {
    let h = m[1];
    if (h.length === 3 || h.length === 4) h = [...h].map((c) => c + c).join('');
    if (h.length !== 6 && h.length !== 8) return null;
    const n = (i) => parseInt(h.slice(i, i + 2), 16);
    return [n(0), n(2), n(4), h.length === 8 ? n(6) / 255 : 1];
  }
  m = /^rgba?\(([^)]+)\)$/.exec(s);
  if (!m) return null;
  const parts = m[1].split(/[\s,/]+/).filter(Boolean);
  if (parts.length < 3) return null;
  const ch = (v) => (v.endsWith('%') ? (parseFloat(v) / 100) * 255 : parseFloat(v));
  const alpha = parts[3] === undefined ? 1 : parts[3].endsWith('%') ? parseFloat(parts[3]) / 100 : parseFloat(parts[3]);
  const c = [ch(parts[0]), ch(parts[1]), ch(parts[2]), alpha];
  return c.every(Number.isFinite) ? c : null;
}

/** Node-side colour kit (pure functions only; element helpers need a DOM). */
export const color = colorKit(parseCssColor);

// ---------------------------------------------------------------------------------------------------------------
// Selectors and the in-page kit
// ---------------------------------------------------------------------------------------------------------------

/**
 * Stable CSS path for an element: a unique non-generated id or data-testid anchors it, else tag names with
 * :nth-of-type up to body. Class names are never used (they churn between builds). Serialised into the page.
 * @param {Element} el - Element.
 * @returns {string} Selector, '' for non-elements.
 */
export function cssPath(el) {
  if (!el || el.nodeType !== 1) return '';
  const esc = (s) => (globalThis.CSS?.escape ? CSS.escape(s) : String(s).replace(/[^\w-]/g, (c) => `\\${c}`));
  const generated = (id) => /\d{3,}|[0-9a-f]{8,}|^[:_]|:|^(?:radix|headlessui|react|mui|chakra|ember|ng|vue|svelte)[-_]/i.test(id);
  const unique = (sel) => {
    try {
      return document.querySelectorAll(sel).length === 1;
    } catch {
      return false;
    }
  };
  const parts = [];
  for (let n = el; n && n.nodeType === 1; n = n.parentElement) {
    const tag = n.localName;
    if (n.id && !generated(n.id) && unique(`#${esc(n.id)}`)) {
      parts.unshift(`#${esc(n.id)}`);
      break;
    }
    for (const attr of ['data-testid', 'data-test', 'data-qa']) {
      const v = n.getAttribute(attr);
      if (v && unique(`${tag}[${attr}="${v.replace(/"/g, '\\"')}"]`)) {
        parts.unshift(`${tag}[${attr}="${v.replace(/"/g, '\\"')}"]`);
        return parts.join(' > ');
      }
    }
    if (tag === 'body' || tag === 'html') {
      parts.unshift(tag);
      break;
    }
    const parent = n.parentElement;
    let seg = tag;
    if (parent) {
      const same = Array.from(parent.children).filter((c) => c.localName === tag);
      if (same.length > 1) seg += `:nth-of-type(${same.indexOf(n) + 1})`;
    }
    parts.unshift(seg);
  }
  return parts.join(' > ');
}

/**
 * Script injected into every frame by newContext (and on demand by ensurePageKit). Defines a non-enumerable
 * window.__siteAudit = {color, cssPath, external} and records mailto:/tel:/sms: link clicks without following them.
 */
export const PAGE_KIT_SCRIPT = `(() => {
  if (window.__siteAudit) return;
  const color = (${colorKit.toString()})(${canvasParseColor.toString()});
  const cssPath = ${cssPath.toString()};
  const external = [];
  Object.defineProperty(window, '__siteAudit', {
    value: Object.freeze({ color, cssPath, external }),
    enumerable: false,
    configurable: false,
    writable: false,
  });
  window.addEventListener('click', function siteAuditExternalClick(ev) {
    const a = ev.target && ev.target.closest ? ev.target.closest('a[href]') : null;
    if (!a) return;
    const href = a.getAttribute('href') || '';
    const m = /^\\s*(mailto|tel|sms):/i.exec(href);
    if (!m) return;
    ev.preventDefault();
    const row = { kind: 'external', scheme: m[1].toLowerCase(), href: href.slice(0, 300) };
    external.push(row);
    if (typeof window.__siteAuditRecord === 'function') window.__siteAuditRecord(row).catch(() => {});
  }, true);
})();`;

/**
 * Make sure window.__siteAudit exists in the page's main frame (pages created outside newContext).
 * @param {import('playwright').Page} page - Page.
 * @returns {Promise<void>} Resolves when installed.
 */
export async function ensurePageKit(page) {
  await page.evaluate(PAGE_KIT_SCRIPT);
}

// ---------------------------------------------------------------------------------------------------------------
// Finding ids and detail normalisation
// ---------------------------------------------------------------------------------------------------------------

/**
 * Normalise a finding detail for clustering and ids: strip query strings, uuids, long ids, hex runs, digit-bearing
 * #ids and numbers; collapse whitespace; lowercase.
 * @param {string} detail - Raw detail.
 * @returns {string} Normalised detail.
 */
export function normalizeDetail(detail) {
  return String(detail ?? '')
    .replace(/\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b/gi, '<uuid>')
    .replace(/\?[^\s"'`)<>]*/g, '')
    .replace(/#[\w-]*\d[\w-]*/g, '#<id>')
    .replace(/\b(?=[\w-]*\d)(?=[\w-]*[a-z])[\w-]{16,}\b/gi, '<id>')
    .replace(/\b[0-9a-f]{8,}\b/gi, '<hex>')
    .replace(/[-+]?\d+(?:[.,]\d+)*/g, '<n>')
    .replace(/\s+/g, ' ')
    .trim()
    .toLowerCase();
}

/**
 * Finding id in the scripts/findings.sh style: 'F-' + first 8 hex of sha256(check NUL url NUL normalized detail).
 * The URL is normalised when it parses as http(s).
 * @param {string} check - Probe code.
 * @param {string} url - Page URL.
 * @param {string} detail - Raw detail (normalised here).
 * @returns {string} Finding id.
 */
export function findingId(check, url, detail) {
  const u = normalizeUrl(url) ?? String(url ?? '');
  const h = createHash('sha256').update(`${check}\0${u}\0${normalizeDetail(detail)}`).digest('hex');
  return `F-${h.slice(0, 8)}`;
}

// ---------------------------------------------------------------------------------------------------------------
// Registry
// ---------------------------------------------------------------------------------------------------------------

let registryCache = null;

/**
 * Probe registry (registry.json): the single source of probe codes, classes and severities.
 * @returns {Array<{code: string, class: string, severity: string, description: string, fpBudget: number}>} Entries.
 */
export function loadRegistry() {
  if (!registryCache) registryCache = JSON.parse(fs.readFileSync(path.join(HERE, 'registry.json'), 'utf8'));
  return registryCache;
}

/**
 * Registry entry for a code.
 * @param {string} code - Probe code.
 * @returns {object} Entry.
 * @throws {Error} For an unknown code (collectors must not invent codes).
 */
export function probeInfo(code) {
  const e = loadRegistry().find((r) => r.code === code);
  if (!e) throw new Error(`unknown probe code ${code}: add it to scripts/site-audit/registry.json`);
  return e;
}

// ---------------------------------------------------------------------------------------------------------------
// State files and atomic writes
// ---------------------------------------------------------------------------------------------------------------

/**
 * Write a file atomically: temp file in the same directory, fsync, rename.
 * @param {string} file - Destination.
 * @param {string|Buffer} data - Contents.
 * @returns {void}
 */
export function writeFileAtomic(file, data) {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  const tmp = path.join(path.dirname(file), `.${path.basename(file)}.${process.pid}.${Date.now()}.tmp`);
  const fd = fs.openSync(tmp, 'w');
  try {
    fs.writeSync(fd, data);
    fs.fsyncSync(fd);
  } finally {
    fs.closeSync(fd);
  }
  try {
    fs.renameSync(tmp, file);
  } catch (error) {
    fs.rmSync(tmp, { force: true });
    throw error;
  }
}

/**
 * Atomically write pretty JSON with a trailing newline.
 * @param {string} file - Destination.
 * @param {unknown} value - JSON-serialisable value.
 * @returns {void}
 */
export function writeJsonAtomic(file, value) {
  writeFileAtomic(file, `${JSON.stringify(value, null, 2)}\n`);
}

/**
 * Atomically replace a JSONL file with the given rows (one compact object per line).
 * @param {string} file - Destination.
 * @param {unknown[]} rows - Rows.
 * @returns {void}
 */
export function writeJsonlAtomic(file, rows) {
  writeFileAtomic(file, rows.map((r) => JSON.stringify(r)).join('\n') + (rows.length ? '\n' : ''));
}

/**
 * Append rows to a JSONL file in one write call (O_APPEND), so concurrent appenders never interleave lines.
 * @param {string} file - JSONL file.
 * @param {unknown|unknown[]} rows - Row or rows.
 * @returns {void}
 */
export function appendJsonl(file, rows) {
  const list = Array.isArray(rows) ? rows : [rows];
  if (!list.length) return;
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.appendFileSync(file, list.map((r) => JSON.stringify(r)).join('\n') + '\n');
}

/**
 * Read JSON, or the fallback when the file is missing.
 * @param {string} file - JSON file.
 * @param {unknown} [fallback] - Value for a missing file.
 * @returns {any} Parsed value.
 * @throws {Error} When the file exists but does not parse.
 */
export function readJson(file, fallback = null) {
  let text;
  try {
    text = fs.readFileSync(file, 'utf8');
  } catch (error) {
    if (error.code === 'ENOENT') return fallback;
    throw error;
  }
  try {
    return JSON.parse(text);
  } catch (error) {
    throw new Error(`${file}: invalid JSON (${error.message})`);
  }
}

/**
 * Read a JSONL file; blank lines are skipped, a torn final line (crash mid-append) is ignored.
 * @param {string} file - JSONL file.
 * @returns {any[]} Rows ([] when missing).
 * @throws {Error} On an unparseable line other than the last.
 */
export function readJsonl(file) {
  let text;
  try {
    text = fs.readFileSync(file, 'utf8');
  } catch (error) {
    if (error.code === 'ENOENT') return [];
    throw error;
  }
  const lines = text.split('\n');
  const rows = [];
  for (let i = 0; i < lines.length; i += 1) {
    const line = lines[i].trim();
    if (!line) continue;
    try {
      rows.push(JSON.parse(line));
    } catch (error) {
      const torn = lines.slice(i + 1).every((l) => !l.trim());
      if (!torn) throw new Error(`${file}:${i + 1}: invalid JSONL (${error.message})`);
    }
  }
  return rows;
}

/**
 * Atomic read-modify-write of a JSON file.
 * @param {string} file - JSON file.
 * @param {unknown} fallback - Starting value when missing.
 * @param {(value: any) => any} fn - Returns the new value (or mutates and returns undefined).
 * @returns {any} The written value.
 */
export function updateJson(file, fallback, fn) {
  const cur = readJson(file, structuredClone(fallback));
  const next = fn(cur);
  const value = next === undefined ? cur : next;
  writeJsonAtomic(file, value);
  return value;
}

/**
 * Paths of every state file defined in CONTRACT.md.
 * @param {string} out - Output directory.
 * @returns {Record<string, string>} Named absolute paths.
 */
export function statePaths(out) {
  const root = path.resolve(out);
  const state = path.join(root, 'state');
  return {
    out: root,
    state,
    run: path.join(state, 'run.json'),
    pages: path.join(state, 'pages.json'),
    interactions: path.join(state, 'interactions.jsonl'),
    rounds: path.join(state, 'rounds.jsonl'),
    probes: path.join(state, 'probes.jsonl'),
    fingerprints: path.join(state, 'fingerprints.json'),
    vitals: path.join(state, 'vitals.json'),
    seo: path.join(state, 'seo.json'),
    screenshots: path.join(root, 'screenshots'),
    screenshotsIndex: path.join(root, 'screenshots', 'index.json'),
    crops: path.join(root, 'screenshots', 'crops'),
  };
}

/**
 * Refuse an --out path that contains files git tracks. A path outside any work tree, or a gitignored path, is
 * fine; an untracked path that is not ignored is allowed with a stderr warning (it could be committed by mistake).
 * @param {string} out - Output directory.
 * @returns {{inRepo: boolean, ignored: boolean|null, top: string|null}} Facts about the path.
 * @throws {UsageError} When the path is the work-tree root or holds tracked files.
 */
export function assertOutNotTracked(out) {
  const abs = path.resolve(out);
  let existing = abs;
  const rest = [];
  while (!fs.existsSync(existing)) {
    rest.unshift(path.basename(existing));
    const parent = path.dirname(existing);
    if (parent === existing) break;
    existing = parent;
  }
  let probeDir = existing;
  if (fs.existsSync(existing) && !fs.statSync(existing).isDirectory()) probeDir = path.dirname(existing);
  let top;
  try {
    top = execFileSync('git', ['-C', probeDir, 'rev-parse', '--show-toplevel'], {
      encoding: 'utf8',
      stdio: ['ignore', 'pipe', 'ignore'],
    }).trim();
  } catch {
    return { inRepo: false, ignored: null, top: null };
  }
  if (!top) return { inRepo: false, ignored: null, top: null };
  const realTop = fs.realpathSync(top);
  const real = path.join(fs.realpathSync(existing), ...rest);
  const rel = path.relative(realTop, real);
  if (rel.startsWith('..') || path.isAbsolute(rel)) return { inRepo: false, ignored: null, top: null };
  if (rel === '') throw new UsageError(`--out must not be the git work-tree root (${realTop})`);
  const tracked = execFileSync('git', ['-C', realTop, 'ls-files', '-z', '--', rel], {
    encoding: 'utf8',
    stdio: ['ignore', 'pipe', 'ignore'],
    maxBuffer: 64 * 1024 * 1024,
  });
  if (tracked.length > 0)
    throw new UsageError(
      `--out ${abs} holds files tracked by git (${tracked.split('\0').filter(Boolean).length}); choose a gitignored or outside-repo directory`
    );
  const ignored = spawnSync('git', ['-C', realTop, 'check-ignore', '-q', '--', rel], { stdio: 'ignore' }).status === 0;
  if (!ignored)
    process.stderr.write(`site-audit: warning: --out ${abs} is inside the git work tree and not gitignored\n`);
  return { inRepo: true, ignored, top: realTop };
}

/**
 * Validate --out (assertOutNotTracked) and create <out>/state and <out>/screenshots.
 * @param {string} out - Output directory.
 * @returns {ReturnType<typeof statePaths>} State paths.
 */
export function prepareOut(out) {
  assertOutNotTracked(out);
  const p = statePaths(out);
  fs.mkdirSync(p.state, { recursive: true });
  fs.mkdirSync(p.screenshots, { recursive: true });
  return p;
}

/**
 * Merge a context's blocked writes and third-party blocks into run.json and clear them from the sink.
 * run.json gets blockedWrites (rows with sub and at), blockedWriteCount and thirdPartyBlocked {host: count}.
 * @param {string} out - Output directory.
 * @param {ReturnType<typeof newEventSink>} events - Sink.
 * @param {string} sub - Subcommand name recorded on each row.
 * @returns {{blockedWrites: number, thirdParty: number}} Rows flushed.
 */
export function flushRunEvents(out, events, sub) {
  const writes = events.blockedWrites.splice(0);
  const third = events.thirdParty.splice(0);
  if (!writes.length && !third.length) return { blockedWrites: 0, thirdParty: 0 };
  const at = new Date().toISOString();
  updateJson(statePaths(out).run, {}, (run) => {
    const list = Array.isArray(run.blockedWrites) ? run.blockedWrites : [];
    for (const w of writes) list.push({ ...w, sub, at });
    run.blockedWriteCount = (run.blockedWriteCount ?? list.length - writes.length) + writes.length;
    run.blockedWrites = list.slice(-5000);
    const tp = run.thirdPartyBlocked ?? {};
    for (const t of third) tp[t.host] = (tp[t.host] ?? 0) + 1;
    run.thirdPartyBlocked = tp;
  });
  return { blockedWrites: writes.length, thirdParty: third.length };
}

// ---------------------------------------------------------------------------------------------------------------
// HTTP from Node (read-only)
// ---------------------------------------------------------------------------------------------------------------

export const USER_AGENT = 'Mozilla/5.0 (compatible; blitz-site-audit)';

/**
 * Read-only HTTP request from Node with a timeout and the shared rate limiter. Only GET and HEAD are allowed.
 * @param {string} url - Absolute URL.
 * @param {{method?: 'GET'|'HEAD', timeout?: number, limiter?: {take: () => Promise<void>}, redirect?: 'follow'|'manual', headers?: object}} [opts] - Options.
 * @returns {Promise<{ok: boolean, status: number|null, url: string, redirected: boolean, location: string|null, headers: Record<string, string>, text: string|null, error: string|null, ms: number}>} Result (never throws for network errors).
 * @throws {Error} For a write method.
 */
export async function httpRequest(url, opts = {}) {
  const method = (opts.method ?? 'GET').toUpperCase();
  if (method !== 'GET' && method !== 'HEAD') throw new Error(`httpRequest is read-only; refused ${method}`);
  if (opts.limiter) await opts.limiter.take();
  const t0 = Date.now();
  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), opts.timeout ?? 15000);
  try {
    const res = await fetch(url, {
      method,
      redirect: opts.redirect ?? 'follow',
      signal: ctrl.signal,
      headers: { 'user-agent': USER_AGENT, ...(opts.headers ?? {}) },
    });
    const text = method === 'GET' ? await res.text() : null;
    return {
      ok: res.ok,
      status: res.status,
      url: res.url || url,
      redirected: res.redirected,
      location: res.headers.get('location'),
      headers: Object.fromEntries(res.headers.entries()),
      text,
      error: null,
      ms: Date.now() - t0,
    };
  } catch (error) {
    const msg = error?.name === 'AbortError' ? 'timeout' : String(error?.cause?.code ?? error?.message ?? error);
    return { ok: false, status: null, url, redirected: false, location: null, headers: {}, text: null, error: msg, ms: Date.now() - t0 };
  } finally {
    clearTimeout(timer);
  }
}

// ---------------------------------------------------------------------------------------------------------------
// CLI parsing and entry
// ---------------------------------------------------------------------------------------------------------------

/** Flags every subcommand accepts (CONTRACT.md § Common flags). */
export const COMMON_OPTIONS = Object.freeze({
  url: { type: 'string' },
  out: { type: 'string' },
  rate: { type: 'string' },
  'stub-writes': { type: 'boolean' },
  'allow-third-party': { type: 'boolean' },
  'max-pages': { type: 'string' },
  resume: { type: 'boolean' },
  help: { type: 'boolean', short: 'h' },
});

export const DEFAULT_RATE = 2;
export const DEFAULT_MAX_PAGES = 200;

const camel = (s) => s.replace(/-([a-z])/g, (_, c) => c.toUpperCase());

/**
 * Default output directory for a target: docs/audits/website/<host> under the current directory.
 * @param {string} host - Target host.
 * @returns {string} Absolute path.
 */
export function defaultOut(host) {
  return path.resolve(process.cwd(), 'docs', 'audits', 'website', host.replace(/[^a-z0-9.-]/gi, '_'));
}

/**
 * Parse common plus subcommand flags with util.parseArgs (strict). Flags become camelCase keys.
 * @param {string[]} argv - Arguments after the subcommand.
 * @param {{options?: object, requireUrl?: boolean, allowPositionals?: boolean}} [spec] - Extra flags and rules.
 * @returns {{url: string|null, origin: string|null, host: string|null, out: string|null, rate: number, stubWrites: boolean, allowThirdParty: boolean, maxPages: number, resume: boolean, positionals: string[], [k: string]: any}} Options.
 * @throws {UsageError} On unknown or invalid flags, or --help (help flag set).
 */
export function parseCli(argv, spec = {}) {
  let parsed;
  try {
    parsed = nodeParseArgs({
      args: argv,
      options: { ...COMMON_OPTIONS, ...(spec.options ?? {}) },
      strict: true,
      allowPositionals: spec.allowPositionals ?? false,
    });
  } catch (error) {
    throw new UsageError(error.message);
  }
  const v = parsed.values;
  if (v.help) throw new UsageError('help requested', { help: true });
  const opts = { positionals: parsed.positionals };
  for (const [k, val] of Object.entries(v)) opts[camel(k)] = val;
  opts.url = null;
  opts.origin = null;
  opts.host = null;
  if (v.url !== undefined) {
    const norm = normalizeUrl(v.url);
    if (!norm) throw new UsageError(`--url must be an absolute http(s) URL: ${v.url}`);
    const u = new URL(norm);
    opts.url = norm;
    opts.origin = u.origin;
    opts.host = u.host;
  } else if (spec.requireUrl) throw new UsageError('--url is required');
  const rate = v.rate === undefined ? DEFAULT_RATE : Number(v.rate);
  if (!Number.isFinite(rate) || rate < 0) throw new UsageError(`--rate must be a number >= 0 (0 = unlimited): ${v.rate}`);
  opts.rate = rate;
  const maxPages = v['max-pages'] === undefined ? DEFAULT_MAX_PAGES : Number(v['max-pages']);
  if (!Number.isInteger(maxPages) || maxPages < 1) throw new UsageError(`--max-pages must be an integer >= 1: ${v['max-pages']}`);
  opts.maxPages = maxPages;
  opts.stubWrites = Boolean(v['stub-writes']);
  opts.allowThirdParty = Boolean(v['allow-third-party']);
  opts.resume = Boolean(v.resume);
  if (v.out !== undefined) {
    if (!v.out.trim()) throw new UsageError('--out must not be empty');
    opts.out = path.resolve(v.out);
  } else opts.out = opts.host ? defaultOut(opts.host) : null;
  return opts;
}

/**
 * Whether a module is the process entry point (node scripts/site-audit/<sub>.mjs ...).
 * @param {string} metaUrl - import.meta.url of the module.
 * @returns {boolean} True when invoked directly.
 */
export function isEntry(metaUrl) {
  if (!process.argv[1]) return false;
  try {
    return fs.realpathSync(fileURLToPath(metaUrl)) === fs.realpathSync(path.resolve(process.argv[1]));
  } catch {
    return false;
  }
}

/**
 * Run a subcommand's main(argv) when its module is the entry point, mapping errors to the exit contract:
 * UsageError -> 2 (help -> 0 with usage on stdout), ToolMissingError -> 3, GateError -> 4, anything else -> 1.
 * @param {string} metaUrl - import.meta.url of the module.
 * @param {(argv: string[]) => Promise<number|void>} main - Entry; its return value is the exit code (default 0).
 * @param {string} [usage] - Usage text printed on --help and usage errors.
 * @returns {void}
 */
export function runCli(metaUrl, main, usage = '') {
  if (!isEntry(metaUrl)) return;
  const name = path.basename(fileURLToPath(metaUrl), '.mjs');
  main(process.argv.slice(2)).then(
    (code) => {
      process.exitCode = Number.isInteger(code) ? code : EXIT.OK;
    },
    (error) => {
      if (error instanceof UsageError && error.help) {
        process.stdout.write(`${usage || `site-audit ${name}: no usage text`}\n`);
        process.exitCode = EXIT.OK;
        return;
      }
      const code = error instanceof SiteAuditError ? error.exitCode : EXIT.INTERNAL;
      process.stderr.write(`site-audit ${name}: ${error?.message ?? error}\n`);
      if (error instanceof UsageError && usage) process.stderr.write(`${usage}\n`);
      if (code === EXIT.INTERNAL && error?.stack && process.env.SITE_AUDIT_DEBUG === '1')
        process.stderr.write(`${error.stack}\n`);
      process.exitCode = code;
    }
  );
}
