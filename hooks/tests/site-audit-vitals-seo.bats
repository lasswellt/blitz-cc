#!/usr/bin/env bats
# Tests for scripts/site-audit/seo.mjs and scripts/site-audit/vitals.mjs against the fixture site.
#   /seo          planted: no meta description, two visible h1, two invalid JSON-LD blocks, a 404 link, a link
#                 whose HEAD answers 405 (GET fallback), an off-site link to a closed port, a mailto link.
#   /seo/clean    every search tag present and valid: the false-positive floor (zero rows).
#   /slow/shift   planted: a banner inserted after load (CLS > 0.1) and a 1600x1200 image rendered 160 px wide
#                 with no dimensions.
# The Lighthouse path runs against a stub node_modules/.bin/lighthouse that drives the guarded Chromium through its
# DevTools port, to prove the write blocker covers the tabs Lighthouse opens.
load '_helpers'
load '_site_audit'

setup() {
  command -v node >/dev/null || skip "node not installed"
  command -v jq >/dev/null || skip "jq not installed"
}

teardown() { stop_site; }

probes() { jq -c "select(.source == \"$1\")" "$SA_OUT/state/probes.jsonl"; }

# A stub Lighthouse: answers --version, opens the URL in a new tab of the Chromium at --port through CDP, waits for
# load, then writes a minimal LHR whose LCP cycles 3000, 2000, 4000 ms over consecutive runs.
write_lighthouse_stub() {
  local proj="$1"
  mkdir -p "$proj/node_modules/.bin"
  cat > "$proj/node_modules/.bin/lighthouse" <<'STUB'
#!/usr/bin/env node
const fs = require('node:fs');
const args = process.argv.slice(2);
if (args.includes('--version')) { console.log('0.0.0-stub'); process.exit(0); }
const flag = (n) => (args.find((a) => a.startsWith(`--${n}=`)) || '').split('=').slice(1).join('=');
const url = args.find((a) => !a.startsWith('--'));
const port = flag('port');
const outPath = flag('output-path');
const counter = `${process.env.LH_STUB_DIR}/count`;
const n = fs.existsSync(counter) ? Number(fs.readFileSync(counter, 'utf8')) : 0;
fs.writeFileSync(counter, String(n + 1));
(async () => {
  const ver = await (await fetch(`http://127.0.0.1:${port}/json/version`)).json();
  const ws = new WebSocket(ver.webSocketDebuggerUrl);
  await new Promise((r, j) => { ws.onopen = r; ws.onerror = j; });
  let id = 0;
  const pending = new Map();
  const waiters = [];
  ws.onmessage = (m) => {
    const d = JSON.parse(m.data);
    if (d.id && pending.has(d.id)) { pending.get(d.id)(d); pending.delete(d.id); }
    if (d.method) for (const w of waiters) w(d);
  };
  const send = (method, params = {}, sessionId) => new Promise((r) => { const i = ++id; pending.set(i, r); ws.send(JSON.stringify({ id: i, method, params, sessionId })); });
  const t = await send('Target.createTarget', { url: 'about:blank' });
  const a = await send('Target.attachToTarget', { targetId: t.result.targetId, flatten: true });
  const sid = a.result.sessionId;
  await send('Page.enable', {}, sid);
  const loaded = new Promise((r) => waiters.push((d) => d.method === 'Page.loadEventFired' && d.sessionId === sid && r()));
  await send('Page.navigate', { url }, sid);
  await Promise.race([loaded, new Promise((r) => setTimeout(r, 15000))]);
  await new Promise((r) => setTimeout(r, 1500));
  await send('Target.closeTarget', { targetId: t.result.targetId });
  ws.close();
  const lcp = [3000, 2000, 4000][n % 3];
  const lhr = {
    lighthouseVersion: '0.0.0-stub',
    audits: {
      'largest-contentful-paint': { numericValue: lcp },
      'cumulative-layout-shift': { numericValue: 0.02 },
      'first-contentful-paint': { numericValue: 900 },
      'server-response-time': { numericValue: 120 },
      'total-blocking-time': { numericValue: 40 },
      'largest-contentful-paint-element': { details: { items: [{ items: [{ node: { selector: 'main > h1' } }] }] } },
    },
  };
  fs.writeFileSync(outPath, JSON.stringify(lhr));
})().catch((e) => { console.error(String(e)); process.exit(1); });
STUB
  chmod +x "$proj/node_modules/.bin/lighthouse"
}

