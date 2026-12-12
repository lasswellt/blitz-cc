/**
 * site-audit coverage: the coverage matrix and the completion gate.
 *
 * Reads the state the collectors wrote under --out and builds coverage-matrix.json and coverage-matrix.md. The
 * denominator comes from the inventory (state/pages.json: visited pages plus the frontier), never from what a later
 * collector happened to visit. For every inventory page it records why the page is or is not required, the capture
 * status of each required viewport x scheme cell, whether sweep reached it and how many controls it holds. For every
 * control in state/interactions.jsonl it records the outcome; for every finding in findings.jsonl, whether each
 * evidence path exists; for every gap in every state file, its reason and the coverage_boundary bucket it falls in.
 *
 * Violations (each is listed; --check exits 4 when there is at least one):
 *   inventory-missing          state/pages.json is absent, so there is no denominator
 *   lane-not-run               crawl, sweep or capture never ran and no `lane <name>` gap explains why
 *   page-not-visited           a frontier URL has no gap explaining why it was not crawled
 *   page-not-swept             a required page has no sweep record and no gap
 *   capture-missing            a required page x viewport x scheme cell has no shot and no gap
 *   capture-file-missing       a shot is recorded but its file is not on disk
 *   control-without-outcome    an interactions.jsonl row has no outcome from the contract vocabulary
 *   finding-without-evidence   a findings.jsonl row lists no evidence path
 *   finding-evidence-missing   a finding's evidence path does not exist
 *   gap-without-reason         a gap with an empty or missing reason (or item), in any state file
 *
 * Reads only local files: no browser, no network, so --rate has nothing to limit. --resume is accepted and has no
 * effect (the matrix is always recomputed from state). Prints a summary, the violations and a fenced
 * coverage_boundary JSON block on stdout.
 *
 * Exit: 0 ok (or no --check) · 2 usage or refused --out · 4 --check found violations.
 */
import fs from 'node:fs';
import path from 'node:path';
import {
  EXIT,
  SCHEMES,
  UsageError,
  VIEWPORT_WIDTHS,
  normalizeUrl,
  parseCli,
  prepareOut,
  readJson,
  readJsonl,
  runCli,
  statePaths,
  writeFileAtomic,
  writeJsonAtomic,
} from './lib.mjs';
import { parseSchemes, parseViewports } from './capture.mjs';
import { OUTCOME_RE } from './sweep.mjs';

export const USAGE = `Usage: site-audit.sh coverage [--out <dir> | --url <url>] [--check] [--viewports 1920,1440,768,390,375]
                        [--schemes light,dark]
  Builds coverage-matrix.json and coverage-matrix.md from state/ (pages.json is the denominator).
  --check         exit 4 and list every violation: a control without an outcome, a required capture missing,
                  a finding evidence path missing, a gap without a reason, an inventory page left uncovered
  --viewports     required widths (default: those screenshots/index.json was captured with, else all five)
  --schemes       required schemes (default: those of screenshots/index.json, else light,dark)
  Prints a fenced coverage_boundary JSON block on stdout.`;

const OPTIONS = {
  check: { type: 'boolean' },
  viewports: { type: 'string' },
  schemes: { type: 'string' },
};

/** Collector lanes and the state file each one leaves behind. Required lanes fail the gate when missing. */
export const LANES = Object.freeze([
  { lane: 'crawl', files: ['state/pages.json'], required: true },
  { lane: 'sweep', files: ['state/interactions.jsonl'], required: true },
  { lane: 'capture', files: ['screenshots/index.json'], required: true },
  { lane: 'probe', files: ['state/probe.json', 'state/probes.jsonl'], required: false },
  { lane: 'fingerprint', files: ['state/fingerprints.json'], required: false },
  { lane: 'vitals', files: ['state/vitals.json'], required: false },
  { lane: 'seo', files: ['state/seo.json'], required: false },
  { lane: 'sheet', files: ['state/sheets.json'], required: false },
  { lane: 'regression', files: ['regression/site.spec.ts'], required: false },
]);

