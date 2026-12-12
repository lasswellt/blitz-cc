#!/usr/bin/env bats
# Tests for scripts/site-audit/coverage.mjs (coverage matrix and the --check gate) and scripts/site-audit/regression.mjs
# (the generated Playwright suite). The state directories are built by hand, so no other collector is needed; only the
# end-to-end suite run starts the fixture server and a browser.
load '_helpers'
load '_site_audit'

ORIGIN="http://127.0.0.1:9"

setup() {
  command -v node >/dev/null || skip "node not installed"
  command -v jq >/dev/null || skip "jq not installed"
  ST="$BATS_TEST_TMPDIR/state-out"
}

teardown() { stop_site; }

# make_state <dir>: a complete audit state for $ORIGIN.
#   inventory: / and /about (200), /gone (404), /old (redirects to /about), /later (frontier, capped by crawl)
#   capture:   1440 and 390 x light and dark; /about has no dark support (gap per page)
#   sweep:     3 controls with outcomes (one skipped), plus a sweep gap
#   findings:  one finding whose evidence is a capture file
#   probe:     a gap for axe-core
make_state() {
  local d="$1" o="$ORIGIN" p w s
  mkdir -p "$d/state"
  for p in home about; do
    mkdir -p "$d/screenshots/full/$p"
    for w in 1440 390; do for s in light dark; do printf 'png' > "$d/screenshots/full/$p/$w-$s.png"; done; done
  done
  rm -f "$d/screenshots/full/about/"*-dark.png
  printf '{"url":"%s/","origin":"%s"}\n' "$o" "$o" > "$d/state/run.json"
  cat > "$d/state/pages.json" <<EOF
{"pages":[
  {"url":"$o/","status":200,"depth":0,"contentType":"text/html"},
  {"url":"$o/about","status":200,"depth":1,"contentType":"text/html; charset=utf-8"},
  {"url":"$o/gone","status":404,"depth":1},
  {"url":"$o/old","status":301,"redirectedTo":"$o/about","depth":1}],
 "frontier":["$o/later"],
 "swept":["$o/","$o/about"],
 "gaps":[
  {"item":"$o/later","reason":"max-pages cap reached","sub":"crawl"},
  {"item":"button:nth-of-type(2) (Remove item)","reason":"skipped:destructive:remove","sub":"sweep","page":"$o/"}]}
EOF
  node -e '
    const [o, file] = process.argv.slice(1);
    const shots = [];
    for (const [url, slug, schemes] of [[o + "/", "home", ["light", "dark"]], [o + "/about", "about", ["light"]]])
      for (const w of [1440, 390])
        for (const s of schemes) {
          const f = `screenshots/full/${slug}/${w}-${s}.png`;
          shots.push({ url, slug, viewport: w, width: w, scheme: s, file: f, path: f, short: false, captureShort: false });
        }
    const doc = {
      url: o + "/", origin: o, viewports: [1440, 390], schemes: ["light", "dark"], source: "pages.json",
      pages: [
        { url: o + "/", slug: "home", status: 200, dark: { supported: true, via: ["media-rule"] } },
        { url: o + "/about", slug: "about", status: 200, dark: { supported: false, via: [], reason: "no dark-scheme support detected" } },
      ],
      shots,
      gaps: [{ item: o + "/about dark", reason: "no dark-scheme support detected" }],
    };
    require("fs").writeFileSync(file, JSON.stringify(doc, null, 2));
  ' "$o" "$d/screenshots/index.json" </dev/null
  cat > "$d/state/interactions.jsonl" <<EOF
{"id":"I-0000a001","page":"$o/","selector":"a:nth-of-type(1)","name":"About us","kind":"link","outcome":"navigated:$o/about"}
{"id":"I-0000a002","page":"$o/","selector":"button:nth-of-type(2)","name":"Remove item","kind":"button","outcome":"skipped:destructive:remove"}
{"id":"I-0000a003","page":"$o/about","selector":"details:nth-of-type(1)","name":"More","kind":"summary","outcome":"expanded"}
EOF
  printf '{"tool":"probe","gaps":[{"item":"axe-core","reason":"axe-core not installed in the target project"}]}\n' > "$d/state/probe.json"
  printf '{"id":"F-12345678","check":"CONTRAST_TEXT","severity":"P2","evidence":[{"path":"screenshots/full/home/1440-light.png","probe":"ratio 3.1"}]}\n' > "$d/findings.jsonl"
}