@test "seo and vitals: usage errors exit 2, --help exits 0" {
  run_sa seo --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"--max-links"* ]]
  run_sa vitals --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"--engine"* ]]
  local o="$BATS_TEST_TMPDIR/o"
  run_sa seo --url "http://127.0.0.1:9/" --out "$o" --max-links -1
  [ "$status" -eq 2 ]
  run_sa seo --url "http://127.0.0.1:9/" --out "$o" --pages "https://elsewhere.example/x"
  [ "$status" -eq 2 ]
  run_sa seo --url "http://127.0.0.1:9/" --out "$o" --colour red
  [ "$status" -eq 2 ]
  run_sa vitals --url "http://127.0.0.1:9/" --out "$o" --runs 0
  [ "$status" -eq 2 ]
  run_sa vitals --url "http://127.0.0.1:9/" --out "$o" --engine psi
  [ "$status" -eq 2 ]
  run_sa vitals --url "http://127.0.0.1:9/" --out "$o" --width 12
  [ "$status" -eq 2 ]
  run_sa vitals --url "http://127.0.0.1:9/" --out "$o" --interactions -1
  [ "$status" -eq 2 ]
}

@test "seo: pure helpers validate JSON-LD, robots directives and the sitemap diff" {
  run node --input-type=module -e "
    import { validateJsonLd, robotsDirectives, sitemapDiff } from '$SA_REPO/scripts/site-audit/seo.mjs';
    const ok = (c, m) => { if (!c) { console.error(m); process.exit(1); } };
    ok(validateJsonLd('{\"@context\":\"https://schema.org\",\"@type\":\"Thing\"}').valid, 'plain node');
    ok(validateJsonLd('{\"@context\":\"https://schema.org\",\"@graph\":[{\"@type\":\"A\"},{\"@type\":[\"B\"]}]}').types.join() === 'A,B', 'graph');
    ok(!validateJsonLd('{\"@type\":\"Thing\"}').valid, 'no context');
    ok(/@type/.test(validateJsonLd('{\"@context\":\"x\"}').error), 'no type');
    ok(/parse/.test(validateJsonLd('{,}').error), 'parse');
    ok(!validateJsonLd('').valid, 'empty');
    ok(robotsDirectives([{ name: 'robots', content: 'noindex, follow' }], null).noindex, 'meta noindex');
    ok(robotsDirectives([], 'none').noindex, 'header none');
    ok(!robotsDirectives([], 'otherbot: noindex').noindex, 'scoped to another crawler');
    ok(robotsDirectives([], 'googlebot: noindex').noindex, 'scoped to googlebot');
    ok(robotsDirectives([], 'max-snippet: 20, noindex').noindex, 'directive with a value');
    const d = sitemapDiff(['http://a.test/x', 'http://a.test/gone', 'http://b.test/y'],
      [{ url: 'http://a.test/x', status: 200 }, { url: 'http://a.test/extra', status: 200 }, { url: 'http://a.test/moved', status: 301, redirectedTo: 'http://a.test/x' }],
      'http://a.test', new Map());
    ok(d.notCrawled.map((n) => n.url).join() === 'http://a.test/gone,http://b.test/y', 'notCrawled ' + JSON.stringify(d));
    ok(d.notInSitemap.join() === 'http://a.test/extra', 'notInSitemap ' + JSON.stringify(d));
  " </dev/null
  [ "$status" -eq 0 ]
}

