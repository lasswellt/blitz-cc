#!/usr/bin/env bats
# Tests for scripts/site-audit/capture.mjs and scripts/site-audit/sheet.mjs against the fixture site:
# dark-support detection (stylesheet rule, theme toggle, none), file counts per viewport and scheme, full-page heights,
# pages.json input with gaps, --resume, contact-sheet slices and limits, screenshots/index.md and visual-drift.html.
load '_helpers'
load '_site_audit'

setup() {
  command -v node >/dev/null || skip "node not installed"
  command -v jq >/dev/null || skip "jq not installed"
}

teardown() { stop_site; }

# png_dim <file> <width|height>: PNG size from the IHDR chunk.
png_dim() {
  node -e "import('$SA_LIB').then((l) => console.log(l.pngSize(process.argv[1])[process.argv[2]]))" "$1" "$2" </dev/null
}

@test "capture: invalid --viewports, --schemes and --pages exit 2" {
  run_sa capture --url "http://127.0.0.1:9/" --out "$BATS_TEST_TMPDIR/o" --viewports 1440,abc
  [ "$status" -eq 2 ]
  run_sa capture --url "http://127.0.0.1:9/" --out "$BATS_TEST_TMPDIR/o" --schemes sepia
  [ "$status" -eq 2 ]
  run_sa capture --url "http://127.0.0.1:9/" --out "$BATS_TEST_TMPDIR/o" --pages 0
  [ "$status" -eq 2 ]
  run_sa capture --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"--viewports"* ]]
}

@test "sheet: exits 4 without screenshots/index.json and 2 on a bad --kinds" {
  run_sa sheet --out "$BATS_TEST_TMPDIR/empty"
  [ "$status" -eq 4 ]
  [[ "$output" == *"run site-audit.sh capture first"* ]]
  run_sa sheet --out "$BATS_TEST_TMPDIR/empty" --kinds collage
  [ "$status" -eq 2 ]
}

@test "capture: dark detected only where supported (stylesheet rule, theme toggle), gaps and DARK_UNSUPPORTED elsewhere" {
  sa_require_browser
  start_site
  run_sa capture --url "$SITE_URL/dark" --pages 3 --viewports 1440,390 --rate 0 --concurrency 4 --out "$SA_OUT"
  [ "$status" -eq 0 ]
  idx="$SA_OUT/screenshots/index.json"
  [ "$(jq '.pages | length' "$idx")" -eq 3 ]
  [ "$(jq -r --arg u "$SITE_URL/dark" '.pages[] | select(.url == $u) | .dark.supported' "$idx")" = "true" ]
  [ "$(jq -r --arg u "$SITE_URL/dark" '.pages[] | select(.url == $u) | .dark.via | index("media-rule") != null' "$idx")" = "true" ]
  [ "$(jq -r --arg u "$SITE_URL/dark/toggle" '.pages[] | select(.url == $u) | .dark.via | join(",")' "$idx")" = "toggle" ]
  [ "$(jq -r --arg u "$SITE_URL/dark/light-only" '.pages[] | select(.url == $u) | .dark.supported' "$idx")" = "false" ]
  # 3 pages x 2 widths light + 2 dark-capable pages x 2 widths dark.
  [ "$(jq '.shots | length' "$idx")" -eq 10 ]
  [ "$(find "$SA_OUT/screenshots/full" -name '*.png' | wc -l | tr -d ' ')" -eq 10 ]
  [ "$(find "$SA_OUT/screenshots/full" -name '*-dark.png' | wc -l | tr -d ' ')" -eq 4 ]
  [ ! -e "$SA_OUT/screenshots/full/dark-light-only/1440-dark.png" ]
  [ "$(jq --arg u "$SITE_URL/dark/light-only" '[.gaps[] | select(.item == ($u + " dark") and (.reason | length) > 0)] | length' "$idx")" -eq 1 ]
  [ "$(jq -s --arg u "$SITE_URL/dark/light-only" '[.[] | select(.code == "DARK_UNSUPPORTED" and .url == $u)] | length' "$SA_OUT/state/probes.jsonl")" -eq 1 ]
  [ "$(jq -s '[.[] | select(.code == "DARK_UNSUPPORTED")] | length' "$SA_OUT/state/probes.jsonl")" -eq 1 ]
  # The toggle dark shot really is dark: its path is recorded with darkVia toggle.
  [ "$(jq -r --arg u "$SITE_URL/dark/toggle" '[.shots[] | select(.url == $u and .scheme == "dark") | .darkVia] | unique | join(",")' "$idx")" = "toggle" ]
  [ "$(sa_writes)" -eq 0 ]
}