# boundary: the coverage_boundary JSON from the last run's output.
boundary() {
  printf '%s\n' "$output" | sed -n '/^```json$/,/^```$/p' | sed '1d;$d'
}

@test "coverage: usage errors exit 2, --help exits 0" {
  run_sa coverage
  [ "$status" -eq 2 ]
  [[ "$output" == *"--out or --url is required"* ]]
  run_sa coverage --out "$ST" --viewports 1440,abc
  [ "$status" -eq 2 ]
  run_sa coverage --out "$ST" --schemes sepia
  [ "$status" -eq 2 ]
  run_sa coverage --out "$ST" --bogus
  [ "$status" -eq 2 ]
  run_sa coverage --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"--check"* ]]
}

@test "coverage --check: the full state passes, with the inventory as denominator" {
  make_state "$ST"
  run_sa coverage --out "$ST" --check
  [ "$status" -eq 0 ]
  [[ "$output" != *"VIOLATION"* ]]
  m="$ST/coverage-matrix.json"
  [ -f "$m" ]
  [ -f "$ST/coverage-matrix.md" ]
  [ -f "$ST/state/coverage.json" ]
  [ "$(jq '.pass' "$ST/state/coverage.json")" = "true" ]
  # 4 visited rows + 1 frontier URL; only / and /about are required.
  [ "$(jq '.denominator.pages' "$m")" -eq 5 ]
  [ "$(jq '.denominator.frontier' "$m")" -eq 1 ]
  [ "$(jq '.denominator.required' "$m")" -eq 2 ]
  [ "$(jq '.denominator.cells' "$m")" -eq 8 ]
  [ "$(jq '.summary.captures.captured' "$m")" -eq 6 ]
  [ "$(jq '.summary.captures.gap' "$m")" -eq 2 ]
  [ "$(jq -r --arg u "$ORIGIN/gone" '.pages[] | select(.url == $u) | .excluded' "$m")" = "HTTP 404" ]
  [ "$(jq -r --arg u "$ORIGIN/old" '.pages[] | select(.url == $u) | .excluded' "$m")" = "redirects to $ORIGIN/about" ]
  [ "$(jq -r --arg u "$ORIGIN/about" '.pages[] | select(.url == $u) | .captures[] | select(.scheme == "dark") | .status' "$m" | sort -u)" = "gap" ]
  [ "$(jq '.summary.controls.ok' "$m")" -eq 2 ]
  [ "$(jq '.summary.controls.skipped' "$m")" -eq 1 ]
  [ "$(jq '.summary.findings.withEvidence' "$m")" -eq 1 ]
  [ "$(jq '.violations | length' "$m")" -eq 0 ]
  # The printed coverage_boundary block parses and has the five buckets.
  b="$(boundary)"
  [ "$(printf '%s' "$b" | jq -r '.coverage_boundary | keys | join(",")')" = "checks_skipped,controls_skipped,lanes_not_run,not_testable_here,pages_capped" ]
  [ "$(printf '%s' "$b" | jq -r '.coverage_boundary.pages_capped[0].item')" = "$ORIGIN/later" ]
  [ "$(printf '%s' "$b" | jq -r '.coverage_boundary.not_testable_here[0].item')" = "axe-core" ]
  [ "$(printf '%s' "$b" | jq '.coverage_boundary.controls_skipped | length')" -eq 1 ]
  [ "$(printf '%s' "$b" | jq -r '.coverage_boundary.controls_skipped[0].item')" = "$ORIGIN/ button:nth-of-type(2) (Remove item)" ]
  [ "$(printf '%s' "$b" | jq -r '.coverage_boundary.checks_skipped[] | select(.item == "'"$ORIGIN"'/about dark") | .reason')" = "no dark-scheme support detected" ]
  [ "$(printf '%s' "$b" | jq -r '[.coverage_boundary.lanes_not_run[].item] | join(",")')" = "fingerprint,vitals,seo,sheet,regression" ]
  # The Markdown carries the gate verdict, the matrix and the same block.
  grep -q 'Gate: \*\*PASS\*\*' "$ST/coverage-matrix.md"
  grep -q '"coverage_boundary"' "$ST/coverage-matrix.md"
  grep -q "| $ORIGIN/about | ok | gap | ok | gap |" "$ST/coverage-matrix.md"
}