@test "seo: flags the planted defects on /seo and nothing on /seo/clean" {
  sa_require_browser
  start_site
  run_sa seo --url "$SITE_URL/" --out "$SA_OUT" --pages /seo,/seo/clean --rate 0
  [ "$status" -eq 0 ]
  [ "$(sa_writes)" -eq 0 ]
  local rows
  rows="$(probes seo)"
  # Planted page: missing description, two h1, two invalid JSON-LD blocks.
  jq -e -s --arg u "$SITE_URL/seo" 'map(select(.url == $u and .code == "SEO_DESC_MISSING")) | length == 1' <<< "$rows"
  jq -e -s --arg u "$SITE_URL/seo" 'map(select(.url == $u and .code == "SEO_H1_COUNT")) | length == 1 and (.[0].detail | test("2 visible h1"))' <<< "$rows"
  jq -e -s --arg u "$SITE_URL/seo" 'map(select(.url == $u and .code == "SEO_JSONLD_INVALID")) | length == 2 and (map(.detail) | any(test("does not parse"))) and (map(.detail) | any(test("missing @type")))' <<< "$rows"
  # Broken links: each HEAD failure is confirmed by GET (the 404 and the 405), the closed off-site port.
  jq -e -s 'map(select(.code == "LINK_BROKEN_INTERNAL")) | length == 2' <<< "$rows"
  jq -e -s 'map(select(.code == "LINK_BROKEN_INTERNAL" and (.detail | test("/seo/missing-page returns HTTP 404 \\(GET after HEAD 404\\)")))) | length == 1' <<< "$rows"
  jq -e -s 'map(select(.code == "LINK_BROKEN_INTERNAL" and (.detail | test("/status/405 returns HTTP 405 \\(GET after HEAD 405\\)")))) | length == 1' <<< "$rows"
  jq -e -s 'map(select(.code == "LINK_BROKEN_EXTERNAL" and (.detail | test("127.0.0.1:9/offline")))) | length == 1' <<< "$rows"
  # Rows carry the registry severity, the probe-row shape and existing evidence.
  jq -e -s 'all(.[]; (.id | test("^F-[0-9a-f]{8}$")) and (.severity | test("^P[0-3]$")) and .class != null and .evidence == ["state/seo.json"])' <<< "$rows"
  [ -f "$SA_OUT/state/seo.json" ]
  # The clean page raises nothing.
  jq -e -s --arg u "$SITE_URL/seo/clean" 'map(select(.url == $u)) | length == 0' <<< "$rows"
  local seo="$SA_OUT/state/seo.json"
  jq -e --arg u "$SITE_URL/seo/clean" '.pages[] | select(.url == $u) | .jsonld[0].valid and (.jsonld[0].types == ["Organization", "WebPage"]) and .h1.visible == 1 and .landmarks.main == 1 and (.hreflang | length) == 2' "$seo"
  # mailto is not a link target; the clean page link is resolved from the seo load itself.
  jq -e '[.links.checked[] | select(.url | startswith("mailto"))] | length == 0' "$seo"
  jq -e --arg u "$SITE_URL/seo/clean" '.links.checked[] | select(.url == $u) | .method == "seo-load" and .ok' "$seo"
  # Without pages.json the sitemap diff is a recorded gap, never a silent skip.
  jq -e '[.gaps[] | select(.item == "sitemap-vs-crawl diff" and (.reason | test("pages.json")))] | length == 1' "$seo"
  jq -e 'all(.gaps[]; (.item | length) > 0 and (.reason | length) > 0)' "$seo"
}

@test "seo: diffs the sitemap against the crawl and replaces its own rows on a rerun" {
  sa_require_browser
  start_site
  mkdir -p "$SA_OUT/state"
  jq -n --arg o "$SITE_URL" '{
    pages: [
      {url: ($o + "/seo/clean"), status: 200, depth: 0, contentType: "text/html"},
      {url: ($o + "/seo"), status: 200, depth: 1, contentType: "text/html"}
    ],
    frontier: [], gaps: [],
    sitemap: {sources: [], urls: [($o + "/seo/clean"), ($o + "/seo/ghost")]}
  }' > "$SA_OUT/state/pages.json"
  printf '%s\n' '{"id":"F-00000000","code":"CLS_HIGH","source":"probe"}' > "$SA_OUT/state/probes.jsonl"
  run_sa seo --url "$SITE_URL/" --out "$SA_OUT" --rate 0 --no-external
  [ "$status" -eq 0 ]
  [ "$(sa_writes)" -eq 0 ]
  local rows
  rows="$(probes seo)"
  jq -e -s --arg u "$SITE_URL/seo/ghost" 'map(select(.code == "SEO_SITEMAP_DIFF" and .url == $u and (.detail | test("not reached")))) | length == 1' <<< "$rows"
  jq -e -s --arg u "$SITE_URL/seo" 'map(select(.code == "SEO_SITEMAP_DIFF" and .url == $u and (.detail | test("missing from the sitemap")))) | length == 1' <<< "$rows"
  jq -e '.source == "pages.json" and .sitemap.via == "pages.json" and (.pages | length) == 2' "$SA_OUT/state/seo.json"
  jq -e '[.gaps[] | select(.item == "external links" and (.reason | test("--no-external")))] | length == 1' "$SA_OUT/state/seo.json"
  jq -e '[.links.checked[] | select(.kind == "external")] | all(.checked == false and .reason == "no-external")' "$SA_OUT/state/seo.json"
  local before
  before="$(probes seo | wc -l)"
  run_sa seo --url "$SITE_URL/" --out "$SA_OUT" --rate 0 --no-external --resume
  [ "$status" -eq 0 ]
  [ "$(probes seo | wc -l)" -eq "$before" ]
  # Rows from other collectors survive.
  [ "$(jq -c 'select(.source == "probe")' "$SA_OUT/state/probes.jsonl" | wc -l)" -eq 1 ]
  [ "$(wc -l < "$SA_OUT/state/seo-pages.jsonl" | tr -d ' ')" -eq 2 ]
}