/** Gap reasons that mean a page cap cut the page. */
const CAP_RE = /\bcap(?:ped)?\b|max-pages/i;
/** Gap reasons that mean the check cannot run in this environment. */
const NOT_TESTABLE_RE =
  /not installed|unavailable|not available|not supported|not testable|cannot be tested|cross-origin|unreadable|requires (?:a )?(?:login|sign-in|account|auth)/i;
/** Capture gap items: `<url>`, `<url> <scheme>`, `<url> @<width>` or `<url> @<width> <scheme>`. */
const CAPTURE_ITEM_RE = /^(\S+?)(?: @(\d+))?(?: (light|dark))?$/;

const MD_CELL = { captured: 'ok', short: 'short', gap: 'gap', missing: 'MISSING', 'file-missing': 'NO FILE' };

/**
 * Whether a value is a non-empty string after trimming.
 * @param {unknown} v - Value.
 * @returns {boolean} True for a usable string.
 */
const filled = (v) => typeof v === 'string' && v.trim().length > 0;

/**
 * Normalise a URL for matching, falling back to the raw string.
 * @param {unknown} u - URL.
 * @returns {string} Key.
 */
const urlKey = (u) => normalizeUrl(String(u ?? '')) ?? String(u ?? '');

/**
 * Resolve an evidence or shot path against the output root (absolute paths stay as they are).
 * @param {string} out - Output root.
 * @param {string} p - Path.
 * @returns {string} Absolute path.
 */
const resolveIn = (out, p) => (path.isAbsolute(p) ? p : path.join(out, p));

/**
 * Read a JSON state file, turning a parse error into a recorded problem instead of a crash.
 * @param {string} file - Absolute path.
 * @param {string[]} problems - Collector of unreadable-file messages.
 * @returns {any} Parsed value or null.
 */
function readState(file, problems) {
  try {
    return readJson(file, null);
  } catch (error) {
    problems.push(error.message);
    return null;
  }
}

/**
 * Read a JSONL state file like readState.
 * @param {string} file - Absolute path.
 * @param {string[]} problems - Collector of unreadable-file messages.
 * @returns {any[]} Rows.
 */
function readStateRows(file, problems) {
  try {
    return readJsonl(file);
  } catch (error) {
    problems.push(error.message);
    return [];
  }
}

/**
 * Every gap in the output: the top-level `gaps` array of each state/*.json file and of screenshots/index.json.
 * @param {string} out - Output root.
 * @param {string[]} problems - Collector of unreadable-file messages.
 * @returns {{source: string, gap: any}[]} Gaps with the relative path of the file that holds them.
 */
export function collectGaps(out, problems = []) {
  const files = [];
  const stateDir = path.join(out, 'state');
  if (fs.existsSync(stateDir))
    for (const name of fs.readdirSync(stateDir).sort()) if (name.endsWith('.json') && !name.startsWith('.')) files.push(`state/${name}`);
  if (fs.existsSync(path.join(out, 'screenshots', 'index.json'))) files.push('screenshots/index.json');
  const gaps = [];
  for (const rel of files) {
    if (rel === 'state/coverage.json') continue;
    const doc = readState(path.join(out, rel), problems);
    if (!doc || !Array.isArray(doc.gaps)) continue;
    for (const gap of doc.gaps) gaps.push({ source: rel, gap });
  }
  return gaps;
}

/**
 * Coverage_boundary bucket of a gap.
 * @param {{item?: unknown, reason?: unknown, sub?: unknown}} gap - Gap.
 * @returns {'pages_capped'|'not_testable_here'|'controls_skipped'|'checks_skipped'} Bucket.
 */
export function gapBucket(gap) {
  const reason = String(gap?.reason ?? '');
  if (CAP_RE.test(reason) && normalizeUrl(String(gap?.item ?? ''))) return 'pages_capped';
  if (NOT_TESTABLE_RE.test(reason)) return 'not_testable_here';
  if (gap?.sub === 'sweep' && /^skipped:/.test(reason)) return 'controls_skipped';
  return 'checks_skipped';
}

/**
 * Parse a capture gap item into the cells it covers.
 * @param {unknown} item - Gap item.
 * @returns {{url: string, width: number|null, scheme: string|null}|null} Cell pattern (null fields match any).
 */