@test "coverage --check: deleting one outcome exits 4 and names the control" {
  make_state "$ST"
  jq -c 'if .id == "I-0000a003" then del(.outcome) else . end' "$ST/state/interactions.jsonl" > "$ST/i.tmp"
  mv "$ST/i.tmp" "$ST/state/interactions.jsonl"
  run_sa coverage --out "$ST" --check
  [ "$status" -eq 4 ]
  [[ "$output" == *"VIOLATION control-without-outcome: I-0000a003 details:nth-of-type(1) (More) on $ORIGIN/about"* ]]
  [[ "$output" == *"gate failed, 1 violation(s)"* ]]
  [ "$(jq -r '.violations[0].kind' "$ST/coverage-matrix.json")" = "control-without-outcome" ]
  grep -q 'Gate: \*\*FAIL\*\*' "$ST/coverage-matrix.md"
  # An outcome outside the contract vocabulary fails the same way.
  make_state "$ST"
  sed -i 's/"outcome":"expanded"/"outcome":"clicked"/' "$ST/state/interactions.jsonl"
  run_sa coverage --out "$ST" --check
  [ "$status" -eq 4 ]
  [[ "$output" == *"outcome 'clicked' is not in the contract vocabulary"* ]]
  # Without --check the matrix is still written and the exit is 0.
  run_sa coverage --out "$ST"
  [ "$status" -eq 0 ]
  [[ "$output" == *"VIOLATION control-without-outcome"* ]]
}

@test "coverage --check: a gap without a reason exits 4, in any state file" {
  make_state "$ST"
  jq '.gaps += [{"item":"lane vitals"}]' "$ST/state/probe.json" > "$ST/g.tmp"
  mv "$ST/g.tmp" "$ST/state/probe.json"
  run_sa coverage --out "$ST" --check
  [ "$status" -eq 4 ]
  [[ "$output" == *"VIOLATION gap-without-reason: state/probe.json: lane vitals (gap has no reason)"* ]]
  make_state "$ST"
  jq '.gaps[0].reason = "   "' "$ST/screenshots/index.json" > "$ST/g.tmp"
  mv "$ST/g.tmp" "$ST/screenshots/index.json"
  run_sa coverage --out "$ST" --check
  [ "$status" -eq 4 ]
  [[ "$output" == *"VIOLATION gap-without-reason: screenshots/index.json: $ORIGIN/about dark"* ]]
  # The /about dark cells lost their excuse too.
  [[ "$output" == *"VIOLATION capture-missing: $ORIGIN/about @1440 dark"* ]]
}

@test "coverage --check: missing captures, capture files and finding evidence each fail" {
  make_state "$ST"
  jq --arg u "$ORIGIN/" '.shots |= map(select(.url != $u or .width != 390 or .scheme != "dark"))' "$ST/screenshots/index.json" > "$ST/x.tmp"
  mv "$ST/x.tmp" "$ST/screenshots/index.json"
  rm "$ST/screenshots/full/about/1440-light.png"
  printf '{"id":"F-87654321","check":"PAGE_HSCROLL","evidence":[{"path":"screenshots/crops/nowhere.png"}]}\n{"id":"F-00000001","check":"VISION","evidence":[]}\n' >> "$ST/findings.jsonl"
  run_sa coverage --out "$ST" --check
  [ "$status" -eq 4 ]
  [[ "$output" == *"VIOLATION capture-missing: $ORIGIN/ @390 dark (no shot and no gap)"* ]]
  [[ "$output" == *"VIOLATION capture-file-missing: $ORIGIN/about @1440 light"* ]]
  [[ "$output" == *"VIOLATION finding-evidence-missing: F-87654321 (screenshots/crops/nowhere.png does not exist)"* ]]
  [[ "$output" == *"VIOLATION finding-without-evidence: F-00000001"* ]]
  [ "$(jq '.violations | length' "$ST/coverage-matrix.json")" -eq 4 ]
  # A gap with a reason excuses the missing cell.
  jq --arg i "$ORIGIN/ @390 dark" '.gaps += [{"item":$i,"reason":"capture failed: target closed"}]' "$ST/screenshots/index.json" > "$ST/x.tmp"
  mv "$ST/x.tmp" "$ST/screenshots/index.json"
  run_sa coverage --out "$ST" --check
  [ "$status" -eq 4 ]
  [[ "$output" != *"capture-missing"* ]]
}

