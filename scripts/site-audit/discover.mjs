/**
 * site-audit discover: alternate crawl and sweep until a full round adds no page and no state (fixed point).
 *
 *   site-audit.sh discover --url https://example.com [--out <dir>] [--max-pages N] [--rate <req/s>] [--resume]
 *                          [--max-rounds N] [crawl and sweep flags]
 *
 * A round is one `crawl --resume` (drains the frontier, including URLs a sweep found) followed by one
 * `sweep --resume` (sweeps only the pages not swept yet). Each sub-step runs as its own Node process, so its exit
 * code, its write blocker and its checkpoints behave exactly as when it is run alone. After every round one row is
 * appended to state/rounds.jsonl:
 *
 *   {round, newPages, newStates, newUrls, visited, pages, frontier, pending, states, crawl, sweep, fixedPoint, ms, at}
 *
 * `newPages` counts pages visited for the first time plus frontier URLs not known before the round; `newStates`
 * counts sweep states not known before the round. The fixed point is the first round where both are 0. The loop
 * stops there, or at --max-rounds, which is recorded as a gap in state/discover.json together with every frontier
 * URL that was still unexplained. Without --resume, state/interactions.jsonl, state/rounds.jsonl and
 * state/discover.json are cleared and the first crawl starts over; with it, round numbering and state continue.
 *
 * Exit: 0 ok (fixed point, or the round cap recorded as a gap) · 2 usage · 3 tool missing · 4 the start URL could
 * not be loaded (from crawl).
 */
import fs from 'node:fs';
import path from 'node:path';
import { spawn } from 'node:child_process';
import {
  GateError,
  HERE,
  ToolMissingError,
  UsageError,
  appendJsonl,
  parseCli,
  prepareOut,
  readJson,
  readJsonl,
  runCli,
  updateJson,
  writeJsonAtomic,
} from './lib.mjs';

export const USAGE = `Usage: site-audit.sh discover --url <url> [--out <dir>] [--rate <req/s>] [--max-pages N] [--resume]
                            [--stub-writes] [--allow-third-party] [--max-rounds N]
                            [--crawl-depth N] [--ignore-robots] [--no-external]
                            [--width N] [--scheme light|dark] [--max-controls N] [--max-states N]
                            [--state-depth N] [--crops all|default|none]
  Alternates crawl --resume and sweep --resume until a round adds no page and no state.
  --max-rounds N     round cap (default 6); reaching it without a fixed point is recorded as a gap
  --crawl-depth N    passed to crawl as --max-depth (link depth)
  --ignore-robots, --no-external                 passed to crawl
  --width, --scheme, --max-controls, --max-states, --crops   passed to sweep
  --state-depth N    passed to sweep as --max-depth (state depth below a page)
  --resume           continue from state/ (round numbering continues); without it discovery starts over
  Writes <out>/state/rounds.jsonl and <out>/state/discover.json; crawl and sweep write their own state.`;

const SUB = 'discover';
const DEFAULT_MAX_ROUNDS = 6;
const CAP_ITEM = 'discover fixed point';

/**
 * Parse a non-negative integer flag.
 * @param {string|undefined} raw - Flag value.
 * @param {number} dflt - Default.
 * @param {string} name - Flag name for messages.
 * @param {number} [min] - Minimum.
 * @returns {number} Value.
 * @throws {UsageError} When the value is not an integer >= min.
 */
function intFlag(raw, dflt, name, min = 0) {
  if (raw === undefined) return dflt;
  const n = Number(raw);
  if (!Number.isInteger(n) || n < min) throw new UsageError(`${name} must be an integer >= ${min}: ${raw}`);
  return n;
}

/**
 * Facts about pages.json used to measure a round.
 * @param {string} file - pages.json path.
 * @returns {{pages: Set<string>, frontier: string[], known: Set<string>, states: Set<string>, gapItems: Set<string>, swept: number}} Snapshot.
 */