@test "capture: every viewport x scheme for a tall page, PNG heights exceed the viewport height" {
  sa_require_browser
  start_site
  run_sa capture --url "$SITE_URL/dark" --pages 1 --rate 0 --concurrency 4 --out "$SA_OUT"
  [ "$status" -eq 0 ]
  idx="$SA_OUT/screenshots/index.json"
  [ "$(jq '.shots | length' "$idx")" -eq 10 ]
  [ "$(jq '[.shots[] | .width] | unique | length' "$idx")" -eq 5 ]
  [ "$(jq '[.shots[] | select(.captureShort)] | length' "$idx")" -eq 0 ]
  declare -A vh=([1920]=1080 [1440]=900 [768]=1024 [390]=844 [375]=812)
  while IFS=$'\t' read -r file width height; do
    [ -f "$SA_OUT/$file" ]
    real=$(png_dim "$SA_OUT/$file" height)
    [ "$real" -eq "$height" ]
    [ "$real" -gt "${vh[$width]}" ]
    [ "$(png_dim "$SA_OUT/$file" width)" -eq "$width" ]
  done < <(jq -r '.shots[] | [.path, .viewport, .height] | @tsv' "$idx")
  [ "$(sa_writes)" -eq 0 ]
}

@test "capture: reads state/pages.json, skips error pages with a gap, honours --schemes and --resume" {
  sa_require_browser
  start_site
  mkdir -p "$SA_OUT/state"
  jq -n --arg o "$SITE_URL" '{pages: [
      {url: ($o + "/"), status: 200, depth: 0},
      {url: ($o + "/dark/light-only"), status: 200, depth: 1},
      {url: ($o + "/missing"), status: 404, depth: 1}
    ], frontier: [], gaps: []}' > "$SA_OUT/state/pages.json"
  run_sa capture --url "$SITE_URL/" --viewports 768 --schemes light --rate 0 --out "$SA_OUT"
  [ "$status" -eq 0 ]
  idx="$SA_OUT/screenshots/index.json"
  [ "$(jq -r .source "$idx")" = "pages.json" ]
  [ "$(jq '.shots | length' "$idx")" -eq 2 ]
  [ "$(jq '[.shots[] | select(.scheme == "dark")] | length' "$idx")" -eq 0 ]
  [ "$(jq --arg u "$SITE_URL/missing" '[.gaps[] | select(.item == $u and (.reason | test("HTTP 404")))] | length' "$idx")" -eq 1 ]
  before=$(stat -c %Y "$SA_OUT/screenshots/full/home/768-light.png")
  sleep 1
  run_sa capture --url "$SITE_URL/" --viewports 768 --schemes light --rate 0 --resume --out "$SA_OUT"
  [ "$status" -eq 0 ]
  [ "$(jq '.shots | length' "$idx")" -eq 2 ]
  [ "$(stat -c %Y "$SA_OUT/screenshots/full/home/768-light.png")" -eq "$before" ]
  [ "$(sa_writes)" -eq 0 ]
}