@test "coverage --check: uncovered frontier, unswept page and missing lanes fail" {
  make_state "$ST"
  jq --arg u "$ORIGIN/new" --arg a "$ORIGIN/about" '.frontier += [$u] | .swept -= [$a]' "$ST/state/pages.json" > "$ST/p.tmp"
  mv "$ST/p.tmp" "$ST/state/pages.json"
  grep -v I-0000a003 "$ST/state/interactions.jsonl" > "$ST/i.tmp"
  mv "$ST/i.tmp" "$ST/state/interactions.jsonl"
  run_sa coverage --out "$ST" --check
  [ "$status" -eq 4 ]
  [[ "$output" == *"VIOLATION page-not-visited: $ORIGIN/new"* ]]
  [[ "$output" == *"VIOLATION page-not-swept: $ORIGIN/about"* ]]
  # No inventory at all.
  rm -rf "$ST"
  mkdir -p "$ST"
  run_sa coverage --out "$ST" --check --url "$ORIGIN/"
  [ "$status" -eq 4 ]
  [[ "$output" == *"VIOLATION inventory-missing: state/pages.json"* ]]
  [[ "$output" == *"VIOLATION lane-not-run: sweep"* ]]
  [[ "$output" == *"VIOLATION lane-not-run: capture"* ]]
  # A required lane excused by a gap with a reason is not a violation.
  make_state "$ST"
  rm "$ST/state/interactions.jsonl"
  jq '.swept = null' "$ST/state/pages.json" > "$ST/p.tmp"
  mv "$ST/p.tmp" "$ST/state/pages.json"
  printf '{"gaps":[{"item":"lane sweep","reason":"interaction sweep not run: --lanes excluded it"}]}\n' > "$ST/state/gaps.json"
  run_sa coverage --out "$ST" --check
  [ "$status" -eq 0 ]
  [ "$(boundary | jq -r '.coverage_boundary.lanes_not_run[] | select(.item == "sweep") | .reason')" = "interaction sweep not run: --lanes excluded it" ]
}

@test "coverage --check: a viewport-fallback shot with an error is a short capture, an error without a file is missing" {
  make_state "$ST"
  jq --arg u "$ORIGIN/" '.shots |= map(if .url == $u and .width == 1440 and .scheme == "light"
    then . + {short: true, captureShort: true, mode: "viewport-fallback", error: "Protocol error: page too large"} else . end)' \
    "$ST/screenshots/index.json" > "$ST/x.tmp"
  mv "$ST/x.tmp" "$ST/screenshots/index.json"
  run_sa coverage --out "$ST" --check
  [ "$status" -eq 0 ]
  [[ "$output" != *"capture-missing"* ]]
  jq -e --arg u "$ORIGIN/" '.pages[] | select(.url == $u) | .captures[] | select(.viewport == 1440 and .scheme == "light")
    | .status == "short" and (.reason | test("page too large"))' "$ST/coverage-matrix.json"
  # The same error with no file on disk is a missing capture.
  rm "$ST/screenshots/full/home/1440-light.png"
  : > "$ST/findings.jsonl"
  run_sa coverage --out "$ST" --check
  [ "$status" -eq 4 ]
  [[ "$output" == *"VIOLATION capture-missing: $ORIGIN/ @1440 light (capture failed (Protocol error: page too large)"* ]]
}

@test "coverage --check: crawl's empty swept list does not count as a sweep, so a lane sweep gap excuses every page" {
  make_state "$ST"
  rm "$ST/state/interactions.jsonl"
  jq '.swept = [] | .gaps |= map(select(.sub != "sweep"))' "$ST/state/pages.json" > "$ST/p.tmp"
  mv "$ST/p.tmp" "$ST/state/pages.json"
  run_sa coverage --out "$ST" --check
  [ "$status" -eq 4 ]
  [[ "$output" == *"VIOLATION lane-not-run: sweep"* ]]
  [[ "$output" != *"page-not-swept"* ]]
  printf '{"gaps":[{"item":"lane sweep","reason":"user chose not to run sweep"}]}\n' > "$ST/state/gaps.json"
  run_sa coverage --out "$ST" --check
  [ "$status" -eq 0 ]
  [ "$(boundary | jq -r '.coverage_boundary.lanes_not_run[] | select(.item == "sweep") | .reason')" = "user chose not to run sweep" ]
  # A sweep block in run.json shows sweep ran (all its pages failed): unswept pages are violations again.
  jq '.sweep = {round: 1, pages: 0, failed: 2}' "$ST/state/run.json" > "$ST/r.tmp"
  mv "$ST/r.tmp" "$ST/state/run.json"
  rm "$ST/state/gaps.json"
  run_sa coverage --out "$ST" --check
  [ "$status" -eq 4 ]
  [[ "$output" == *"VIOLATION page-not-swept: $ORIGIN/"* ]]
  [[ "$output" != *"lane-not-run: sweep"* ]]
}

