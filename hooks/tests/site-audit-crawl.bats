#!/usr/bin/env bats
# site-audit crawl and sweep against the fixture site (hooks/tests/fixtures/site-audit/site):
# crawl finds linked pages, the sitemap-only page and the broken link; --max-pages is recorded as a gap and
# --resume drains the frontier; sweep skips the destructive button, turns the contact form into a blocked write with
# zero server writes, reveals the tab-only page into the frontier and gives every control exactly one outcome.
load '_helpers'
load '_site_audit'

# One sweep of four pages serves the sweep assertions; it runs once per file because every press loads a page.
setup_file() {
  command -v node >/dev/null || skip "node not installed"
  command -v jq >/dev/null || skip "jq not installed"
  sa_require_browser
  export SWEEP_DIR="$BATS_FILE_TMPDIR/sweep"
  mkdir -p "$SWEEP_DIR"
  BATS_TEST_TMPDIR="$SWEEP_DIR" start_site
  bash "$SA_SCRIPT" sweep --url "$SITE_URL/" --out "$SWEEP_DIR/out" --rate 0 \
    --pages /pricing,/contact,/tabs,/features > "$SWEEP_DIR/stdout.json" 2> "$SWEEP_DIR/stderr.txt" </dev/null
  echo $? > "$SWEEP_DIR/status"
  wc -l < "$SITE_AUDIT_WRITE_LOG" | tr -d ' ' > "$SWEEP_DIR/writes"
  stop_site
  export SWEEP_OUT="$SWEEP_DIR/out"
}

setup() {
  command -v node >/dev/null || skip "node not installed"
  command -v jq >/dev/null || skip "jq not installed"
}

teardown() { stop_site; }

# rows_for <path>: interaction rows of one fixture page, compact JSON per line.
rows_for() {
  jq -c --arg p "$1" 'select(.page | endswith($p))' "$SWEEP_OUT/state/interactions.jsonl"
}

@test "crawl: --url is required and unknown flags are usage errors" {
  run_sa crawl --out "$BATS_TEST_TMPDIR/out"
  [ "$status" -eq 2 ]
  run_sa crawl --url http://127.0.0.1:9/ --bogus
  [ "$status" -eq 2 ]
  run_sa crawl --url http://127.0.0.1:9/ --max-depth -1 --out "$BATS_TEST_TMPDIR/out"
  [ "$status" -eq 2 ]
  run_sa crawl --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"--max-external"* ]]
}

