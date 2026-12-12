/**
 * site-audit doctor: report tool availability and target reachability, then write <out>/state/run.json.
 *
 * Checks Playwright (and where it resolved from), a Chromium launch, axe-core (resolvable from the current
 * project's node_modules), Lighthouse (node_modules/.bin/lighthouse only), a GET of --url and a fetch of
 * robots.txt. Prints one JSON object on stdout. tools.websocketRouting says whether the loaded Playwright has
 * context.routeWebSocket; when it does not, the gap {item: "websocket blocking", reason} goes into the report's
 * gaps and into run.json's gaps, so coverage lists it in coverage_boundary.
 *
 * Exit: 0 ready · 2 usage or refused --out · 3 Playwright or Chromium missing · 4 target unreachable or >= 400.
 */
import fs from 'node:fs';
import path from 'node:path';
import { createRequire } from 'node:module';
import {
  EXIT,
  createRateLimiter,
  httpRequest,
  launchBrowser,
  loadPlaywright,
  parseCli,
  prepareOut,
  runCli,
  statePaths,
  updateJson,
  WEBSOCKET_GAP_ITEM,
  websocketRoutingGap,
} from './lib.mjs';

export const USAGE = `Usage: site-audit.sh doctor [--url <url>] [--out <dir>] [--rate <req/s>] [--stub-writes] [--allow-third-party] [--max-pages N] [--resume]
  Without --url only tools are checked and nothing is written.`;

/**
 * Resolve axe-core from the project (cwd) node_modules.
 * @param {string} projectDir - Project directory.
 * @returns {{ok: boolean, path: string|null, version: string|null}} Availability.
 */
export function findAxe(projectDir) {
  try {
    const req = createRequire(path.join(projectDir, 'package.json'));
    const p = req.resolve('axe-core/axe.min.js', { paths: [projectDir] });
    if (!p.startsWith(path.resolve(projectDir) + path.sep)) return { ok: false, path: null, version: null };
    let version = null;
    try {
      version = JSON.parse(fs.readFileSync(path.join(path.dirname(p), 'package.json'), 'utf8')).version ?? null;
    } catch {
      version = null;
    }
    return { ok: true, path: p, version };
  } catch {
    return { ok: false, path: null, version: null };
  }
}

/**
 * Lighthouse binary in the project's node_modules/.bin (never a global or downloaded copy).
 * @param {string} projectDir - Project directory.
 * @returns {{ok: boolean, path: string|null}} Availability.
 */
export function findLighthouse(projectDir) {
  const bin = path.join(projectDir, 'node_modules', '.bin', 'lighthouse');
  try {
    fs.accessSync(bin, fs.constants.X_OK);
    return { ok: true, path: bin };
  } catch {
    return { ok: false, path: null };
  }
}

/**
 * Parse robots.txt: Sitemap lines and the rules of the `*` group.
 * @param {string} text - robots.txt body.
 * @returns {{sitemaps: string[], disallow: string[], allow: string[], crawlDelay: number|null}} Parsed facts.
 */
