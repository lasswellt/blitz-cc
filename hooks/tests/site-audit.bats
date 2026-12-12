#!/usr/bin/env bats
# Foundation tests for scripts/site-audit.sh and scripts/site-audit/lib.mjs: dispatcher exit contract, doctor
# against the fixture site, the write blocker (abort and --stub-writes), the tracked --out guard and pure helpers.
load '_helpers'
load '_site_audit'

setup_file() {
  command -v node >/dev/null || skip "node not installed"
  command -v jq >/dev/null || skip "jq not installed"
}

setup() {
  command -v node >/dev/null || skip "node not installed"
  command -v jq >/dev/null || skip "jq not installed"
}

teardown() { stop_site; }

# blocker_probe <url> [stub]: loads <url> in a guarded context, prints {events, fetch, xhr} as JSON.
blocker_probe() {
  local script="$BATS_TEST_TMPDIR/blocker.mjs"
  cat > "$script" <<JS
import * as lib from '$SA_LIB';
const [url, stub] = process.argv.slice(2);
const browser = await lib.launchBrowser();
try {
  const { context, events } = await lib.newContext(browser, { width: 1440, scheme: 'light', stubWrites: stub === 'stub', origin: url, quiet: true });
  const page = await context.newPage();
  await lib.gotoWithRetry(page, url);
  await page.waitForFunction(() => !['pending'].includes(document.getElementById('fetch-status').textContent) && document.getElementById('xhr-status').textContent !== 'pending', null, { timeout: 10000 });
  await page.waitForTimeout(300);
  const fetchStatus = await page.textContent('#fetch-status');
  const xhrStatus = await page.textContent('#xhr-status');
  const kit = await page.evaluate(() => typeof window.__siteAudit?.color?.textContrast === 'function' && typeof window.__siteAudit.cssPath === 'function');
  process.stdout.write(JSON.stringify({ events, fetch: fetchStatus, xhr: xhrStatus, kit }) + '\n');
} finally {
  await browser.close();
}
JS
  node "$script" "$@" </dev/null
}

@test "dispatcher: no subcommand prints usage and exits 2" {
  run_sa
  [ "$status" -eq 2 ]
  [[ "$output" == *"Usage:"* ]]
}

@test "dispatcher: unknown subcommand exits 2" {
  run_sa frobnicate
  [ "$status" -eq 2 ]
  [[ "$output" == *"unknown subcommand"* ]]
}

@test "dispatcher: help exits 0 and documents the exit contract" {
  run_sa help
  [ "$status" -eq 0 ]
  [[ "$output" == *"4 gate failed"* ]]
}

@test "dispatcher: unknown flag is a usage error (exit 2)" {
  run_sa doctor --no-such-flag
  [ "$status" -eq 2 ]
}

@test "dispatcher: invalid --url and --rate are usage errors" {
  run_sa doctor --url ftp://example.invalid/
  [ "$status" -eq 2 ]
  run_sa doctor --url http://127.0.0.1:9/ --rate -1
  [ "$status" -eq 2 ]
}

@test "doctor: JSON report and state/run.json against the fixture" {
  sa_require_browser
  start_site
  run_sa doctor --url "$SITE_URL/" --out "$SA_OUT"
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.ready == true and .tools.playwright.ok == true and .tools.chromium.ok == true' >/dev/null
  echo "$output" | jq -e '.target.status == 200' >/dev/null
  echo "$output" | jq -e --arg s "$SITE_URL/sitemap.xml" '.robots.status == 200 and (.robots.sitemaps | index($s) != null)' >/dev/null
  echo "$output" | jq -e '.tools.axe | has("ok")' >/dev/null
  echo "$output" | jq -e '.tools.lighthouse | has("ok")' >/dev/null
  [ -f "$SA_OUT/state/run.json" ]
  jq -e --arg u "$SITE_URL/" '.url == $u and .blockedWriteCount == 0 and (.blockedWrites | length) == 0' "$SA_OUT/state/run.json" >/dev/null
  [ "$(sa_writes)" -eq 0 ]
}