@test "coverage --check: an unreadable state file fails the gate instead of crashing" {
  make_state "$ST"
  printf '{"gaps": [' > "$ST/state/seo.json"
  run_sa coverage --out "$ST" --check
  [ "$status" -eq 4 ]
  [[ "$output" == *"UNREADABLE"*"seo.json"* ]]
}

@test "regression: the spec covers every captured page x viewport x scheme and parses" {
  make_state "$ST"
  run_sa regression --out "$ST" --rate 1 --mask '.clock,#ticker'
  [ "$status" -eq 0 ]
  r="$ST/regression"
  for f in playwright.config.ts site.spec.ts site.spec.mjs README.md; do [ -s "$r/$f" ]; done
  run node --check "$r/site.spec.mjs"
  [ "$status" -eq 0 ]
  # Every page with captures is listed, with exactly its captured cells.
  node -e '
    const fs = require("fs");
    const src = fs.readFileSync(process.argv[1], "utf8");
    const pages = JSON.parse(src.match(/const PAGES = (\[[\s\S]*?\n\]);/)[1]);
    const got = pages.map((p) => p.path + ":" + p.cells.map((c) => c.width + c.scheme).join(",")).join(" ");
    const want = "/:1440dark,1440light,390dark,390light /about:1440light,390light";
    if (got !== want) { console.error("got " + got); process.exit(1); }
  ' "$r/site.spec.mjs" </dev/null
  grep -q "toHaveScreenshot" "$r/site.spec.ts"
  grep -q "const ORIGIN = \"$ORIGIN\";" "$r/site.spec.ts"
  grep -q 'SAFE_METHODS = new Set(\["GET","HEAD","OPTIONS"\])' "$r/site.spec.ts"
  grep -q 'MASK_SELECTORS: string\[\] = \[".clock","#ticker"\]' "$r/site.spec.ts"
  grep -q 'SITE_AUDIT_RATE ?? 1)' "$r/playwright.config.ts"
  grep -q 'npx --no-install playwright test --update-snapshots' "$r/README.md"
  # The .mjs twin is the .ts spec without its annotations.
  ! grep -q 'import type' "$r/site.spec.mjs"
  # Cells left out are gaps with reasons.
  s="$ST/state/regression.json"
  [ "$(jq '.tests' "$s")" -eq 6 ]
  [ "$(jq -r --arg i "$ORIGIN/about @390 dark" '.gaps[] | select(.item == $i) | .reason' "$s")" = "not in the regression suite: no dark-scheme support (no dark-scheme support detected)" ]
  # Coverage now sees the regression lane.
  run_sa coverage --out "$ST" --check
  [ "$status" -eq 0 ]
  [ "$(boundary | jq '[.coverage_boundary.lanes_not_run[] | select(.item == "regression")] | length')" -eq 0 ]
}

