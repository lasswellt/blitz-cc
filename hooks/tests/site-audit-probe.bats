#!/usr/bin/env bats
# Tests for scripts/site-audit/probe.mjs (and its helper module a11y.mjs) against the fixture site:
# every <section data-expect="CODE"> of site/defects/ is reported inside that section, the page-level codes listed
# in body[data-expect-page] of site/defects/a11y/ and site/defects/empty/ are reported, site/clean/ yields no row
# (common marketing patterns each detector must not misread), site/clean/delegated.html turns a delegated click
# handler and a blocked analytics global into gaps instead of rows,
# HTTP_ERROR and REDIRECT, row schema and evidence paths, gaps, the axe-missing path ("axe: not run"), a stubbed
# node_modules/axe-core picked up from the current directory, --resume, usage errors, and zero writes.
load '_helpers'
load '_site_audit'

# One full probe run shared by the read-only tests (about a minute): pages.json lists the clean page, the defects
# pages, a 404 and a redirect; both schemes at 1440 and 390 px.
setup_file() {
  command -v node >/dev/null || skip "node not installed"
  command -v jq >/dev/null || skip "jq not installed"
  local rc=0
  node "$SA_REPO/scripts/site-audit/doctor.mjs" >/dev/null 2>&1 </dev/null || rc=$?
  [ "$rc" -eq 3 ] && skip "Playwright or Chromium unavailable"
  BATS_TEST_TMPDIR="$BATS_FILE_TMPDIR" start_site
  export PROBE_OUT="$BATS_FILE_TMPDIR/probe-out"
  mkdir -p "$PROBE_OUT/state"
  jq -n --arg u "$SITE_URL" '{pages: [
      {url: ($u + "/clean"), status: 200, depth: 1},
      {url: ($u + "/defects"), status: 200, depth: 1},
      {url: ($u + "/defects/a11y"), status: 200, depth: 2},
      {url: ($u + "/defects/empty"), status: 200, depth: 2},
      {url: ($u + "/status/404"), status: 404, depth: 2},
      {url: ($u + "/redirect?to=/clean"), status: 200, depth: 2}
    ], frontier: [], gaps: []}' > "$PROBE_OUT/state/pages.json"
  # Run from an empty directory so axe-core cannot resolve (the built-in path).
  mkdir -p "$BATS_FILE_TMPDIR/noaxe"
  export PROBE_RC=0
  (cd "$BATS_FILE_TMPDIR/noaxe" && bash "$SA_SCRIPT" probe --url "$SITE_URL/" --out "$PROBE_OUT" --rate 0 \
    > "$BATS_FILE_TMPDIR/probe.stdout" 2> "$BATS_FILE_TMPDIR/probe.stderr" </dev/null) || PROBE_RC=$?
  echo "$PROBE_RC" > "$BATS_FILE_TMPDIR/probe.rc"
}

teardown_file() { stop_site; }

setup() {
  command -v node >/dev/null || skip "node not installed"
  command -v jq >/dev/null || skip "jq not installed"
}

# expect_check <page dir under site/> <page url>: node check that the page's expected codes are reported.
# Sections (data-expect on an element with an id) must have a row whose selector is anchored in that section;
# body[data-expect-page] codes need any row for the page.
expect_check() {
  node --input-type=module -e '
    import fs from "node:fs";
    const [html, rowsFile, url] = process.argv.slice(1);
    const src = fs.readFileSync(html, "utf8");
    const rows = fs.readFileSync(rowsFile, "utf8").split("\n").filter(Boolean).map((l) => JSON.parse(l)).filter((r) => r.url === url);
    const missing = [];
    let n = 0;
    for (const m of src.matchAll(/<section id="([^"]+)" data-expect="([A-Z0-9_]+)"/g)) {
      n += 1;
      if (!rows.some((r) => r.code === m[2] && r.selector.startsWith(`#${m[1]}`))) missing.push(`${m[2]} in #${m[1]}`);
    }
    const page = /data-expect-page="([^"]+)"/.exec(src);
    for (const code of page ? page[1].split(/\s+/) : []) {
      n += 1;
      if (!rows.some((r) => r.code === code)) missing.push(`${code} (page)`);
    }
    if (!n) { console.error("no expectations found in " + html); process.exit(1); }
    if (missing.length) { console.error("missing: " + missing.join(", ")); process.exit(1); }
    console.log(`${n} expectations met`);
  ' "$SA_FIXTURE/site/$1/index.html" "$PROBE_OUT/state/probes.jsonl" "$2" </dev/null
}