export function parseCaptureItem(item) {
  const m = CAPTURE_ITEM_RE.exec(String(item ?? '').trim());
  if (!m) return null;
  const url = normalizeUrl(m[1]);
  if (!url) return null;
  return { url, width: m[2] ? Number(m[2]) : null, scheme: m[3] ?? null };
}

/**
 * Whether a page row is required (captured and swept), with the reason when it is not.
 * @param {object} row - pages.json row.
 * @param {string|null} origin - Audit origin.
 * @returns {{required: boolean, reason: string|null}} Verdict.
 */
export function pageRequirement(row, origin) {
  const url = urlKey(row.url);
  let u = null;
  try {
    u = new URL(url);
  } catch {
    return { required: false, reason: 'not an http(s) URL' };
  }
  if (origin && u.origin !== origin) return { required: false, reason: 'off-origin row' };
  const target = row.redirectedTo ? urlKey(row.redirectedTo) : null;
  if (target && target !== url) return { required: false, reason: `redirects to ${target}` };
  const status = Number(row.status);
  if (row.status === null || row.status === undefined || !Number.isFinite(status))
    return { required: false, reason: `not loaded${row.error ? `: ${row.error}` : ''}` };
  if (status >= 400) return { required: false, reason: `HTTP ${status}` };
  if (filled(row.contentType) && !/html/i.test(row.contentType)) return { required: false, reason: `not HTML (${row.contentType})` };
  return { required: true, reason: null };
}

/**
 * Evidence paths of a finding: strings or {path} entries.
 * @param {unknown} evidence - findings.jsonl evidence field.
 * @returns {string[]} Paths.
 */
function evidencePaths(evidence) {
  const list = Array.isArray(evidence) ? evidence : evidence ? [evidence] : [];
  const paths = [];
  for (const e of list) {
    if (typeof e === 'string' && e.trim()) paths.push(e.trim());
    else if (e && typeof e === 'object' && filled(e.path)) paths.push(e.path.trim());
  }
  return paths;
}

/**
 * Build the coverage matrix from the state under `out`.
 * @param {string} out - Output root.
 * @param {{url?: string|null, origin?: string|null, viewports?: number[]|null, schemes?: string[]|null}} [opts] - Overrides.
 * @returns {object} Matrix (see CONTRACT.md § coverage).
 */