@test "crawl: finds linked pages, the sitemap-only page and the broken link, never the tab-only page" {
  sa_require_browser
  start_site
  run_sa crawl --url "$SITE_URL/" --out "$SA_OUT" --rate 0
  [ "$status" -eq 0 ]
  [ "$(sa_writes)" -eq 0 ]
  local pages="$SA_OUT/state/pages.json"
  # Linked pages, with the page that links to them.
  jq -e --arg u "$SITE_URL" '.pages[] | select(.url == ($u + "/pricing")) | .status == 200 and (.linkedFrom | index($u + "/features"))' "$pages"
  jq -e --arg u "$SITE_URL" '.pages[] | select(.url == ($u + "/contact")) | .title == "Contact Fixture Co"' "$pages"
  # Sitemap-only: listed in the sitemap, linked from nowhere.
  jq -e --arg u "$SITE_URL" '.pages[] | select(.url == ($u + "/about")) | .via == "sitemap" and .inSitemap and (.linkedFrom | length) == 0' "$pages"
  # The broken link is reached through a link only and keeps its 404.
  jq -e --arg u "$SITE_URL" '.pages[] | select(.url == ($u + "/missing-page")) | .status == 404 and .via == "link" and (.inSitemap | not)' "$pages"
  # The tab-only page needs a press: the crawl alone cannot see it.
  jq -e --arg u "$SITE_URL" '[.pages[].url] | index($u + "/tabs/roadmap.html") | not' "$pages"
  # Meta is recorded.
  jq -e --arg u "$SITE_URL" '.pages[] | select(.url == ($u + "/features")) | .meta.description != null and .meta.canonical == ($u + "/features") and .h1Count == 1' "$pages"
  # Off-site links get one read-only check, never a visit; mailto and tel are recorded, not followed.
  jq -e '.external[] | select(.url == "http://127.0.0.1:9/partner") | .checked and (.ok | not)' "$pages"
  jq -e '[.skippedLinks[].reason] | index("mailto") and index("tel")' "$pages"
  jq -e '.frontier == [] and .sitemap.urls != []' "$pages"
  # No URL is stored with a hash or a trailing slash (root excepted).
  [ "$(jq '[.pages[].url | select(test("#") or test("^https?://[^/]+/.*/$"))] | length' "$pages")" -eq 0 ]
}

@test "crawl: --max-pages is recorded as a gap and --resume drains the frontier" {
  sa_require_browser
  start_site
  run_sa crawl --url "$SITE_URL/" --out "$SA_OUT" --rate 0 --max-pages 2 --no-external
  [ "$status" -eq 0 ]
  local pages="$SA_OUT/state/pages.json"
  jq -e '(.pages | length) == 2 and (.frontier | length) > 0' "$pages"
  # Every URL left in the frontier is a gap with the cap as its reason.
  jq -e '[.gaps[] | select(.reason == "max-pages cap reached") | .item] as $g | all(.frontier[]; . as $u | $g | index($u))' "$pages"
  run_sa crawl --url "$SITE_URL/" --out "$SA_OUT" --rate 0 --resume --no-external
  [ "$status" -eq 0 ]
  jq -e '.frontier == [] and ([.gaps[] | select(.reason == "max-pages cap reached")] | length) == 0' "$pages"
  jq -e --arg u "$SITE_URL" '[.pages[].url] | index($u + "/about") and index($u + "/missing-page")' "$pages"
  jq -e '.round == 2' "$pages"
  [ "$(sa_writes)" -eq 0 ]
}

@test "crawl: robots rules and sitemap parsing; an unloadable start URL is exit 4" {
  sa_require_browser
  start_site
  local helper="$BATS_TEST_TMPDIR/robots.mjs"
  cat > "$helper" <<JS
import { robotsAllows, parseSitemap } from '$SA_REPO/scripts/site-audit/crawl.mjs';
const r = { disallow: ['/private', '/*.pdf\$'], allow: ['/private/ok'] };
const out = {
  blocked: robotsAllows(r, 'https://e.com/private/x').allowed,
  allowed: robotsAllows(r, 'https://e.com/private/ok/1').allowed,
  pdf: robotsAllows(r, 'https://e.com/a/b.pdf').allowed,
  plain: robotsAllows(r, 'https://e.com/about').allowed,
  index: parseSitemap('<sitemapindex><sitemap><loc>https://e.com/s1.xml</loc></sitemap></sitemapindex>'),
  urlset: parseSitemap('<urlset><url><loc><![CDATA[https://e.com/a?x=1&amp;y=2]]></loc></url></urlset>'),
};
process.stdout.write(JSON.stringify(out));
JS
  run node "$helper" </dev/null
  [ "$status" -eq 0 ]
  jq -e '.blocked == false and .allowed == true and .pdf == false and .plain == true' <<< "$output"
  jq -e '.index.kind == "sitemapindex" and .index.locs == ["https://e.com/s1.xml"]' <<< "$output"
  jq -e '.urlset.kind == "urlset" and .urlset.locs == ["https://e.com/a?x=1&y=2"]' <<< "$output"
  run_sa crawl --url "$SITE_URL/500" --out "$SA_OUT" --rate 0 --no-external --max-pages 1
  [ "$status" -eq 0 ]
  jq -e --arg u "$SITE_URL" '.pages[] | select(.url == ($u + "/500")) | .status == 500' "$SA_OUT/state/pages.json"
  run_sa crawl --url "http://127.0.0.1:9/" --out "$BATS_TEST_TMPDIR/out2" --rate 0 --no-external
  [ "$status" -eq 4 ]
  jq -e '.gaps[] | select(.reason | startswith("navigation failed"))' "$BATS_TEST_TMPDIR/out2/state/pages.json"
}

@test "sweep: the run succeeded with zero server writes" {
  [ "$(cat "$SWEEP_DIR/status")" -eq 0 ]
  [ "$(cat "$SWEEP_DIR/writes")" -eq 0 ]
  jq -e '.pages == 4 and .failed == 0 and .controls > 20' "$SWEEP_DIR/stdout.json"
}

@test "sweep: every control has exactly one outcome from the enum" {
  local file="$SWEEP_OUT/state/interactions.jsonl"
  # Each row has one outcome string from the vocabulary.
  run jq -r '.outcome' "$file"
  [ "$status" -eq 0 ]
  while IFS= read -r o; do
    [[ "$o" =~ ^(navigated:[^[:space:]]+|popup|download|dialog|panel|expanded|form_validation|blocked_write|external|no_op|console_error|skipped:.+)$ ]]
  done <<< "$output"
  # One row per control: ids are unique, and so are (page, state, selector, name).
  [ "$(jq -r '.id' "$file" | sort | uniq -d | wc -l)" -eq 0 ]
  [ "$(jq -r '[.page, .state, .selector, .name] | @json' "$file" | sort | uniq -d | wc -l)" -eq 0 ]
  # The summary count matches the rows written.
  [ "$(jq -s 'length' "$file")" -eq "$(jq '.controls' "$SWEEP_DIR/stdout.json")" ]
  # Pressed controls carry before and after shots that exist.
  run jq -r 'select(.pressed) | .shots.before, .shots.after' "$file"
  [ -n "$output" ]
  while IFS= read -r f; do [ -s "$SWEEP_OUT/$f" ]; done <<< "$output"
  # Default-state crops exist (bounding box plus 12 px).
  run jq -r '.crops.default // empty' "$file"
  [ -n "$output" ]
  while IFS= read -r f; do [ -s "$SWEEP_OUT/$f" ]; done <<< "$output"
}

@test "sweep: the Delete account button is skipped with a reason and a gap" {
  run rows_for /pricing
  jq -e -s 'map(select(.name == "Delete account")) | length == 1 and .[0].outcome == "skipped:destructive:delete" and (.[0].pressed | not)' <<< "$output"
  jq -e '.gaps[] | select(.sub == "sweep" and .reason == "skipped:destructive:delete" and (.item | contains("Delete account")))' "$SWEEP_OUT/state/pages.json"
  # The disclosure next to it expands and opens a state.
  jq -e -s 'map(select(.name == "Compare plans")) | .[0].outcome == "expanded" and .[0].opensState != null' <<< "$output"
  # Its states were read with the transition-off stylesheet: default, hover and keyboard focus.
  jq -e -s 'map(select(.name == "Compare plans")) | .[0].states | .default != null and .hover != null and .focus.focusVisible == true' <<< "$output"
}

@test "sweep: the contact form is filled with fake data and its submission is a blocked write" {
  run rows_for /contact
  jq -e -s 'map(select(.kind == "submit")) | length == 1 and .[0].outcome == "blocked_write" and .[0].form.filled == 3' <<< "$output"
  jq -e -s 'map(select(.kind == "submit")) | .[0].blockedWrites[0].method == "POST" and (.[0].blockedWrites[0].url | endswith("/api/contact"))' <<< "$output"
  # The empty-form probe shows native validation stopping the submission.
  jq -e -s 'map(select(.kind == "submit")) | .[0].validation.emptySubmit == "blocked_by_validation"' <<< "$output"
  jq -e '.blockedWriteCount >= 1 and ([.blockedWrites[] | select(.sub == "sweep" and .method == "POST")] | length) >= 1' "$SWEEP_OUT/state/run.json"
  [ "$(cat "$SWEEP_DIR/writes")" -eq 0 ]
}

@test "sweep: the Reports tab reveals the tab-only page into the frontier" {
  run rows_for /tabs
  jq -e -s 'map(select(.name == "Reports")) | .[0].outcome == "panel" and .[0].panelType == "tab"' <<< "$output"
  # The link inside the panel is a control of the new state and is pressed after replaying the tab.
  jq -e -s 'map(select(.name == "Read the reports roadmap")) | length == 1 and (.[0].outcome | test("^navigated:.*/tabs/roadmap\\.html$")) and (.[0].statePath | length) == 1' <<< "$output"
  local pages="$SWEEP_OUT/state/pages.json"
  jq -e '.frontier | map(select(endswith("/tabs/roadmap.html"))) | length == 1' "$pages"
  jq -e '.frontierMeta | to_entries[] | select(.key | endswith("/tabs/roadmap.html")) | .value.via == "sweep" and (.value.discoveredFrom | endswith("/tabs"))' "$pages"
  jq -e '[.states[] | select(.url | endswith("/tabs"))] | length >= 2' "$pages"
  jq -e '.swept | length == 4' "$pages"
}

@test "sweep: hash accordion links open panels, off-site and broken links are recorded" {
  run rows_for /features
  jq -e -s 'map(select(.name == "How do boards work?")) | .[0].outcome == "panel" and .[0].panelType == "hash"' <<< "$output"
  jq -e -s 'map(select(.name == "partner site")) | .[0].outcome == "external" and (.[0].pressed | not)' <<< "$output"
  jq -e -s 'map(select(.name == "integration guide")) | .[0].outcome | test("^navigated:.*/missing-page$")' <<< "$output"
  # The skip link is parked off-screen: it is activated from the keyboard, never reported as unreachable.
  jq -e -s 'map(select(.name == "Skip to content")) | .[0].activation == "keyboard" and (.[0].outcome | startswith("skipped") | not)' <<< "$output"
}

@test "sweep then crawl --resume reaches the tab-only page (fixed point)" {
  sa_require_browser
  start_site
  run_sa crawl --url "$SITE_URL/" --out "$SA_OUT" --rate 0 --no-external
  [ "$status" -eq 0 ]
  run_sa sweep --url "$SITE_URL/" --out "$SA_OUT" --rate 0 --pages /tabs --crops none
  [ "$status" -eq 0 ]
  grep -v '^\[sweep\]' <<< "$output" | jq -e '.newUrls == 1 and .newStates >= 2'
  run_sa crawl --url "$SITE_URL/" --out "$SA_OUT" --rate 0 --resume --no-external
  [ "$status" -eq 0 ]
  jq -e --arg u "$SITE_URL" '.pages[] | select(.url == ($u + "/tabs/roadmap.html")) | .status == 200 and .via == "sweep"' "$SA_OUT/state/pages.json"
  jq -e '.frontier == [] and (.swept | length) == 1' "$SA_OUT/state/pages.json"
  # A second sweep of the same page with --resume does nothing new.
  run_sa sweep --url "$SITE_URL/" --out "$SA_OUT" --rate 0 --pages /tabs --resume --crops none
  [ "$status" -eq 0 ]
  grep -v '^\[sweep\]' <<< "$output" | jq -e '.controls == 0'
  [ "$(sa_writes)" -eq 0 ]
}

@test "sweep: usage errors exit 2" {
  run_sa sweep --url http://127.0.0.1:9/ --scheme sepia --out "$BATS_TEST_TMPDIR/out"
  [ "$status" -eq 2 ]
  run_sa sweep --url http://127.0.0.1:9/ --crops some --out "$BATS_TEST_TMPDIR/out"
  [ "$status" -eq 2 ]
  run_sa sweep --url http://127.0.0.1:9/ --pages https://other.example/ --out "$BATS_TEST_TMPDIR/out"
  [ "$status" -eq 2 ]
  run_sa sweep --url http://127.0.0.1:9/ --max-controls 0 --out "$BATS_TEST_TMPDIR/out"
  [ "$status" -eq 2 ]
}

# helper_site <dir>: a tiny server whose /flaky page tears down the sweep helpers on every load after the first
# (counted on the server, since the sweep clears browser storage before every fresh page; so its inventory is read,
# then every press fails), whose /broken page tears them down on every load, and whose /consent page shows a
# cookie banner until a choice is stored in localStorage.
# Exports HELPER_URL and HELPER_PID.
helper_site() {
  local dir="$1"
  cat > "$dir/server.mjs" <<'JS'
import http from 'node:http';
const page = (script) => `<!doctype html><html><head><title>t</title></head><body><main><h1>Helper</h1>
<button type="button" onclick="document.body.dataset.x = '1'">Toggle thing</button>
<script>${script}</script></main></body></html>`;
const broken = 'window.__saSweep = undefined;';
const consent = `<!doctype html><html><head><title>c</title></head><body><main><h1>Consent</h1>
<div id="banner" hidden><p>Cookies?</p><button type="button" id="yes">Accept</button><button type="button" id="no">Decline</button></div>
<script>
const b = document.getElementById('banner');
if (!localStorage.getItem('consent')) b.hidden = false;
for (const id of ['yes', 'no']) document.getElementById(id).onclick = () => { localStorage.setItem('consent', id); b.hidden = true; };
</script></main></body></html>`;
let flakyLoads = 0;
const server = http.createServer((req, res) => {
  const p = new URL(req.url, 'http://x').pathname;
  if (req.method !== 'GET') { res.writeHead(405).end(); return; }
  if (p === '/flaky') flakyLoads += 1;
  const body = p === '/flaky' ? page(flakyLoads > 1 ? broken : '') : p === '/broken' ? page(broken)
    : p === '/consent' ? consent : p === '/' ? page('') : null;
  if (body === null) { res.writeHead(404, { 'content-type': 'text/plain' }).end('nope'); return; }
  res.writeHead(200, { 'content-type': 'text/html; charset=utf-8' }).end(body);
});
server.listen(0, '127.0.0.1', () => process.stdout.write(`${server.address().port}\n`));
JS
  node "$dir/server.mjs" > "$dir/port" 2>/dev/null </dev/null &
  HELPER_PID=$!
  local i
  for i in $(seq 1 50); do [ -s "$dir/port" ] && break; sleep 0.1; done
  HELPER_URL="http://127.0.0.1:$(cat "$dir/port")"
  export HELPER_URL HELPER_PID
}

@test "sweep: a press whose page rejects an evaluate is press-failed, an unreadable page is a gap, the sweep goes on" {
  sa_require_browser
  helper_site "$BATS_TEST_TMPDIR"
  local out="$BATS_TEST_TMPDIR/hout"
  run_sa sweep --url "$HELPER_URL/" --out "$out" --rate 0 --pages /flaky,/broken --crops none
  kill "$HELPER_PID" 2>/dev/null || true
  [ "$status" -eq 0 ]
  # /flaky: its inventory was read, the press hit the torn-down helpers and still got an outcome and a gap.
  jq -e -s 'map(select(.page | endswith("/flaky")) | select(.name == "Toggle thing")) | length == 1 and .[0].outcome == "skipped:press-failed" and (.[0].error | length > 0)' "$out/state/interactions.jsonl"
  jq -e '.gaps[] | select(.page | endswith("/flaky")) | select(.reason | startswith("skipped:press-failed:"))' "$out/state/pages.json"
  # /broken: no rows, not swept, and a gap that names its URL.
  [ "$(jq -s 'map(select(.page | endswith("/broken"))) | length' "$out/state/interactions.jsonl")" -eq 0 ]
  jq -e '(.swept | map(endswith("/flaky")) | any) and (.swept | map(endswith("/broken")) | any | not)' "$out/state/pages.json"
  jq -e '.gaps[] | select(.item | endswith("/broken")) | select(.reason | startswith("page could not be read:"))' "$out/state/pages.json"
}

@test "sweep: a stored consent choice does not hide the other banner button from later presses" {
  sa_require_browser
  helper_site "$BATS_TEST_TMPDIR"
  local out="$BATS_TEST_TMPDIR/cout"
  run_sa sweep --url "$HELPER_URL/" --out "$out" --rate 0 --pages /consent --crops none
  kill "$HELPER_PID" 2>/dev/null || true
  [ "$status" -eq 0 ]
  # Both buttons were pressed from a first-visit page: neither is not-found, and no state failed to replay.
  jq -e -s 'map(select(.name == "Accept" or .name == "Decline")) | length == 2 and all(.outcome | startswith("skipped") | not)' "$out/state/interactions.jsonl"
  jq -e '[.gaps[] | select(.reason | test("not-found|could not be loaded"))] | length == 0' "$out/state/pages.json"
}