@test "probe: the shared run exits 0, prints a summary and sends no write to the server" {
  [ "$(cat "$BATS_FILE_TMPDIR/probe.rc")" -eq 0 ] || { cat "$BATS_FILE_TMPDIR/probe.stderr"; false; }
  jq -e '.tool == "probe" and .pages == 6 and (.axe | startswith("not run"))' "$BATS_FILE_TMPDIR/probe.stdout"
  [ "$(sa_writes)" -eq 0 ]
}

@test "probe: every data-expect section of the defects page is reported inside its section" {
  run expect_check defects "$SITE_URL/defects"
  echo "$output"
  [ "$status" -eq 0 ]
  # The fixture plants one section per DOM probe; guard against the fixture shrinking unnoticed.
  [ "$(grep -c 'data-expect="' "$SA_FIXTURE/site/defects/index.html")" -ge 25 ]
}

@test "probe: page-level and accessibility codes are reported for their fixture pages" {
  run expect_check defects/a11y "$SITE_URL/defects/a11y"
  echo "$output"
  [ "$status" -eq 0 ]
  run expect_check defects/empty "$SITE_URL/defects/empty"
  echo "$output"
  [ "$status" -eq 0 ]
}

@test "probe: the clean page yields zero findings in both schemes and widths" {
  run jq -s --arg u "$SITE_URL/clean" '[.[] | select(.url == $u)] | length' "$PROBE_OUT/state/probes.jsonl"
  [ "$status" -eq 0 ]
  [ "$output" -eq 0 ] || jq -c --arg u "$SITE_URL/clean" 'select(.url == $u) | {code, viewport, scheme, selector, detail}' "$PROBE_OUT/state/probes.jsonl"
  [ "$output" -eq 0 ]
  # The clean page was really exercised: four runs, its dialog tested, reflow checked.
  jq -e --arg u "$SITE_URL/clean" '.pages[] | select(.url == $u) | (.runs | length) == 4 and .a11y.dialogsTested == 1 and .zoom == "passes"' "$PROBE_OUT/state/probe.json"
}

@test "probe: the clean page still carries the false-positive patterns its zero-row floor depends on" {
  local page="$SA_FIXTURE/site/clean/index.html" pat
  # One marker per pattern: sibling scrim, ::before scrim, hard-stop gradient, negative-margin avatar stack,
  # stretched link, transitioned focus style, margin-left:auto nav item, overflow-x:hidden bleed, titled ellipsis,
  # masked excerpt, sr-only text, placeholder field, fixed banner, cover image, and copy that looks like raw values.
  for pat in 'class="promo-scrim"' '.quote-band::before' '#ffffff 50%, #0b1d3a 50%' 'img + img { margin-left: -12px; }' \
    '.card-link::after { content: ""; position: absolute; inset: 0; }' '.subscribe { transition:' '.nav-cta { margin-left: auto; }' \
    'overflow-x: hidden' 'class="bleed"' 'title="How one design team' 'mask-image: linear-gradient' 'class="visually-hidden"' \
    'placeholder="name@company.com"' '.cookie { position: fixed;' 'class="hero-img"' '>Infinity<' '>TBD<' '>1800123456<'; do
    grep -qF -- "$pat" "$page" || { echo "clean fixture lost: $pat"; false; }
  done
}

@test "probe: a delegated click handler and a blocked analytics global become gaps, not rows" {
  local out="$BATS_TEST_TMPDIR/deleg"
  run bash -c "cd '$BATS_TEST_TMPDIR' && bash '$SA_SCRIPT' probe --url '$SITE_URL/clean/delegated.html' --out '$out' --rate 0 --viewports 1440 --schemes light --zoom-pages 0 </dev/null"
  echo "$output"
  [ "$status" -eq 0 ]
  local u="$SITE_URL/clean/delegated.html"
  # No row at all: probes.jsonl is absent or holds nothing for this page.
  if [ -s "$out/state/probes.jsonl" ]; then
    jq -c '{code, selector, detail}' "$out/state/probes.jsonl"
    jq -e -s --arg u "$u" 'map(select(.url == $u)) | length == 0' "$out/state/probes.jsonl"
  fi
  jq -e --arg u "$u" '.gaps | any(.item == ($u + " @1440 light DEAD_AFFORDANCE") and (.reason | test("^3 pointer-cursor candidates not reported: .*delegation")))' "$out/state/probe.json"
  jq -e --arg u "$u" '.gaps | any(.item == ($u + " console") and (.reason | test("blocked analytics host.*--allow-third-party.*reading .page.")))' "$out/state/probe.json"
  # The block that caused the error is on record, and nothing was written to the server.
  jq -e '.thirdPartyBlocked["segment.com"] >= 1' "$out/state/run.json"
  [ "$(sa_writes)" -eq 0 ]
}

@test "probe: HTTP_ERROR for a 404 page and REDIRECT for a redirecting page, each with a gap or evidence" {
  jq -e -s --arg u "$SITE_URL/status/404" 'map(select(.url == $u and .code == "HTTP_ERROR")) | length == 1' "$PROBE_OUT/state/probes.jsonl"
  jq -e --arg u "$SITE_URL/status/404" '.gaps | any(.item == $u and (.reason | test("HTTP 404")))' "$PROBE_OUT/state/probe.json"
  jq -e -s 'map(select(.code == "REDIRECT" and (.url | test("/redirect\\?to=")) and (.detail | test("/clean$")))) | length == 1' "$PROBE_OUT/state/probes.jsonl"
}

@test "probe: rows follow the contract and every evidence path exists" {
  run node --input-type=module -e '
    import fs from "node:fs";
    import path from "node:path";
    const [out, registry] = process.argv.slice(1);
    const reg = new Map(JSON.parse(fs.readFileSync(registry, "utf8")).map((r) => [r.code, r]));
    const rows = fs.readFileSync(path.join(out, "state/probes.jsonl"), "utf8").split("\n").filter(Boolean).map((l) => JSON.parse(l));
    const bad = [];
    for (const r of rows) {
      const e = reg.get(r.code);
      if (!e) { bad.push(`unknown code ${r.code}`); continue; }
      if (!/^F-[0-9a-f]{8}$/.test(r.id)) bad.push(`id ${r.id}`);
      if (r.class !== e.class || !/^P[0-3]$/.test(r.severity)) bad.push(`class/severity ${r.code}`);
      if (r.code !== "AXE_VIOLATION" && r.severity !== e.severity) bad.push(`severity ${r.code}`);
      for (const k of ["url", "selector", "detail", "at"]) if (typeof r[k] !== "string" || !r[k]) bad.push(`${k} on ${r.code}`);
      if (!(r.viewport === null || Number.isInteger(r.viewport))) bad.push(`viewport ${r.code}`);
      if (!(r.scheme === null || r.scheme === "light" || r.scheme === "dark")) bad.push(`scheme ${r.code}`);
      if (r.source !== "probe" || !("crop" in r) || !("rect" in r)) bad.push(`shape ${r.code}`);
      if (!Array.isArray(r.evidence) || !r.evidence.length) bad.push(`no evidence ${r.code}`);
      for (const p of r.evidence ?? []) if (!fs.existsSync(path.join(out, p))) bad.push(`missing ${p}`);
      if (r.crop && !r.evidence.includes(r.crop)) bad.push(`crop not in evidence ${r.code}`);
    }
    if (!rows.length) bad.push("no rows");
    if (bad.length) { console.error(bad.slice(0, 20).join("\n")); process.exit(1); }
    console.log(`${rows.length} rows ok`);
  ' "$PROBE_OUT" "$SA_REPO/scripts/site-audit/registry.json" </dev/null
  echo "$output"
  [ "$status" -eq 0 ]
  # Element rows carry a crop.
  jq -e -s 'map(select(.code == "CONTRAST_TEXT")) | all(.crop != null)' "$PROBE_OUT/state/probes.jsonl"
}

@test "probe: without axe-core the engine is builtin, the report says axe: not run, and a gap names the reason" {
  jq -e '.axe.engine == "builtin" and .axe.status == "not run" and .axe.runs == 0' "$PROBE_OUT/state/probe.json"
  jq -e '.gaps | any(.item == "axe-core" and (.reason | test("not installed")))' "$PROBE_OUT/state/probe.json"
  ! jq -e -s 'map(select(.code == "AXE_VIOLATION")) | length > 0' "$PROBE_OUT/state/probes.jsonl"
}

@test "probe: the summary names the state file by its absolute path when --out is outside the working directory" {
  jq -e --arg f "$PROBE_OUT/state/probe.json" '.state == $f' "$BATS_FILE_TMPDIR/probe.stdout"
}

@test "probe: reflow is checked on --zoom-pages pages only and the rest are gaps with a reason" {
  jq -e --arg u "$SITE_URL/defects/empty" '.gaps | any(.item == ($u + " zoom reflow") and (.reason | test("--zoom-pages 3")))' "$PROBE_OUT/state/probe.json"
  jq -e '.gaps | all(.item != null and .item != "" and .reason != null and .reason != "")' "$PROBE_OUT/state/probe.json"
}

@test "probe: --resume skips finished units and keeps the rows" {
  local before after
  before=$(wc -l < "$PROBE_OUT/state/probes.jsonl")
  run bash -c "cd '$BATS_FILE_TMPDIR/noaxe' && bash '$SA_SCRIPT' probe --url '$SITE_URL/' --out '$PROBE_OUT' --rate 0 --resume </dev/null"
  [ "$status" -eq 0 ]
  after=$(wc -l < "$PROBE_OUT/state/probes.jsonl")
  [ "$before" -eq "$after" ]
  jq -e '.done | length == 12' "$PROBE_OUT/state/probe.json"
}

@test "probe: the re-run form the site-audit prompts prescribe leaves the main evidence untouched" {
  # The lens, refuter and critic prompts (workflows/site-audit.js SAFETY) name this exact command shape.
  local form
  form="$(grep -o 'probe --url <page url> --out ${OUT}/refutations/rerun-<finding id> --max-pages 1 --viewports <width>' "$SA_REPO/workflows/site-audit.js")"
  [ -n "$form" ]
  ! grep -q 'probe --pages <path>' "$SA_REPO/workflows/site-audit.js"
  local rows crops cmd scratch="$PROBE_OUT/refutations/rerun-T-1"
  rows="$(cksum < "$PROBE_OUT/state/probes.jsonl")"
  crops="$(cd "$PROBE_OUT/screenshots/probe" && find . -type f | sort | cksum)"
  cmd="${form//<page url>/$SITE_URL/clean}"
  cmd="${cmd//\$\{OUT\}/$PROBE_OUT}"
  cmd="${cmd//<finding id>/T-1}"
  cmd="${cmd//<width>/1440}"
  run bash -c "cd '$BATS_FILE_TMPDIR/noaxe' && bash '$SA_SCRIPT' $cmd --schemes light --zoom-pages 0 --rate 0 </dev/null"
  local rc="$status" scope
  scope="$(jq -c '{source, pages: [.pages[].url]}' "$scratch/state/probe.json" 2>/dev/null || true)"
  rm -rf "$PROBE_OUT/refutations"  # the shared run's other tests expect no extra directories
  [ "$rc" -eq 0 ]
  # Only the one URL was probed, into the scratch root; the main rows and crops are byte-for-byte the same.
  [ "$scope" = "{\"source\":\"url\",\"pages\":[\"$SITE_URL/clean\"]}" ]
  [ "$(cksum < "$PROBE_OUT/state/probes.jsonl")" = "$rows" ]
  [ "$(cd "$PROBE_OUT/screenshots/probe" && find . -type f | sort | cksum)" = "$crops" ]
  [ "$(sa_writes)" -eq 0 ]
}

@test "probe: a stubbed node_modules/axe-core in the current directory is injected and its violation reported" {
  local proj="$BATS_TEST_TMPDIR/proj" out="$BATS_TEST_TMPDIR/axe-out"
  mkdir -p "$proj/node_modules/axe-core"
  printf '{"name":"axe-core","version":"0.0.0-stub"}\n' > "$proj/node_modules/axe-core/package.json"
  cat > "$proj/node_modules/axe-core/axe.min.js" <<'EOF'
window.axe = {
  version: '0.0.0-stub',
  run: async () => ({
    violations: [{ id: 'stub-rule', impact: 'serious', help: 'Stub violation', helpUrl: '', nodes: [{ target: ['h1'], failureSummary: 'Fix the stub' }] }],
    incomplete: []
  })
};
EOF
  run bash -c "cd '$proj' && bash '$SA_SCRIPT' probe --url '$SITE_URL/clean' --out '$out' --rate 0 --viewports 1440 --schemes light --zoom-pages 0 </dev/null"
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *'ran (axe-core 0.0.0-stub)'* ]]
  jq -e '.axe.engine == "axe-core" and .axe.status == "ran" and .axe.version == "0.0.0-stub" and .axe.runs == 1' "$out/state/probe.json"
  jq -e -s 'map(select(.code == "AXE_VIOLATION")) | length == 1 and .[0].selector == "h1" and .[0].severity == "P1" and (.[0].detail | test("^stub-rule \\(serious\\)"))' "$out/state/probes.jsonl"
  jq -e '.gaps | any(.item | endswith("zoom reflow"))' "$out/state/probe.json"
  [ "$(sa_writes)" -eq 0 ]
}