export function buildCoverage(out, opts = {}) {
  const root = path.resolve(out);
  const p = statePaths(root);
  const problems = [];
  const violations = [];
  const violate = (kind, item, detail) => violations.push({ kind, item: String(item), detail: String(detail ?? '') });

  const run = readState(p.run, problems) ?? {};
  const pagesDoc = readState(p.pages, problems);
  const index = readState(p.screenshotsIndex, problems);
  const interactionRows = fs.existsSync(p.interactions) ? readStateRows(p.interactions, problems) : null;
  const findingsFile = path.join(root, 'findings.jsonl');
  const findingRows = fs.existsSync(findingsFile) ? readStateRows(findingsFile, problems) : null;
  const rounds = readStateRows(p.rounds, problems);
  const allGaps = collectGaps(root, problems);

  const url = opts.url ?? run.url ?? index?.url ?? null;
  let origin = opts.origin ?? null;
  if (!origin)
    for (const cand of [url, run.origin, index?.origin, pagesDoc?.pages?.[0]?.url]) {
      const n = cand ? normalizeUrl(String(cand)) : null;
      if (n) {
        origin = new URL(n).origin;
        break;
      }
    }

  const viewports = opts.viewports ?? (Array.isArray(index?.viewports) && index.viewports.length ? index.viewports.map(Number) : [...VIEWPORT_WIDTHS]);
  const schemes = opts.schemes ?? (Array.isArray(index?.schemes) && index.schemes.length ? [...index.schemes] : [...SCHEMES]);

  // Lanes.
  const laneGap = (lane) => allGaps.find(({ gap }) => String(gap?.item ?? '').trim() === `lane ${lane}` && filled(gap?.reason));
  const lanes = LANES.map(({ lane, files, required }) => {
    let ran = files.some((f) => fs.existsSync(path.join(root, f)));
    // crawl always writes an empty `swept` list, so only a non-empty list or sweep's run.json block shows it ran.
    if (lane === 'sweep' && !ran && ((Array.isArray(pagesDoc?.swept) && pagesDoc.swept.length > 0) || (run.sweep && typeof run.sweep === 'object')))
      ran = true;
    const g = ran ? null : laneGap(lane);
    const reason = ran ? null : g ? String(g.gap.reason) : `${files.join(' or ')} not found`;
    return { lane, ran, required, reason, excused: Boolean(g) };
  });
  for (const l of lanes) {
    if (l.ran || !l.required || l.excused) continue;
    if (l.lane === 'crawl') violate('inventory-missing', 'state/pages.json', 'no inventory: run site-audit.sh crawl (or discover) first');
    else violate('lane-not-run', l.lane, `${l.reason}; run site-audit.sh ${l.lane}, or record a gap {item: "lane ${l.lane}", reason}`);
  }
  const laneRan = (name) => lanes.find((l) => l.lane === name).ran;

  // Gaps: validity and buckets.
  const gaps = allGaps.map(({ source, gap }) => {
    const item = gap && typeof gap === 'object' ? gap.item : undefined;
    const reason = gap && typeof gap === 'object' ? gap.reason : undefined;
    const itemOk = filled(String(item ?? ''));
    const reasonOk = filled(reason);
    if (!reasonOk || !itemOk)
      violate('gap-without-reason', `${source}: ${itemOk ? item : '(no item)'}`, reasonOk ? 'gap has no item' : 'gap has no reason');
    return {
      source,
      item: itemOk ? String(item) : null,
      reason: reasonOk ? String(reason) : null,
      sub: gap?.sub ?? null,
      page: gap?.page ?? null,
      bucket: gapBucket(gap),
    };
  });
  const validGaps = gaps.filter((g) => g.item && g.reason);
  const gapByUrl = new Map();
  for (const g of validGaps) {
    const k = normalizeUrl(g.item);
    if (k && !gapByUrl.has(k)) gapByUrl.set(k, g);
  }

  // Inventory: visited rows plus the frontier.
  const inventory = new Map();
  for (const row of Array.isArray(pagesDoc?.pages) ? pagesDoc.pages : []) {
    if (!row || !row.url) continue;
    const k = urlKey(row.url);
    if (!inventory.has(k)) inventory.set(k, { row, frontier: false });
  }
  for (const f of Array.isArray(pagesDoc?.frontier) ? pagesDoc.frontier : []) {
    const k = urlKey(f);
    if (k && !inventory.has(k)) inventory.set(k, { row: { url: k }, frontier: true });
  }

  // Captures.
  const shots = new Map();
  for (const s of Array.isArray(index?.shots) ? index.shots : []) {
    const width = Number(s.width ?? s.viewport);
    const k = `${urlKey(s.url)}|${width}|${s.scheme}`;
    shots.set(k, s);
  }
  const captureGaps = validGaps
    .filter((g) => g.source === 'screenshots/index.json' || g.source === 'state/gaps.json')
    .map((g) => ({ g, cell: parseCaptureItem(g.item) }))
    .filter((x) => x.cell);
  const captureGapFor = (u, w, s) =>
    captureGaps.find(({ cell }) => cell.url === u && (cell.width === null || cell.width === w) && (cell.scheme === null || cell.scheme === s))?.g ?? null;

  // Controls.
  const byId = new Map();
  let anon = 0;
  for (const r of interactionRows ?? []) {
    if (!r || typeof r !== 'object') continue;
    const id = filled(r.id) ? r.id : `row-${(anon += 1)}`;
    byId.set(id, { ...r, id });
  }
  const controls = [];
  const outcomeCounts = {};
  const controlsByPage = new Map();
  for (const r of byId.values()) {
    const outcome = typeof r.outcome === 'string' ? r.outcome.trim() : '';
    const ok = OUTCOME_RE.test(outcome);
    const status = !ok ? 'missing' : outcome.startsWith('skipped:') ? 'skipped' : 'ok';
    const page = urlKey(r.page);
    const label = `${r.id} ${r.selector ?? '(no selector)'}${filled(r.name) ? ` (${r.name})` : ''} on ${page}`;
    if (!ok) violate('control-without-outcome', label, outcome ? `outcome '${outcome}' is not in the contract vocabulary` : 'no outcome recorded');
    const key = ok ? outcome.replace(/^navigated:.*/, 'navigated').replace(/^skipped:.*/, 'skipped') : 'missing';
    outcomeCounts[key] = (outcomeCounts[key] ?? 0) + 1;
    controls.push({ id: r.id, page, selector: r.selector ?? null, name: r.name ?? null, kind: r.kind ?? null, outcome: outcome || null, status });
    const c = controlsByPage.get(page) ?? { total: 0, ok: 0, skipped: 0, missing: 0 };
    c.total += 1;
    c[status] += 1;
    controlsByPage.set(page, c);
  }
  const swept = new Set((Array.isArray(pagesDoc?.swept) ? pagesDoc.swept : []).map(urlKey));
  // A page is excused from sweep by a crawl or sweep gap on its URL (state/pages.json) or a skill gap (state/gaps.json).
  const sweepGapFor = (u) =>
    validGaps.find((g) => (g.source === 'state/pages.json' || g.source === 'state/gaps.json') && urlKey(g.item) === u) ?? null;

  // Pages.
  const pages = [];
  const capSummary = { required: 0, captured: 0, short: 0, gap: 0, missing: 0, 'file-missing': 0 };
  for (const [u, { row, frontier }] of inventory) {
    const entry = {
      url: u,
      status: frontier ? null : (row.status ?? null),
      title: row.title ?? null,
      depth: row.depth ?? null,
      inFrontier: frontier,
      required: false,
      excluded: null,
      swept: null,
      controls: controlsByPage.get(u) ?? { total: 0, ok: 0, skipped: 0, missing: 0 },
      captures: [],
    };
    if (frontier) {
      const g = gapByUrl.get(u);
      entry.excluded = g ? `not visited: ${g.reason}` : 'not visited';
      if (!g) violate('page-not-visited', u, 'in the frontier with no gap explaining why it was not crawled; run crawl again or record a gap');
      pages.push(entry);
      continue;
    }
    const req = pageRequirement(row, origin);
    entry.required = req.required;
    entry.excluded = req.reason;
    if (!req.required) {
      pages.push(entry);
      continue;
    }
    if (laneRan('sweep')) {
      const reached = swept.has(u) || controlsByPage.has(u);
      const g = reached ? null : sweepGapFor(u);
      entry.swept = reached ? true : g ? `gap: ${g.reason}` : false;
      if (!reached && !g) violate('page-not-swept', u, 'no sweep record and no gap; run sweep on it or record a gap');
    }
    for (const w of viewports)
      for (const s of schemes) {
        capSummary.required += 1;
        const shot = shots.get(`${u}|${w}|${s}`);
        const cell = { viewport: w, scheme: s, status: 'missing', file: null, reason: null };
        // The file decides the cell: a full-page error that fell back to a viewport shot still wrote a valid
        // (short) capture. An error counts as missing only when no file was written.
        const shotFile = shot && filled(shot.file ?? shot.path) ? shot.file ?? shot.path : null;
        const onDisk = shotFile ? fs.existsSync(resolveIn(root, shotFile)) : false;
        if (shotFile && (onDisk || !shot.error)) {
          cell.file = shotFile;
          if (!onDisk) {
            cell.status = 'file-missing';
            violate('capture-file-missing', `${u} @${w} ${s}`, `${cell.file} is recorded in screenshots/index.json but not on disk`);
          } else if (shot.short || shot.captureShort || shot.mode === 'viewport-fallback') {
            cell.status = 'short';
            if (shot.error) cell.reason = `viewport fallback: ${shot.error}`;
          } else cell.status = 'captured';
        } else {
          const g = captureGapFor(u, w, s);
          if (g) {
            cell.status = 'gap';
            cell.reason = g.reason;
          } else if (laneRan('capture')) {
            cell.reason = shot?.error ? `capture error: ${shot.error}` : null;
            violate('capture-missing', `${u} @${w} ${s}`, shot?.error ? `capture failed (${shot.error}) and no gap was recorded` : 'no shot and no gap');
          } else cell.reason = 'capture lane not run';
        }
        capSummary[cell.status] += 1;
        entry.captures.push(cell);
      }
    pages.push(entry);
  }

  // Findings.
  const findings = [];
  const findingSummary = { total: 0, withEvidence: 0, missingEvidence: 0 };
  for (const f of findingRows ?? []) {
    if (!f || typeof f !== 'object') continue;
    findingSummary.total += 1;
    const id = filled(f.id) ? f.id : `(finding ${findingSummary.total})`;
    const ev = evidencePaths(f.evidence).map((e) => ({ path: e, exists: fs.existsSync(resolveIn(root, e)) }));
    let ok = ev.length > 0;
    if (!ev.length) violate('finding-without-evidence', id, `${f.check ?? 'finding'}: no evidence path`);
    for (const e of ev)
      if (!e.exists) {
        ok = false;
        violate('finding-evidence-missing', id, `${e.path} does not exist`);
      }
    findingSummary[ok ? 'withEvidence' : 'missingEvidence'] += 1;
    findings.push({ id, check: f.check ?? null, severity: f.severity ?? null, confidence: f.confidence ?? null, evidence: ev, status: ok ? 'ok' : 'missing' });
  }

  // Boundary.
  const boundary = { checks_skipped: [], lanes_not_run: [], pages_capped: [], controls_skipped: [], not_testable_here: [] };
  const seen = new Set();
  const push = (bucket, item, reason) => {
    const k = `${bucket}\0${item}`;
    if (seen.has(k)) return;
    seen.add(k);
    boundary[bucket].push({ item, reason });
  };
  for (const l of lanes) if (!l.ran) push('lanes_not_run', l.lane, l.reason);
  for (const c of controls)
    if (c.status === 'skipped') push('controls_skipped', `${c.page} ${c.selector ?? '(no selector)'} (${c.name || 'unnamed'})`, c.outcome);
  for (const g of validGaps) {
    if (/^lane \S+$/.test(g.item)) continue;
    const item = g.bucket === 'controls_skipped' && g.page ? `${urlKey(g.page)} ${g.item}` : g.item;
    push(g.bucket, item, g.reason);
  }

  const last = rounds.length ? rounds[rounds.length - 1] : null;
  const fixedPoint = last ? Number(last.newPages ?? 0) === 0 && Number(last.newStates ?? 0) === 0 : null;
  const required = pages.filter((x) => x.required).length;
  return {
    tool: 'coverage',
    url,
    origin,
    out: root,
    generatedAt: new Date().toISOString(),
    viewports,
    schemes,
    problems,
    lanes,
    rounds: { count: rounds.length, fixedPoint },
    denominator: {
      source: pagesDoc ? 'state/pages.json' : null,
      pages: inventory.size,
      visited: pages.filter((x) => !x.inFrontier).length,
      frontier: pages.filter((x) => x.inFrontier).length,
      required,
      excluded: inventory.size - required,
      cells: capSummary.required,
      controls: controls.length,
      findings: findingRows ? findingSummary.total : null,
    },
    summary: {
      captures: capSummary,
      controls: { total: controls.length, ...Object.fromEntries(['ok', 'skipped', 'missing'].map((k) => [k, controls.filter((c) => c.status === k).length])), outcomes: outcomeCounts },
      findings: findingRows ? findingSummary : null,
      gaps: { total: gaps.length, withoutReason: gaps.filter((g) => !g.reason || !g.item).length },
    },
    pages,
    controls,
    findings,
    gaps,
    violations,
    coverage_boundary: boundary,
  };
}