@test "vitals: cdp engine with --runs 1 reports CLS above 0.1 and the oversized image on /slow/shift" {
  sa_require_browser
  start_site
  run_sa vitals --url "$SITE_URL/" --out "$SA_OUT" --pages /slow/shift --engine cdp --runs 1 --rate 0
  [ "$status" -eq 0 ]
  [ "$(sa_writes)" -eq 0 ]
  local v="$SA_OUT/state/vitals.json"
  jq -e '.engine == "cdp" and .runs == 1 and .throttling.cpu == 4 and .throttling.network.name == "Slow 4G" and .profile.width == 390 and .profile.isMobile' "$v"
  jq -e '.pages | length == 1' "$v"
  jq -e '.pages[0] | .engine == "cdp" and .status == 200 and (.runs | length) == 1 and .median.cls > 0.1' "$v"
  jq -e '.pages[0].median | (.lcp | type) == "number" and (.fcp | type) == "number" and (.ttfb | type) == "number" and (.tbt | type) == "number" and (.inp | type) == "number"' "$v"
  # Slow 4G adds 562.5 ms of latency to the document request.
  jq -e '.pages[0].median.ttfb >= 500' "$v"
  # The INP proxy came from a scripted click on the named toggle.
  jq -e '.pages[0].runs[0].interacted | map(.name) | index("Show details") != null' "$v"
  local rows
  rows="$(probes vitals)"
  jq -e -s 'map(select(.code == "VITALS_CLS")) | length == 1 and (.[0].detail | test("median of 1 run, cdp")) and .[0].viewport == 390' <<< "$rows"
  jq -e -s 'map(select(.code == "IMG_OVERSIZE" and (.detail | test("1600x1200")))) | length == 1 and .[0].rect.w == 160' <<< "$rows"
  jq -e -s 'map(select(.code == "IMG_DIMENSIONS")) | length == 1' <<< "$rows"
  jq -e -s 'map(select(.code == "REQUEST_FAILED")) | length == 0' <<< "$rows"
  jq -e -s 'all(.[]; .evidence == ["state/vitals.json"] and (.id | test("^F-[0-9a-f]{8}$")))' <<< "$rows"
  [ -f "$SA_OUT/state/vitals-pages.jsonl" ]
}

@test "vitals: an HTTP error page is a gap and exit 4 when nothing was measured" {
  sa_require_browser
  start_site
  run_sa vitals --url "$SITE_URL/" --out "$SA_OUT" --pages /status/404 --engine cdp --runs 2 --no-throttle --rate 0
  [ "$status" -eq 4 ]
  jq -e --arg u "$SITE_URL/status/404" '[.gaps[] | select(.item == $u and (.reason | test("HTTP 404")))] | length == 1' "$SA_OUT/state/vitals.json"
  # A 404 stops the runs for that page after the first.
  jq -e '.pages[0].runs | length == 1' "$SA_OUT/state/vitals.json"
}

@test "vitals: --engine lighthouse without node_modules/.bin/lighthouse exits 3" {
  local proj="$BATS_TEST_TMPDIR/proj-empty"
  mkdir -p "$proj"
  cd "$proj"
  run_sa vitals --url "http://127.0.0.1:9/" --out "$BATS_TEST_TMPDIR/o" --engine lighthouse
  [ "$status" -eq 3 ]
  [[ "$output" == *"node_modules/.bin/lighthouse"* ]]
}

@test "vitals: the project's Lighthouse is used, medians over runs, and its tabs stay behind the write blocker" {
  sa_require_browser
  node -e 'process.exit(typeof WebSocket === "function" ? 0 : 1)' </dev/null || skip "Node has no global WebSocket for the Lighthouse stub"
  start_site
  local proj="$BATS_TEST_TMPDIR/proj"
  write_lighthouse_stub "$proj"
  export LH_STUB_DIR="$BATS_TEST_TMPDIR"
  cd "$proj"
  run_sa vitals --url "$SITE_URL/" --out "$SA_OUT" --pages /write-blocker --runs 3 --rate 0
  [ "$status" -eq 0 ]
  [ "$(sa_writes)" -eq 0 ]
  [ "$(cat "$BATS_TEST_TMPDIR/count")" -eq 3 ]
  local v="$SA_OUT/state/vitals.json"
  jq -e '.engine == "lighthouse" and .lighthouse.version == "0.0.0-stub" and (.lighthouse.path | endswith("node_modules/.bin/lighthouse"))' "$v"
  jq -e '.pages[0] | .engine == "lighthouse" and (.runs | length) == 3 and .median.lcp == 3000 and .median.cls == 0.02 and .lcpElement == "main > h1" and .inpSource == "cdp-audit-pass"' "$v"
  jq -e -s 'map(select(.code == "VITALS_LCP" and (.detail | test("median of 3 runs, lighthouse")))) | length == 1' <<< "$(probes vitals)"
  # Every Lighthouse tab fired a POST, a PUT and a beacon; all were blocked and reported under vitals.
  jq -e '[.blockedWrites[] | select(.sub == "vitals")] | length >= 9' "$SA_OUT/state/run.json"
}