@test "probe: a fresh run replaces its own rows and keeps rows written by other collectors" {
  local out="$BATS_TEST_TMPDIR/keep"
  mkdir -p "$out/state"
  printf '%s\n' '{"id":"F-00000000","code":"CAPTURE_SHORT","severity":"P3","class":"page","url":"http://x/","viewport":1440,"scheme":"light","selector":"html","detail":"other collector","rect":null,"evidence":[],"at":"t"}' \
    '{"id":"F-11111111","code":"TXT_TEMPLATE","severity":"P1","class":"dom","url":"http://x/","viewport":1440,"scheme":"light","selector":"p","detail":"stale","rect":null,"evidence":[],"source":"probe","at":"t"}' \
    > "$out/state/probes.jsonl"
  run bash -c "cd '$BATS_TEST_TMPDIR' && bash '$SA_SCRIPT' probe --url '$SITE_URL/clean' --out '$out' --rate 0 --viewports 1440 --schemes light --zoom-pages 0 </dev/null"
  [ "$status" -eq 0 ]
  jq -e -s 'map(select(.detail == "other collector")) | length == 1' "$out/state/probes.jsonl"
  jq -e -s 'map(select(.detail == "stale")) | length == 0' "$out/state/probes.jsonl"
}

@test "probe: usage errors exit 2 and --help exits 0" {
  run_sa probe --url "http://127.0.0.1:9/" --out "$BATS_TEST_TMPDIR/o" --viewports 1440,wide
  [ "$status" -eq 2 ]
  run_sa probe --url "http://127.0.0.1:9/" --out "$BATS_TEST_TMPDIR/o" --schemes sepia
  [ "$status" -eq 2 ]
  run_sa probe --url "http://127.0.0.1:9/" --out "$BATS_TEST_TMPDIR/o" --zoom-pages -1
  [ "$status" -eq 2 ]
  run_sa probe --url "http://127.0.0.1:9/" --out "$BATS_TEST_TMPDIR/o" --max-rows 0
  [ "$status" -eq 2 ]
  run_sa probe --url "http://127.0.0.1:9/" --out "$BATS_TEST_TMPDIR/o" --bogus
  [ "$status" -eq 2 ]
  run_sa probe --out "$BATS_TEST_TMPDIR/o"
  [ "$status" -eq 2 ]
  run_sa probe --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"--zoom-pages"* ]]
}

@test "probe: exits 4 when no page can be loaded" {
  run_sa probe --url "http://127.0.0.1:9/" --out "$BATS_TEST_TMPDIR/down" --rate 0 --viewports 1440 --schemes light
  [ "$status" -eq 4 ]
}