@test "websocketRoutingGap: null with routeWebSocket, a not_testable_here gap without it" {
  run node --input-type=module -e "
    const lib = await import('$SA_LIB');
    const cov = await import('$SA_REPO/scripts/site-audit/coverage.mjs');
    const gap = lib.websocketRoutingGap({}, '1.40.0');
    console.log(JSON.stringify({
      present: lib.websocketRoutingGap({ routeWebSocket() {} }, '1.63.0'),
      gap, bucket: cov.gapBucket(gap), none: lib.websocketRoutingGap(null).item,
    }));
  " </dev/null
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.present == null and .gap.item == "websocket blocking" and (.gap.reason | test("1\\.40\\.0")) and .bucket == "not_testable_here" and .none == "websocket blocking"' >/dev/null
}

@test "doctor: current Playwright routes WebSockets and records no websocket gap" {
  sa_require_browser
  start_site
  run_sa doctor --url "$SITE_URL/" --out "$SA_OUT"
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.tools.websocketRouting.ok == true and .gaps == []' >/dev/null
  jq -e '.gaps == [] and .tools.websocketRouting.ok == true' "$SA_OUT/state/run.json" >/dev/null
}

@test "doctor: a Playwright without routeWebSocket records the websocket blocking gap" {
  sa_require_browser
  start_site
  local real proj="$BATS_TEST_TMPDIR/oldpw"
  real="$(node --input-type=module -e "const l = await import('$SA_LIB'); console.log(l.loadPlaywright().path)" </dev/null)"
  mkdir -p "$proj/node_modules/playwright"
  printf '{"name":"playwright","version":"1.40.0","main":"index.js"}\n' > "$proj/node_modules/playwright/package.json"
  cat > "$proj/node_modules/playwright/index.js" <<JS
// A Playwright stand-in older than 1.48: the real browser, with BrowserContext.routeWebSocket hidden.
const real = require('$real');
const bind = (t, v) => (typeof v === 'function' ? v.bind(t) : v);
const ctx = (c) => new Proxy(c, { get: (t, k) => (k === 'routeWebSocket' ? undefined : bind(t, Reflect.get(t, k))) });
const browser = (b) => new Proxy(b, {
  get: (t, k) => (k === 'newContext' ? async (...a) => ctx(await t.newContext(...a)) : bind(t, Reflect.get(t, k))),
});
module.exports = { ...real, chromium: { launch: async (o) => browser(await real.chromium.launch(o)) } };
JS
  local out="$BATS_TEST_TMPDIR/old-out"
  run bash -c 'cd "$1" && bash "$2" doctor --url "$3/" --out "$4" </dev/null 2>/dev/null' _ "$proj" "$SA_SCRIPT" "$SITE_URL" "$out"
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.tools.playwright.version == "1.40.0" and .tools.playwright.source == "project"' >/dev/null
  echo "$output" | jq -e '.tools.websocketRouting.ok == false and ([.gaps[].item] == ["websocket blocking"])' >/dev/null
  jq -e '[.gaps[] | select(.item == "websocket blocking") | .reason | test("1\\.40\\.0.*routeWebSocket")] == [true]' "$out/state/run.json" >/dev/null
  # A doctor --resume re-run replaces the gap instead of stacking a second copy.
  run bash -c 'cd "$1" && bash "$2" doctor --url "$3/" --out "$4" --resume </dev/null 2>/dev/null' _ "$proj" "$SA_SCRIPT" "$SITE_URL" "$out"
  [ "$status" -eq 0 ]
  jq -e '[.gaps[] | select(.item == "websocket blocking")] | length == 1' "$out/state/run.json" >/dev/null
  # coverage reads run.json gaps and files this one under not_testable_here.
  run_sa coverage --out "$out"
  [ "$status" -eq 0 ]
  jq -e '[.coverage_boundary.not_testable_here[].item] | index("websocket blocking") != null' "$out/coverage-matrix.json" >/dev/null
}

@test "doctor: unreachable target exits 4" {
  sa_require_browser
  start_site
  run_sa doctor --url "$SITE_URL/500" --out "$SA_OUT"
  [ "$status" -eq 4 ]
  echo "$output" | jq -e '.target.status == 500 and .ready == false' >/dev/null
}

@test "doctor: --out holding tracked files is refused (exit 2)" {
  run_sa doctor --url http://127.0.0.1:9/ --out "$SA_REPO/hooks/tests/fixtures"
  [ "$status" -eq 2 ]
  [[ "$output" == *"tracked by git"* ]]
}

