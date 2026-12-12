#!/usr/bin/env bats
# Write-blocker edge cases for scripts/site-audit/lib.mjs and the generated regression spec: writes sent while a
# page unloads (sendBeacon, keepalive fetch), methods outside GET/HEAD/OPTIONS, WebSockets opened from workers,
# new windows and refused navigations, and dialog triggers that are links or form submit buttons. Each guarded run
# is checked against the fixture server's own logs; the unload and worker cases also run once unguarded, to prove
# the fixture does send what the blocker stops.
load '_helpers'
load '_site_audit'

setup_file() {
  command -v node >/dev/null || skip "node not installed"
  command -v jq >/dev/null || skip "jq not installed"
}

setup() {
  sa_require_browser
  start_site
}

teardown() { stop_site; }

# sa_node <script>: runs an ESM script (with lib imported as `lib`) against the fixture, prints its last line.
sa_node() {
  local script="$BATS_TEST_TMPDIR/probe.mjs"
  {
    printf "import * as lib from '%s';\n" "$SA_LIB"
    printf "const BASE = process.argv[2];\n"
    cat
  } > "$script"
  node "$script" "$SITE_URL" </dev/null
}

# Clear both fixture logs between an unguarded control run and the guarded run.
reset_logs() {
  : > "$SITE_AUDIT_WRITE_LOG"
  : > "$SITE_AUDIT_REQUEST_LOG"
}

@test "safety: unguarded control, the unload fixture does send beacons and keepalive fetches" {
  run sa_node <<'JS'
const browser = await lib.launchBrowser();
const context = await browser.newContext();
let page = await context.newPage();
await page.goto(BASE + '/write-blocker/unload.html');
await page.close();
page = await context.newPage();
await page.goto(BASE + '/write-blocker/unload.html');
await page.goto(BASE + '/about');
await page.waitForTimeout(800);
await browser.close();
console.log('{}');
JS
  [ "$status" -eq 0 ]
  grep -Eq '^POST /api/unload-(vis|pagehide)-beacon ' "$SITE_AUDIT_WRITE_LOG"
  grep -Eq '^(POST|PUT) /api/unload-(vis-keepalive|pagehide-request|beforeunload-keepalive) ' "$SITE_AUDIT_WRITE_LOG"
}

@test "safety: beacons and keepalive fetches sent while a page unloads never reach the server" {
  run sa_node <<'JS'
const browser = await lib.launchBrowser();
try {
  const { context, events } = await lib.newContext(browser, { origin: BASE, quiet: true });
  let page = await context.newPage();
  await page.goto(BASE + '/write-blocker/unload.html');
  await page.close();
  page = await context.newPage();
  await page.goto(BASE + '/write-blocker/unload.html');
  await page.click('#next');
  await page.waitForURL('**/about');
  await page.goto(BASE + '/write-blocker/unload.html');
  await page.goto(BASE + '/about');
  await page.waitForTimeout(800);
  await page.close();
  await new Promise((resolve) => setTimeout(resolve, 300));
  console.log(JSON.stringify({ events }));
} finally {
  await browser.close();
}
JS
  [ "$status" -eq 0 ]
  json=$(printf '%s\n' "$output" | tail -n 1)
  [ "$(sa_writes)" -eq 0 ]
  ! sa_requested '/api/unload-'
  # Stops made in beforeunload are reported; those made in pagehide or visibilitychange happen after the page can
  # still report, so only the server log proves them.
  echo "$json" | jq -e '[.events.blockedWrites[] | select(.url | test("/api/unload-"))] | length >= 1' >/dev/null
}

@test "safety: in-page fetch guard keeps GET keepalive working, rejects writes, honours --stub-writes" {
  run sa_node <<'JS'
const browser = await lib.launchBrowser();
try {
  const out = {};
  for (const stubWrites of [false, true]) {
    const { context } = await lib.newContext(browser, { origin: BASE, quiet: true, stubWrites });
    const page = await context.newPage();
    await page.goto(BASE + '/about');
    out[stubWrites ? 'stub' : 'abort'] = await page.evaluate(async () => {
      const r = {};
      r.get = await fetch('/about', { keepalive: true }).then((x) => x.status, (e) => 'err:' + e.name);
      r.purge = await fetch('/api/x', { method: 'purge' }).then((x) => x.status, (e) => 'err:' + e.name);
      r.request = new Request('/about', { keepalive: true }).keepalive;
      r.reassigned = (() => {
        'use strict';
        const prev = window.fetch;
        window.fetch = function (...a) { return prev.apply(this, a); };
        return typeof window.fetch === 'function';
      })();
      r.afterAssign = await fetch('/api/y', { method: 'DELETE' }).then((x) => x.status, (e) => 'err:' + e.name);
      return r;
    });
    await context.close();
  }
  console.log(JSON.stringify(out));
} finally {
  await browser.close();
}
JS
  [ "$status" -eq 0 ]
  json=$(printf '%s\n' "$output" | tail -n 1)
  echo "$json" | jq -e '.abort.get == 200 and .abort.purge == "err:TypeError" and .abort.request == false' >/dev/null
  echo "$json" | jq -e '.abort.reassigned == true and .abort.afterAssign == "err:TypeError"' >/dev/null
  echo "$json" | jq -e '.stub.purge == 204 and .stub.afterAssign == 204' >/dev/null
  [ "$(sa_writes)" -eq 0 ]
}