/**
 * Escape a Markdown table cell.
 * @param {unknown} v - Value.
 * @returns {string} Cell text.
 */
const cell = (v) => String(v ?? '').replace(/\\/g, '\\\\').replace(/\|/g, '\\|').replace(/\r?\n/g, ' ');

/**
 * Render a Markdown table.
 * @param {string[]} head - Header.
 * @param {unknown[][]} rows - Rows.
 * @returns {string[]} Lines.
 */
function table(head, rows) {
  return [`| ${head.map(cell).join(' | ')} |`, `|${head.map(() => '---').join('|')}|`, ...rows.map((r) => `| ${r.map(cell).join(' | ')} |`)];
}

/**
 * The fenced coverage_boundary block printed on stdout and embedded in the Markdown.
 * @param {object} boundary - coverage_boundary object.
 * @returns {string} Fenced JSON.
 */
export function boundaryBlock(boundary) {
  return ['```json', JSON.stringify({ coverage_boundary: boundary }, null, 2), '```'].join('\n');
}

/**
 * Render coverage-matrix.md.
 * @param {object} m - Matrix from buildCoverage.
 * @returns {string} Markdown.
 */
export function renderMarkdown(m) {
  const L = [];
  const d = m.denominator;
  const s = m.summary;
  L.push(`# Coverage matrix${m.origin ? `: ${m.origin}` : ''}`, '');
  L.push(`Generated ${m.generatedAt} by \`site-audit.sh coverage\`. The denominator is the inventory in \`state/pages.json\` (visited pages plus the frontier), never the set some collector visited.`, '');
  L.push(`Gate: ${m.violations.length ? `**FAIL**, ${m.violations.length} violation(s)` : '**PASS**'} (\`site-audit.sh coverage --check\`).`, '');
  L.push('## Denominator', '');
  L.push(
    ...table(
      ['measure', 'count'],
      [
        ['inventory pages', d.pages],
        ['visited', d.visited],
        ['frontier (not visited)', d.frontier],
        ['required (captured and swept)', d.required],
        ['excluded, with reason', d.excluded],
        [`required cells (${m.viewports.join(', ')} x ${m.schemes.join(', ')})`, d.cells],
        ['controls', d.controls],
        ['findings', d.findings === null ? 'findings.jsonl not written yet' : d.findings],
        ['crawl and sweep rounds', `${m.rounds.count}${m.rounds.fixedPoint === null ? '' : m.rounds.fixedPoint ? ', fixed point reached' : ', last round still added pages or states'}`],
      ]
    ),
    ''
  );
  L.push('## Lanes', '');
  L.push(...table(['lane', 'ran', 'required by the gate', 'reason'], m.lanes.map((l) => [l.lane, l.ran ? 'yes' : 'no', l.required ? 'yes' : 'no', l.reason ?? ''])), '');
  L.push('## Captures (page x viewport x scheme)', '');
  const c = s.captures;
  L.push(`${c.captured} captured, ${c.short} short, ${c.gap} gap, ${c.missing} missing, ${c['file-missing']} with no file, out of ${c.required} required cells.`, '');
  const cols = m.viewports.flatMap((w) => m.schemes.map((sc) => `${w} ${sc}`));
  const req = m.pages.filter((x) => x.required);
  if (req.length)
    L.push(
      ...table(
        ['page', ...cols],
        req.map((x) => [x.url, ...x.captures.map((k) => MD_CELL[k.status] ?? k.status)])
      ),
      ''
    );
  const capGaps = req.flatMap((x) => x.captures.filter((k) => k.reason).map((k) => [x.url, `${k.viewport} ${k.scheme}`, k.status, k.reason]));
  if (capGaps.length) L.push('Cells with a reason:', '', ...table(['page', 'cell', 'status', 'reason'], capGaps), '');
  const excl = m.pages.filter((x) => !x.required);
  if (excl.length) L.push('### Excluded pages', '', ...table(['page', 'status', 'reason'], excl.map((x) => [x.url, x.status ?? '', x.excluded ?? ''])), '');
  L.push('## Controls', '');
  L.push(`${s.controls.total} controls: ${s.controls.ok} with an outcome, ${s.controls.skipped} skipped with a reason, ${s.controls.missing} without an outcome.`, '');
  const outcomes = Object.entries(s.controls.outcomes).sort((a, b) => b[1] - a[1]);
  if (outcomes.length) L.push(...table(['outcome', 'controls'], outcomes), '');
  if (req.length)
    L.push(
      ...table(
        ['page', 'swept', 'controls', 'with outcome', 'skipped', 'missing'],
        req.map((x) => [x.url, x.swept === null ? 'n/a' : x.swept === true ? 'yes' : x.swept === false ? 'NO' : x.swept, x.controls.total, x.controls.ok, x.controls.skipped, x.controls.missing])
      ),
      ''
    );
  L.push('## Findings evidence', '');
  if (!s.findings) L.push('`findings.jsonl` is not written yet (the skill writes it in the reconcile phase).', '');
  else {
    L.push(`${s.findings.total} findings: ${s.findings.withEvidence} with every evidence path present, ${s.findings.missingEvidence} with a missing path.`, '');
    if (m.findings.length)
      L.push(
        ...table(
          ['finding', 'check', 'evidence'],
          m.findings.map((f) => [f.id, f.check ?? '', f.evidence.length ? f.evidence.map((e) => `${e.path}${e.exists ? '' : ' (MISSING)'}`).join('; ') : 'none'])
        ),
        ''
      );
  }
  L.push('## Gaps', '');
  L.push(`${s.gaps.total} gaps, ${s.gaps.withoutReason} without a reason.`, '');
  if (m.gaps.length) L.push(...table(['source', 'item', 'reason', 'boundary'], m.gaps.map((g) => [g.source, g.item ?? '(none)', g.reason ?? '(NO REASON)', g.bucket])), '');
  if (m.problems.length) L.push('## Unreadable state', '', ...m.problems.map((p) => `- ${p}`), '');
  L.push('## Violations', '');
  if (!m.violations.length) L.push('None.', '');
  else L.push(...table(['kind', 'item', 'detail'], m.violations.map((v) => [v.kind, v.item, v.detail])), '');
  L.push('## coverage_boundary', '', boundaryBlock(m.coverage_boundary), '');
  return L.join('\n');
}