@test "sheet: PNG slices within limits, index.md lists every shot, visual-drift.html written" {
  sa_require_browser
  start_site
  run_sa capture --url "$SITE_URL/dark" --pages 3 --viewports 1440,768,390 --rate 0 --concurrency 4 --out "$SA_OUT"
  [ "$status" -eq 0 ]
  run_sa sheet --out "$SA_OUT"
  [ "$status" -eq 0 ]
  man="$SA_OUT/state/sheets.json"
  for kind in scheme responsive pages; do
    [ "$(jq --arg k "$kind" '[.sheets[] | select(.kind == $k)] | length' "$man")" -ge 1 ]
  done
  # The tall page needs more than one slice per scheme sheet.
  [ "$(jq '[.sheets[] | select(.kind == "scheme" and (.key | endswith("/dark|1440")))][0].files | length' "$man")" -ge 2 ]
  n=0
  while read -r f; do
    n=$((n + 1))
    [ -f "$SA_OUT/$f" ]
    [ "$(png_dim "$SA_OUT/$f" height)" -le 1568 ]
    [ "$(png_dim "$SA_OUT/$f" width)" -le 7800 ]
    [ "$(stat -c %s "$SA_OUT/$f")" -le 4194304 ]
  done < <(jq -r '.sheets[].files[].file' "$man")
  [ "$n" -ge 5 ]
  [ "$(find "$SA_OUT/screenshots/sheets" -name '*.png' | wc -l | tr -d ' ')" -eq "$n" ]
  md="$SA_OUT/screenshots/index.md"
  while read -r p; do
    grep -qF "(${p#screenshots/})" "$md"
  done < <(jq -r '.shots[].path' "$SA_OUT/screenshots/index.json")
  grep -qF "no dark-scheme support detected" "$md"
  [ -f "$SA_OUT/visual-drift.html" ]
  grep -qF "fingerprints.json" "$SA_OUT/visual-drift.html"
  [ "$(jq '[.gaps[] | select(.item == "drift sheets")] | length' "$man")" -eq 1 ]
  [ "$(sa_writes)" -eq 0 ]
}

@test "sheet: drift exemplars from fingerprints.json, 0.5 scale and split fallback under a small byte cap" {
  sa_require_browser
  start_site
  run_sa capture --url "$SITE_URL/dark" --pages 1 --viewports 1440 --schemes light,dark --rate 0 --out "$SA_OUT"
  [ "$status" -eq 0 ]
  jq -n --arg u "$SITE_URL/dark" '{clusters: [
      {role: "link", id: "sig-a", count: 4, style: {"font-size": "16px", color: "rgb(29, 78, 216)"},
       exemplars: [{url: $u, selector: "nav a", rect: {x: 230, y: 140, w: 120, h: 40}, viewport: 1440, scheme: "light"}]},
      {role: "link", id: "sig-b", count: 1, style: {"font-size": "14px", color: "rgb(29, 78, 216)"},
       exemplars: [{url: $u, selector: "h1", rect: {x: 220, y: 80, w: 280, h: 40}}]}
    ]}' > "$SA_OUT/state/fingerprints.json"
  run_sa sheet --out "$SA_OUT" --kinds scheme,drift --max-bytes 60000
  [ "$status" -eq 0 ]
  man="$SA_OUT/state/sheets.json"
  [ "$(jq '[.sheets[] | select(.kind == "drift" and .key == "link")] | length' "$man")" -eq 1 ]
  [ "$(jq '[.sheets[].files[] | select(.scale == 0.5)] | length' "$man")" -ge 1 ]
  [ "$(jq '[.gaps[] | select(.reason | test("exceeds"))] | length' "$man")" -eq 0 ]
  while read -r f; do
    [ "$(stat -c %s "$SA_OUT/$f")" -le 60000 ]
  done < <(jq -r '.sheets[].files[].file' "$man")
  grep -qF "sig-b" "$SA_OUT/visual-drift.html"
  grep -qF "(canonical)" "$SA_OUT/visual-drift.html"
  [ "$(sa_writes)" -eq 0 ]
}