@test "regression: falls back to pages.json, then --url; exits 4 with nothing to cover" {
  make_state "$ST"
  rm "$ST/screenshots/index.json"
  run_sa regression --out "$ST" --viewports 768 --schemes light
  [ "$status" -eq 0 ]
  [ "$(jq -r '.source' "$ST/state/regression.json")" = "state/pages.json" ]
  [ "$(jq -r '[.pages[].path] | join(" ")' "$ST/state/regression.json")" = "/ /about" ]
  [ "$(jq -r --arg u "$ORIGIN/gone" '.gaps[] | select(.item == $u) | .reason' "$ST/state/regression.json")" = "not in the regression suite: HTTP 404" ]
  run node --check "$ST/regression/site.spec.mjs"
  [ "$status" -eq 0 ]
  mkdir -p "$BATS_TEST_TMPDIR/only-url"
  run_sa regression --out "$BATS_TEST_TMPDIR/only-url" --url "$ORIGIN/start?b=2&a=1"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.pages[0].path' "$BATS_TEST_TMPDIR/only-url/state/regression.json")" = "/start?a=1&b=2" ]
  run_sa regression --out "$BATS_TEST_TMPDIR/empty"
  [ "$status" -eq 4 ]
  [ "$(jq -r '.gaps[-1].item' "$BATS_TEST_TMPDIR/empty/state/regression.json")" = "lane regression" ]
  run_sa regression --out "$ST" --max-diff-ratio 2
  [ "$status" -eq 2 ]
  run_sa regression --out "$ST" --mask ' , '
  [ "$status" -eq 2 ]
}

@test "regression: the TypeScript spec and config type-check (strict)" {
  tsc="$(node -p "require.resolve('typescript/bin/tsc')" 2>/dev/null </dev/null)" || skip "typescript not resolvable"
  pwt="$(node -p "require.resolve('playwright/test')" 2>/dev/null </dev/null)" || skip "playwright/test not resolvable"
  types="$(dirname "$(dirname "$tsc")")/../@types"
  [ -d "$types/node" ] || skip "@types/node not installed next to typescript"
  make_state "$ST"
  run_sa regression --out "$ST"
  [ "$status" -eq 0 ]
  cat > "$ST/regression/tsconfig.json" <<EOF
{"compilerOptions":{"noEmit":true,"strict":true,"target":"es2022","module":"esnext","moduleResolution":"bundler",
 "skipLibCheck":true,"lib":["es2022","dom"],"types":["node"],"typeRoots":["$types"],
 "paths":{"@playwright/test":["${pwt%.js}"]}},"files":["site.spec.ts","playwright.config.ts"]}
EOF
  run node "$tsc" -p "$ST/regression/tsconfig.json"
  [ "$status" -eq 0 ]
}

@test "regression: the generated suite records baselines, passes, catches a change and never writes" {
  sa_require_browser
  pwt="$(node -p "require.resolve('playwright/test')" 2>/dev/null </dev/null)" || skip "playwright/test not resolvable"
  cli="$(dirname "$pwt")/cli.js"
  [ -f "$cli" ] || skip "playwright cli not found"
  start_site
  # The suite imports @playwright/test; point it at the available runner.
  mkdir -p "$BATS_TEST_TMPDIR/node_modules/@playwright/test"
  printf '{"name":"@playwright/test","main":"index.js"}\n' > "$BATS_TEST_TMPDIR/node_modules/@playwright/test/package.json"
  printf 'module.exports = require(%s);\n' "$(node -p 'JSON.stringify(process.argv[1])' "$pwt" </dev/null)" > "$BATS_TEST_TMPDIR/node_modules/@playwright/test/index.js"
  mkdir -p "$SA_OUT/state"
  printf '{"pages":[{"url":"%s/","status":200,"depth":0},{"url":"%s/write-blocker","status":200,"depth":1}],"frontier":[],"gaps":[]}\n' "$SITE_URL" "$SITE_URL" > "$SA_OUT/state/pages.json"
  run_sa regression --out "$SA_OUT" --url "$SITE_URL/" --viewports 390 --schemes light,dark --rate 0
  [ "$status" -eq 0 ]
  cd "$SA_OUT/regression"
  run timeout 300 node "$cli" test --update-snapshots --reporter=line </dev/null
  [ "$status" -eq 0 ]
  [ "$(find __screenshots__ -name '*.png' | wc -l | tr -d ' ')" -eq 4 ]
  run timeout 300 node "$cli" test --reporter=line </dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *"4 passed"* ]]
  # A changed page fails: swap two baselines.
  base="$(find __screenshots__ -path '*/home/390-light.png')"
  other="$(find __screenshots__ -path '*/write-blocker/390-light.png')"
  cp "$other" "$base"
  run timeout 300 node "$cli" test --reporter=line </dev/null
  [ "$status" -ne 0 ]
  [[ "$output" == *"home @390 light"* ]]
  # The write-blocker page sent a POST, a PUT and a beacon on every load; none reached the server.
  [ "$(sa_writes)" -eq 0 ]
}