@test "safety: unguarded control, the worker fixture does open a WebSocket" {
  run sa_node <<'JS'
const browser = await lib.launchBrowser();
const context = await browser.newContext();
const page = await context.newPage();
await page.goto(BASE + '/write-blocker/worker.html');
await page.waitForTimeout(1500);
await browser.close();
console.log('{}');
JS
  [ "$status" -eq 0 ]
  grep -q '^UPGRADE /ws/classic ' "$SITE_AUDIT_WRITE_LOG"
}

@test "safety: WebSockets and writes from dedicated workers (classic, module, blob) never reach the server" {
  run sa_node <<'JS'
const browser = await lib.launchBrowser();
try {
  const { context, events } = await lib.newContext(browser, { origin: BASE, quiet: true });
  const page = await context.newPage();
  await page.goto(BASE + '/write-blocker/worker.html');
  await page.waitForFunction(() => ['classic', 'module', 'blob'].every((id) => document.getElementById(id).textContent !== 'pending'), null, { timeout: 10000 });
  await page.waitForTimeout(500);
  const shown = await page.evaluate(() => ['classic', 'module', 'blob'].map((id) => document.getElementById(id).textContent));
  console.log(JSON.stringify({ events, shown }));
} finally {
  await browser.close();
}
JS
  [ "$status" -eq 0 ]
  json=$(printf '%s\n' "$output" | tail -n 1)
  [ "$(sa_writes)" -eq 0 ]
  ! sa_requested '^UPGRADE '
  echo "$json" | jq -e '.shown == ["socket-error", "socket-error:3", "socket-error"]' >/dev/null
  echo "$json" | jq -e '[.events.blockedWrites[] | select(.method == "WEBSOCKET") | .url | capture("/ws/(?<p>[a-z-]+)").p] | sort == ["blob", "classic", "module", "module-dep"]' >/dev/null
  echo "$json" | jq -e '[.events.blockedWrites[] | select(.method == "POST" and (.url | endswith("/api/worker-post")))] | length == 1' >/dev/null
  echo "$json" | jq -e '[.events.workers[] | select(.action == "guarded") | .reason] | sort == ["classic", "module"]' >/dev/null
  # The worker script itself was fetched without the guard's marker.
  ! sa_requested '__site_audit'
}

@test "safety: popups and target=_blank windows are never loaded; refused URLs are never navigated to" {
  run sa_node <<'JS'
const browser = await lib.launchBrowser();
try {
  const { context, events } = await lib.newContext(browser, { origin: BASE, quiet: true });
  const page = await context.newPage();
  await page.goto(BASE + '/write-blocker/popup.html');
  for (const sel of ['#open-details', '#blank-link', '#blank-submit']) {
    await page.click(sel);
    await page.waitForTimeout(500);
  }
  let logout = 'loaded';
  try {
    await page.goto(BASE + '/logout');
  } catch (error) {
    logout = /ERR_BLOCKED_BY_CLIENT/.test(String(error)) ? 'blocked' : String(error).slice(0, 100);
  }
  await page.waitForTimeout(300);
  console.log(JSON.stringify({ events, logout, pages: context.pages().length }));
} finally {
  await browser.close();
}
JS
  [ "$status" -eq 0 ]
  json=$(printf '%s\n' "$output" | tail -n 1)
  ! sa_requested '/account/'
  ! sa_requested '/logout'
  echo "$json" | jq -e '.logout == "blocked" and .pages == 1' >/dev/null
  echo "$json" | jq -e '[.events.popups[].url | capture("id=(?<id>[0-9])").id] | sort == ["7", "8", "9"]' >/dev/null
  echo "$json" | jq -e '.events.blockedNavigations | map(select(.reason == "skip-pattern" and (.url | endswith("/logout")))) | length == 1' >/dev/null
}