@test "doctor: --out at the work-tree root is refused (exit 2)" {
  run_sa doctor --url http://127.0.0.1:9/ --out "$SA_REPO"
  [ "$status" -eq 2 ]
}

@test "lib: gitignored and outside-repo --out paths are accepted" {
  run node --input-type=module -e "
    import { assertOutNotTracked } from '$SA_LIB';
    const a = assertOutNotTracked('$SA_REPO/docs/audits/website/example.test');
    const b = assertOutNotTracked('$BATS_TEST_TMPDIR/elsewhere/out');
    console.log(JSON.stringify({ a, b }));
  " </dev/null
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.a.inRepo == true and .a.ignored == true and .b.inRepo == false' >/dev/null
}

@test "write blocker: page writes are aborted, logged as BLOCKED_WRITE, and never reach the server" {
  sa_require_browser
  start_site
  run blocker_probe "$SITE_URL/write-blocker/"
  [ "$status" -eq 0 ]
  json=$(printf '%s\n' "$output" | tail -n 1)
  echo "$json" | jq -e '.events.blockedWrites | map(.method) | (index("POST") != null and index("PUT") != null)' >/dev/null
  # The blocker is an allowlist: methods outside GET, HEAD and OPTIONS are writes too.
  echo "$json" | jq -e '.events.blockedWrites | map(.method) | (index("PURGE") != null and index("MKCOL") != null and index("BEACON") != null)' >/dev/null
  echo "$json" | jq -e '.events.blockedWrites | all(.action == "aborted" and (.page | test("/write-blocker")))' >/dev/null
  echo "$json" | jq -e '.fetch == "failed" and .xhr == "failed" and .kit == true' >/dev/null
  [ "$(sa_writes)" -eq 0 ]
}

@test "write blocker: --stub-writes answers 204 to the page and still sends nothing" {
  sa_require_browser
  start_site
  run blocker_probe "$SITE_URL/write-blocker/" stub
  [ "$status" -eq 0 ]
  json=$(printf '%s\n' "$output" | tail -n 1)
  echo "$json" | jq -e '.fetch == "status=204" and .xhr == "status=204"' >/dev/null
  echo "$json" | jq -e '.events.blockedWrites | length >= 2 and all(.action == "stubbed")' >/dev/null
  [ "$(sa_writes)" -eq 0 ]
}

@test "write blocker: the fixture server does log a write sent outside the blocker" {
  start_site
  curl -s -o /dev/null -X POST --data 'x=1' "$SITE_URL/api/direct" </dev/null
  [ "$(sa_writes)" -eq 1 ]
  grep -q '^POST /api/direct ' "$SITE_AUDIT_WRITE_LOG"
}

@test "lib: URL normalisation strips hash, tracking params and trailing slash; lowercases host" {
  run node --input-type=module -e "
    import { normalizeUrl as n } from '$SA_LIB';
    const cases = [
      ['HTTPS://Example.COM/Path/?utm_source=x&b=2&a=1#frag', 'https://example.com/Path?a=1&b=2'],
      ['http://example.com/', 'http://example.com/'],
      ['http://example.com', 'http://example.com/'],
      ['http://example.com:80/a//', 'http://example.com/a'],
      ['https://example.com/p?gclid=1&fbclid=2&ref=3&utm_medium=4', 'https://example.com/p'],
      ['https://user:pw@example.com/x', 'https://example.com/x'],
      ['mailto:a@example.com', null],
      ['javascript:void(0)', null],
      ['not a url', null],
    ];
    let bad = 0;
    for (const [i, want] of cases) { const got = n(i); if (got !== want) { bad++; console.error(i, '=>', got, 'want', want); } }
    if (n('/docs/?utm_campaign=z#top', 'https://Example.com/base/') !== 'https://example.com/docs') { bad++; console.error('relative'); }
    process.exit(bad ? 1 : 0);
  " </dev/null
  [ "$status" -eq 0 ]
}