export function snapshot(file) {
  const doc = readJson(file, null) ?? {};
  const pages = new Set((Array.isArray(doc.pages) ? doc.pages : []).map((p) => p?.url).filter(Boolean));
  const redirects = (Array.isArray(doc.pages) ? doc.pages : []).map((p) => p?.redirectedTo).filter(Boolean);
  const frontier = (Array.isArray(doc.frontier) ? doc.frontier : []).filter((u) => typeof u === 'string');
  const states = new Set((Array.isArray(doc.states) ? doc.states : []).map((s) => s?.key).filter(Boolean));
  const gapItems = new Set(
    (Array.isArray(doc.gaps) ? doc.gaps : []).filter((g) => g && g.item && g.reason).map((g) => String(g.item))
  );
  return {
    pages,
    frontier,
    known: new Set([...pages, ...redirects, ...frontier]),
    states,
    gapItems,
    swept: Array.isArray(doc.swept) ? doc.swept.length : 0,
  };
}

/**
 * The snapshot of an empty inventory (the state a fresh crawl starts from).
 * @returns {ReturnType<typeof snapshot>} Snapshot.
 */
export function emptySnapshot() {
  return { pages: new Set(), frontier: [], known: new Set(), states: new Set(), gapItems: new Set(), swept: 0 };
}

/**
 * Compare two snapshots taken before and after a round.
 * @param {ReturnType<typeof snapshot>} before - Snapshot before the round.
 * @param {ReturnType<typeof snapshot>} after - Snapshot after the round.
 * @returns {{newPages: number, visited: number, newUrls: number, newStates: number, pending: string[]}} Deltas; `pending` lists frontier URLs with no gap.
 */
export function roundDelta(before, after) {
  let visited = 0;
  for (const u of after.pages) if (!before.pages.has(u)) visited += 1;
  let newUrls = 0;
  for (const u of after.frontier) if (!before.known.has(u)) newUrls += 1;
  let newStates = 0;
  for (const k of after.states) if (!before.states.has(k)) newStates += 1;
  const pending = after.frontier.filter((u) => !after.gapItems.has(u));
  return { newPages: visited + newUrls, visited, newUrls, newStates, pending };
}

/**
 * Run one collector module as a child process and parse the JSON summary it prints on stdout.
 * @param {string} sub - Module name (crawl or sweep).
 * @param {string[]} args - Arguments.
 * @returns {Promise<{code: number, summary: object|null}>} Exit code and summary.
 */
export function runModule(sub, args) {
  return new Promise((resolve, reject) => {
    const child = spawn(process.execPath, [path.join(HERE, `${sub}.mjs`), ...args], {
      stdio: ['ignore', 'pipe', 'inherit'],
      env: process.env,
    });
    let out = '';
    child.stdout.setEncoding('utf8');
    child.stdout.on('data', (d) => {
      out += d;
    });
    child.on('error', reject);
    child.on('close', (code, signal) => {
      let summary = null;
      try {
        summary = out.trim() ? JSON.parse(out) : null;
      } catch {
        summary = null;
      }
      resolve({ code: code ?? (signal ? 1 : 0), summary });
    });
  });
}

/**
 * Map a child exit code to the exit contract.
 * @param {string} sub - Module name.
 * @param {number} code - Child exit code.
 * @returns {void}
 * @throws {UsageError|ToolMissingError|GateError|Error} For any non-zero code.
 */
function checkExit(sub, code) {
  if (code === 0) return;
  if (code === 2) throw new UsageError(`${sub} rejected its arguments (see its message above)`);
  if (code === 3) throw new ToolMissingError(`${sub}: a required tool is missing`);
  if (code === 4) throw new GateError(`${sub} failed its precondition (see its message above)`);
  throw new Error(`${sub} failed with exit ${code}`);
}

/**
 * The alternating loop, with the sub-step runner injectable for tests.
 * @param {{opts: object, paths: object, crawlArgs: string[], sweepArgs: string[], maxRounds: number,
 *   run?: (sub: string, args: string[]) => Promise<{code: number, summary: object|null}>,
 *   log?: (line: string) => void}} p - Inputs.
 * @returns {Promise<object>} Summary (also written to state/discover.json).
 */