@test "safety: dialog triggers that are refused links or form submit buttons are never pressed" {
  run sa_node <<JS
import { testDialogs } from '$SA_REPO/scripts/site-audit/a11y.mjs';
const browser = await lib.launchBrowser();
try {
  const { context } = await lib.newContext(browser, { origin: BASE, quiet: true });
  const page = await context.newPage();
  const url = BASE + '/write-blocker/dialog.html';
  await page.goto(url);
  const triggers = [
    { selector: '#link-trigger', name: 'Details', how: 'aria-haspopup', rect: null },
    { selector: '#form-trigger', name: 'Info', how: 'aria-controls', rect: null },
    { selector: '#good-trigger', name: 'More', how: 'aria-haspopup', rect: null },
  ];
  const result = await testDialogs(page, url, triggers);
  const direct = await lib.guardedPress(page, '#link-trigger', { origin: BASE });
  console.log(JSON.stringify({ result, direct }));
} finally {
  await browser.close();
}
JS
  [ "$status" -eq 0 ]
  json=$(printf '%s\n' "$output" | tail -n 1)
  ! sa_requested '/account/'
  echo "$json" | jq -e '.direct.pressed == false and .direct.reason == "link:deny-pattern"' >/dev/null
  echo "$json" | jq -e '.result.gaps | map(.reason) | any(test("link:deny-pattern")) and any(test("form-submit"))' >/dev/null
  echo "$json" | jq -e '.result.tested == 1' >/dev/null
}

@test "safety: guardedPress cancels a navigation the press starts" {
  run sa_node <<'JS'
const browser = await lib.launchBrowser();
try {
  const { context } = await lib.newContext(browser, { origin: BASE, quiet: true });
  const page = await context.newPage();
  await page.goto(BASE + '/write-blocker/dialog.html');
  await page.evaluate(() => {
    const b = document.createElement('button');
    b.id = 'nav';
    b.textContent = 'Theme';
    b.onclick = () => { location.href = '/pricing'; };
    document.body.append(b);
  });
  const press = await lib.guardedPress(page, '#nav', { origin: BASE });
  console.log(JSON.stringify({ press, url: page.url() }));
} finally {
  await browser.close();
}
JS
  [ "$status" -eq 0 ]
  json=$(printf '%s\n' "$output" | tail -n 1)
  echo "$json" | jq -e '.press.pressed == true and (.press.navigations[0] | endswith("/pricing")) and (.url | endswith("/dialog.html"))' >/dev/null
  ! sa_requested '^GET /pricing'
}

@test "safety: the regression spec carries the allowlist, the in-page guard and the guarded toggle press" {
  run node --input-type=module -e "
    import { renderSpec } from '$SA_REPO/scripts/site-audit/regression.mjs';
    import { IN_PAGE_GUARD_SOURCE } from '$SA_LIB';
    const cfg = { origin: 'http://127.0.0.1:9', pages: [], rate: 1, stubWrites: false, allowThirdParty: false, mask: [], maxDiffRatio: 0.01, generatedAt: 'now', out: '/tmp/x' };
    const ts = renderSpec(cfg, true);
    const js = renderSpec(cfg, false);
    const checks = {
      allowlist: ts.includes('const SAFE_METHODS = new Set([\"GET\",\"HEAD\",\"OPTIONS\"])') && !ts.includes('WRITE_METHODS'),
      guard: ts.includes('const GUARD_SOURCE: string = ' + JSON.stringify(IN_PAGE_GUARD_SOURCE)) && js.includes('addInitScript({ content: guardScript(false) })'),
      popups: js.includes(\"blocked.push('POPUP '\") && js.includes('refusedUrl(req.url())'),
      toggle: js.includes('if (info.submit) return;') && js.includes('page.unroute'),
    };
    console.log(JSON.stringify(checks));
  " </dev/null
  [ "$status" -eq 0 ]
  echo "$output" | jq -e '.allowlist and .guard and .popups and .toggle' >/dev/null
  # The plain JavaScript twin parses.
  printf '%s' "$(node --input-type=module -e "
    import { renderSpec } from '$SA_REPO/scripts/site-audit/regression.mjs';
    process.stdout.write(renderSpec({ origin: 'http://127.0.0.1:9', pages: [], rate: 1, stubWrites: false, allowThirdParty: false, mask: [], maxDiffRatio: 0.01, generatedAt: 'now', out: '/tmp/x' }, false));
  " </dev/null)" > "$BATS_TEST_TMPDIR/spec.mjs"
  node --check "$BATS_TEST_TMPDIR/spec.mjs" </dev/null
}