/**
 * Entry point.
 * @param {string[]} argv - Arguments after the subcommand.
 * @returns {Promise<number>} Exit code.
 */
export async function main(argv) {
  const opts = parseCli(argv, { options: OPTIONS });
  if (!opts.out) throw new UsageError('--out or --url is required');
  const viewports = opts.viewports === undefined ? null : parseViewports(opts.viewports);
  const schemes = opts.schemes === undefined ? null : parseSchemes(opts.schemes);
  const paths = prepareOut(opts.out);
  const m = buildCoverage(paths.out, { url: opts.url, origin: opts.origin, viewports, schemes });
  m.checked = Boolean(opts.check);
  writeJsonAtomic(path.join(paths.out, 'coverage-matrix.json'), m);
  writeFileAtomic(path.join(paths.out, 'coverage-matrix.md'), renderMarkdown(m));
  writeJsonAtomic(path.join(paths.state, 'coverage.json'), {
    tool: 'coverage',
    updatedAt: m.generatedAt,
    checked: m.checked,
    pass: m.violations.length === 0,
    denominator: m.denominator,
    summary: m.summary,
    violations: m.violations,
  });

  const c = m.summary.captures;
  const lines = [
    `coverage: ${m.denominator.pages} inventory pages (${m.denominator.required} required, ${m.denominator.excluded} excluded), ` +
      `${c.captured + c.short}/${c.required} cells captured (${c.gap} gap), ${m.summary.controls.total - m.summary.controls.missing}/${m.summary.controls.total} controls with an outcome, ` +
      `${m.summary.gaps.total} gaps`,
    `wrote ${path.join(paths.out, 'coverage-matrix.json')} and coverage-matrix.md`,
  ];
  for (const p of m.problems) lines.push(`UNREADABLE ${p}`);
  for (const v of m.violations) lines.push(`VIOLATION ${v.kind}: ${v.item}${v.detail ? ` (${v.detail})` : ''}`);
  lines.push(boundaryBlock(m.coverage_boundary));
  process.stdout.write(`${lines.join('\n')}\n`);
  if (opts.check && (m.violations.length || m.problems.length)) {
    process.stderr.write(`site-audit coverage: gate failed, ${m.violations.length} violation(s)${m.problems.length ? ` and ${m.problems.length} unreadable state file(s)` : ''}\n`);
    return EXIT.GATE;
  }
  return EXIT.OK;
}

runCli(import.meta.url, main, USAGE);