export function parseRobots(text) {
  const sitemaps = [];
  const disallow = [];
  const allow = [];
  let crawlDelay = null;
  let inStar = false;
  let lastWasAgent = false;
  for (const raw of String(text ?? '').split(/\r?\n/)) {
    const line = raw.replace(/#.*$/, '').trim();
    if (!line) continue;
    const m = /^([a-z-]+)\s*:\s*(.*)$/i.exec(line);
    if (!m) continue;
    const key = m[1].toLowerCase();
    const val = m[2].trim();
    if (key === 'sitemap') {
      if (val) sitemaps.push(val);
      continue;
    }
    if (key === 'user-agent') {
      inStar = lastWasAgent ? inStar || val === '*' : val === '*';
      lastWasAgent = true;
      continue;
    }
    lastWasAgent = false;
    if (!inStar) continue;
    if (key === 'disallow' && val) disallow.push(val);
    else if (key === 'allow' && val) allow.push(val);
    else if (key === 'crawl-delay' && Number.isFinite(Number(val))) crawlDelay = Number(val);
  }
  return { sitemaps, disallow, allow, crawlDelay };
}

/**
 * Entry point.
 * @param {string[]} argv - Arguments after the subcommand.
 * @returns {Promise<number>} Exit code.
 */
export async function main(argv) {
  const opts = parseCli(argv);
  const projectDir = process.cwd();
  const report = {
    tool: 'site-audit',
    sub: 'doctor',
    at: new Date().toISOString(),
    url: opts.url,
    out: opts.url ? opts.out : null,
    options: {
      rate: opts.rate,
      stubWrites: opts.stubWrites,
      allowThirdParty: opts.allowThirdParty,
      maxPages: opts.maxPages,
      resume: opts.resume,
    },
    tools: {},
    target: null,
    robots: null,
    gaps: [],
    ready: false,
  };
  if (opts.url) prepareOut(opts.out);

  let toolMissing = false;
  try {
    const pw = loadPlaywright({ projectDir });
    report.tools.playwright = { ok: true, source: pw.source, package: pw.name, version: pw.version, path: pw.path };
  } catch (error) {
    toolMissing = true;
    report.tools.playwright = { ok: false, error: error.message };
  }
  if (report.tools.playwright.ok) {
    let browser = null;
    try {
      browser = await launchBrowser();
      report.tools.chromium = {
        ok: true,
        version: browser.version(),
        executable: process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE?.trim() || null,
      };
      const context = await browser.newContext();
      const wsGap = websocketRoutingGap(context, report.tools.playwright.version);
      await context.close().catch(() => {});
      report.tools.websocketRouting = wsGap ? { ok: false, reason: wsGap.reason } : { ok: true };
      if (wsGap) report.gaps.push(wsGap);
    } catch (error) {
      toolMissing = true;
      report.tools.chromium = { ok: false, error: error.message };
    } finally {
      await browser?.close().catch(() => {});
    }
  } else report.tools.chromium = { ok: false, error: 'Playwright unavailable' };
  report.tools.axe = findAxe(projectDir);
  report.tools.lighthouse = findLighthouse(projectDir);

  let unreachable = false;
  if (opts.url) {
    const limiter = createRateLimiter(opts.rate);
    const res = await httpRequest(opts.url, { limiter, timeout: 20000 });
    report.target = {
      ok: res.ok,
      status: res.status,
      finalUrl: res.url,
      redirected: res.redirected,
      ms: res.ms,
      error: res.error,
    };
    unreachable = !res.ok;
    const robotsUrl = new URL('/robots.txt', opts.origin).toString();
    const rob = await httpRequest(robotsUrl, { limiter, timeout: 15000 });
    report.robots =
      rob.status === 200 && rob.text !== null
        ? { url: robotsUrl, status: 200, ...parseRobots(rob.text) }
        : { url: robotsUrl, status: rob.status, error: rob.error, sitemaps: [], disallow: [], allow: [], crawlDelay: null };
  }
  report.ready = !toolMissing && (!opts.url || !unreachable);

  if (opts.url) {
    updateJson(statePaths(opts.out).run, {}, (run) => {
      const keep = opts.resume ? run : {};
      return {
        ...keep,
        tool: 'site-audit',
        url: opts.url,
        origin: opts.origin,
        host: opts.host,
        out: opts.out,
        startedAt: opts.resume && keep.startedAt ? keep.startedAt : report.at,
        updatedAt: report.at,
        options: report.options,
        tools: report.tools,
        target: report.target,
        robots: report.robots,
        gaps: [
          ...(Array.isArray(keep.gaps) ? keep.gaps.filter((g) => g?.item !== WEBSOCKET_GAP_ITEM) : []),
          ...report.gaps,
        ],
        blockedWrites: Array.isArray(keep.blockedWrites) ? keep.blockedWrites : [],
        blockedWriteCount: keep.blockedWriteCount ?? 0,
        thirdPartyBlocked: keep.thirdPartyBlocked ?? {},
      };
    });
  }
  process.stdout.write(`${JSON.stringify(report, null, 2)}\n`);
  if (toolMissing) return EXIT.TOOL_MISSING;
  if (unreachable) return EXIT.GATE;
  return EXIT.OK;
}

runCli(import.meta.url, main, USAGE);