@test "lib: URL and click guards" {
  run node --input-type=module -e "
    import { urlVerdict as v, clickVerdict as c } from '$SA_LIB';
    const o = { origin: 'https://example.com' };
    const want = [
      [v('mailto:x@example.com', o).reason, 'mailto'],
      [v('tel:+1555', o).reason, 'tel'],
      [v('https://other.example/', o).reason, 'off-site'],
      [v('https://example.com/files/report.PDF', o).reason, 'file-extension:pdf'],
      [v('https://example.com/account/logout', o).reason, 'skip-pattern'],
      [v('https://example.com/items/42/delete', o).reason, 'deny-pattern'],
      [v('https://example.com/checkout/submit', o).reason, 'deny-pattern'],
      [v('https://example.com/pricing/', o).visit, true],
      [c('').reason, 'unnamed'],
      [c('Unpublish post').reason, 'destructive:publish'],
      [c('Sign out').press, false],
      [c('Subscribe to newsletter').press, false],
      [c('Learn more').press, true],
    ];
    let bad = 0;
    want.forEach(([got, exp], i) => { if (got !== exp) { bad++; console.error(i, got, exp); } });
    process.exit(bad ? 1 : 0);
  " </dev/null
  [ "$status" -eq 0 ]
}

@test "lib: finding id matches the findings.sh F-xxxxxxxx shape and ignores volatile detail" {
  run node --input-type=module -e "
    import { findingId, normalizeDetail } from '$SA_LIB';
    import { createHash } from 'node:crypto';
    const a = findingId('CONTRAST_TEXT', 'https://example.com/p/', 'ratio 2.1 at #card-123 (?x=1)');
    const b = findingId('CONTRAST_TEXT', 'https://example.com/p#x', 'ratio 3.7 at #card-999 (?y=2)');
    const exp = 'F-' + createHash('sha256').update('CONTRAST_TEXT\0https://example.com/p\0' + normalizeDetail('ratio 2.1 at #card-123 (?x=1)')).digest('hex').slice(0, 8);
    const ok = /^F-[0-9a-f]{8}$/.test(a) && a === b && a === exp
      && normalizeDetail('id 3f2504e0-4f89-11d3-9a0c-0305e82c3301 n=42') === 'id <uuid> n=<n>'
      && findingId('X', 'https://example.com/', 'a') !== findingId('Y', 'https://example.com/', 'a');
    process.exit(ok ? 0 : 1);
  " </dev/null
  [ "$status" -eq 0 ]
}

@test "lib: colour maths (WCAG ratio, large text, premultiplied gradient average, compositing)" {
  run node --input-type=module -e "
    import { color as c } from '$SA_LIB';
    const near = (a, b, e = 0.01) => Math.abs(a - b) <= e;
    const checks = [
      near(c.contrastRatio([0,0,0,1], [255,255,255,1]), 21),
      near(c.contrastRatio([119,119,119,1], [255,255,255,1]), 4.48),
      c.isLargeText('24px', '400') && c.isLargeText('18.67px', '700') && !c.isLargeText('18.67px', '400'),
      c.thresholdFor('text', false) === 4.5 && c.thresholdFor('text', true) === 3 && c.thresholdFor('nontext', false) === 3,
      JSON.stringify(c.gradientAverage('linear-gradient(rgb(255, 0, 0), rgba(0, 0, 255, 0))').map(Math.round)) === '[255,0,0,1]',
      c.gradientAverage('none') === null,
      JSON.stringify(c.over([0,0,0,0.5], [255,255,255,1]).map(Math.round)) === '[128,128,128,1]',
      JSON.stringify(c.parseColor('#fff')) === '[255,255,255,1]' && c.parseColor('rgba(0, 0, 0, 0.25)')[3] === 0.25,
    ];
    const bad = checks.findIndex((x) => !x);
    if (bad >= 0) console.error('check', bad);
    process.exit(bad >= 0 ? 1 : 0);
  " </dev/null
  [ "$status" -eq 0 ]
}