export async function discoverLoop(p) {
  const { opts, paths, crawlArgs, sweepArgs, maxRounds } = p;
  const run = p.run ?? runModule;
  const log = p.log ?? ((line) => process.stderr.write(`${line}\n`));
  const discoverFile = path.join(paths.state, 'discover.json');

  if (!opts.resume) {
    for (const f of [paths.interactions, paths.rounds, discoverFile]) fs.rmSync(f, { force: true });
  }
  const prior = readJsonl(paths.rounds);
  const firstRound = prior.length ? Math.max(...prior.map((r) => Number(r.round) || 0)) + 1 : 1;
  const startedAt = new Date().toISOString();
  const rows = [];
  let fixedPoint = false;
  let lastPending = [];
  let freshCrawl = !opts.resume;
  const sweepFailures = [];

  for (let i = 0; i < maxRounds; i += 1) {
    const round = firstRound + i;
    const t0 = Date.now();
    const before = freshCrawl ? emptySnapshot() : snapshot(paths.pages);

    const crawl = await run('crawl', [...crawlArgs, ...(freshCrawl ? [] : ['--resume'])]);
    checkExit('crawl', crawl.code);
    freshCrawl = false;
    // Every sweep is --resume: it sweeps only pages not swept yet. A fresh run cleared interactions.jsonl and the
    // fresh crawl reset the swept list, so the first sweep covers every crawled page without stale rows.
    const sweep = await run('sweep', [...sweepArgs, '--resume']);
    const after = snapshot(paths.pages);
    // Sweep exit 4 means none of this round's targets loaded. That is fatal only while no page was ever swept (the
    // start URL itself is unreachable). In a later round the targets are new or previously failed pages, each of
    // which already carries a sweep gap in pages.json, so the loop records the round and carries on.
    if (sweep.code === 4 && after.swept > 0) {
      sweepFailures.push({ item: `sweep round ${round}`, reason: 'no page could be loaded in this round; each target has a sweep gap in state/pages.json', sub: SUB });
      log(`[discover] round ${round}: sweep loaded none of its pages; continuing (see the sweep gaps in state/pages.json)`);
    } else checkExit('sweep', sweep.code);

    const d = roundDelta(before, after);
    fixedPoint = d.newPages === 0 && d.newStates === 0;
    lastPending = d.pending;
    const row = {
      round,
      newPages: d.newPages,
      newStates: d.newStates,
      newUrls: d.newUrls,
      visited: d.visited,
      pages: after.pages.size,
      frontier: after.frontier.length,
      pending: d.pending.length,
      states: after.states.size,
      swept: after.swept,
      crawl: crawl.summary
        ? { visited: crawl.summary.visited ?? null, newPages: crawl.summary.newPages ?? null, capped: Boolean(crawl.summary.capped) }
        : null,
      sweep: sweep.summary
        ? {
            pages: sweep.summary.pages ?? null,
            controls: sweep.summary.controls ?? null,
            newUrls: sweep.summary.newUrls ?? null,
            newStates: sweep.summary.newStates ?? null,
          }
        : null,
      fixedPoint,
      ms: Date.now() - t0,
      at: new Date().toISOString(),
    };
    appendJsonl(paths.rounds, [row]);
    rows.push(row);
    log(`[discover] round ${round}: ${d.newPages} new pages, ${d.newStates} new states, ${d.pending.length} pending${fixedPoint ? ' (fixed point)' : ''}`);
    if (fixedPoint) break;
  }

  // Gaps: the round cap without a fixed point, and every frontier URL nothing explains.
  const gaps = [...sweepFailures];
  if (!fixedPoint) {
    const last = rows[rows.length - 1];
    gaps.push({
      item: CAP_ITEM,
      reason: `max-rounds ${maxRounds} reached before a fixed point (last round added ${last?.newPages ?? 0} pages and ${last?.newStates ?? 0} states)`,
      sub: SUB,
    });
  }
  for (const u of lastPending)
    gaps.push({
      item: u,
      reason: fixedPoint
        ? 'still in the frontier at the discover fixed point: crawl left it queued'
        : `not crawled: discover max-rounds ${maxRounds} cap reached`,
      sub: SUB,
    });

  const all = readJsonl(paths.rounds);
  const summary = {
    tool: 'site-audit discover',
    sub: SUB,
    url: opts.url,
    out: paths.out,
    startedAt,
    updatedAt: new Date().toISOString(),
    maxRounds,
    roundsRun: rows.length,
    rounds: all.length,
    fixedPoint,
    pages: rows.length ? rows[rows.length - 1].pages : 0,
    frontier: rows.length ? rows[rows.length - 1].frontier : 0,
    states: rows.length ? rows[rows.length - 1].states : 0,
    gaps,
  };
  writeJsonAtomic(discoverFile, summary);
  updateJson(paths.run, {}, (r) => {
    r.updatedAt = summary.updatedAt;
    r.discover = { rounds: summary.rounds, fixedPoint, pages: summary.pages, states: summary.states, at: summary.updatedAt };
  });
  return summary;
}