@test "lib: in-page colour kit composites group opacity and gradients over white" {
  sa_require_browser
  start_site
  run node --input-type=module -e "
    import * as lib from '$SA_LIB';
    const browser = await lib.launchBrowser();
    try {
      const { context } = await lib.newContext(browser, { origin: '$SITE_URL', quiet: true });
      const page = await context.newPage();
      await page.setContent('<div id=a style=\"opacity:.5;background:#000\"><p id=t style=\"color:#fff\">x</p></div><div style=\"background:linear-gradient(#000,#000)\"><span id=g style=\"color:oklch(1 0 0)\">y</span></div><ul><li>a</li><li><b id=deep>b</b></li></ul>');
      const r = await page.evaluate(() => {
        const k = window.__siteAudit;
        return { t: k.color.textContrast(document.getElementById('t')), g: k.color.textContrast(document.getElementById('g')), path: k.cssPath(document.getElementById('deep').firstChild.parentElement), anon: k.cssPath(document.querySelector('li')) };
      });
      const ok = r.t.bg.join() === '128,128,128' && r.t.fg.join() === '255,255,255' && r.g.ratio === 21 && r.path === '#deep' && r.anon === 'body > ul > li:nth-of-type(1)';
      if (!ok) console.error(JSON.stringify(r));
      process.exit(ok ? 0 : 1);
    } finally { await browser.close(); }
  " </dev/null
  [ "$status" -eq 0 ]
}

@test "lib: settle and fullPageShot capture the whole page with an IHDR height check" {
  sa_require_browser
  start_site
  run node --input-type=module -e "
    import * as lib from '$SA_LIB';
    const browser = await lib.launchBrowser();
    try {
      const { context } = await lib.newContext(browser, { width: 390, origin: '$SITE_URL', quiet: true });
      const page = await context.newPage();
      await lib.gotoWithRetry(page, '$SITE_URL/');
      const s = await lib.settle(page, { stableMs: 3000 });
      const shot = await lib.fullPageShot(page, '$BATS_TEST_TMPDIR/home.png');
      const ok = s.ready && s.stable && shot.width === 390 && shot.height > 844 && shot.short === false && shot.code === null && lib.pngSize('$BATS_TEST_TMPDIR/home.png').height === shot.height;
      if (!ok) console.error(JSON.stringify({ s, shot }));
      process.exit(ok ? 0 : 1);
    } finally { await browser.close(); }
  " </dev/null
  [ "$status" -eq 0 ]
}

@test "registry: every entry has code, class, severity, description, fpBudget; codes unique" {
  run jq -e '
    (map(.code) | length) == (map(.code) | unique | length)
    and all(.[]; (.code | test("^[A-Z0-9_]+$"))
      and (.class | IN("dom","page","scheme","a11y","perf","seo","interaction"))
      and (.severity | IN("P0","P1","P2","P3"))
      and (.description | type == "string" and length > 10)
      and (.fpBudget | type == "number" and . >= 0 and . <= 1))
  ' "$SA_REPO/scripts/site-audit/registry.json"
  [ "$status" -eq 0 ]
}

@test "docs: Phase 2 writes the coverage matrix before the Phase 3 agents read it" {
  local skill="$SA_REPO/skills/site-audit/SKILL.md" p2 p3 cov
  p2="$(grep -n '^## Phase 2: Collect' "$skill" | cut -d: -f1)"
  p3="$(grep -n '^## Phase 3: Analyze' "$skill" | cut -d: -f1)"
  cov="$(grep -n 'SA coverage --out "\$OUT"` (no `--check`' "$skill" | head -1 | cut -d: -f1)"
  [ -n "$p2" ] && [ -n "$p3" ] && [ -n "$cov" ]
  [ "$cov" -gt "$p2" ] && [ "$cov" -lt "$p3" ]
  # The workflow prompts that read coverage-matrix.json depend on it.
  grep -q 'coverage-matrix.json' "$SA_REPO/workflows/site-audit.js"
}

@test "docs: the doctor skill grants the site-audit.sh doctor call its D-319 check runs" {
  grep -q 'site-audit.sh" doctor' "$SA_REPO/skills/doctor/references/main.md"
  grep '^allowed-tools:' "$SA_REPO/skills/doctor/SKILL.md" | grep -qF 'Bash(bash ${CLAUDE_PLUGIN_ROOT}/scripts/site-audit.sh *)'
  grep -q '^| D-319 |' "$SA_REPO/skills/doctor/references/main.md"
}

@test "docs: the default output directory is not claimed to be gitignored in the audited project" {
  ! grep -n 'docs/audits/website/<host>/` (gitignored)' "$SA_REPO/README.md"
  ! grep -n 'Use the gitignored default' "$SA_REPO/skills/site-audit/references/main.md"
  grep -q 'add `docs/audits/` to' "$SA_REPO/README.md"
}