export async function main(argv) {
  const opts = parseCli(argv, {
    requireUrl: true,
    options: {
      'max-rounds': { type: 'string' },
      'crawl-depth': { type: 'string' },
      'ignore-robots': { type: 'boolean' },
      'no-external': { type: 'boolean' },
      width: { type: 'string' },
      scheme: { type: 'string' },
      'max-controls': { type: 'string' },
      'max-states': { type: 'string' },
      'state-depth': { type: 'string' },
      crops: { type: 'string' },
    },
  });
  const maxRounds = intFlag(opts.maxRounds, DEFAULT_MAX_ROUNDS, '--max-rounds', 1);
  // Values are validated here so a typo fails before any browser starts; the modules validate them again.
  if (opts.crawlDepth !== undefined) intFlag(opts.crawlDepth, 0, '--crawl-depth');
  if (opts.width !== undefined) intFlag(opts.width, 0, '--width', 200);
  if (opts.scheme !== undefined && opts.scheme !== 'light' && opts.scheme !== 'dark')
    throw new UsageError(`--scheme must be light or dark: ${opts.scheme}`);
  for (const [k, flag] of [['maxControls', '--max-controls'], ['maxStates', '--max-states'], ['stateDepth', '--state-depth']])
    if (opts[k] !== undefined) intFlag(opts[k], 0, flag);
  if (opts.crops !== undefined && !['all', 'default', 'none'].includes(opts.crops))
    throw new UsageError(`--crops must be all, default or none: ${opts.crops}`);

  const paths = prepareOut(opts.out);
  const common = ['--url', opts.url, '--out', paths.out, '--rate', String(opts.rate), '--max-pages', String(opts.maxPages)];
  if (opts.stubWrites) common.push('--stub-writes');
  if (opts.allowThirdParty) common.push('--allow-third-party');
  const crawlArgs = [...common];
  if (opts.crawlDepth !== undefined) crawlArgs.push('--max-depth', opts.crawlDepth);
  if (opts.ignoreRobots) crawlArgs.push('--ignore-robots');
  if (opts.noExternal) crawlArgs.push('--no-external');
  const sweepArgs = [...common];
  if (opts.width !== undefined) sweepArgs.push('--width', opts.width);
  if (opts.scheme !== undefined) sweepArgs.push('--scheme', opts.scheme);
  if (opts.maxControls !== undefined) sweepArgs.push('--max-controls', opts.maxControls);
  if (opts.maxStates !== undefined) sweepArgs.push('--max-states', opts.maxStates);
  if (opts.stateDepth !== undefined) sweepArgs.push('--max-depth', opts.stateDepth);
  if (opts.crops !== undefined) sweepArgs.push('--crops', opts.crops);

  const summary = await discoverLoop({ opts, paths, crawlArgs, sweepArgs, maxRounds });
  process.stdout.write(`${JSON.stringify(summary, null, 2)}\n`);
  return 0;
}

runCli(import.meta.url, main, USAGE);
