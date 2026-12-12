#!/usr/bin/env bats
# Tests for scripts/site-audit/fingerprint.mjs against the drift fixtures: /drift-a and /drift-a/again share primary
# CTA style A, /drift-b uses style B (pill radius, tighter padding). Covers role clustering, the canonical diff,
# exemplar crops, :root custom properties and value sets, --resume, gaps for pages that fail, and the shape sheet reads.
load '_helpers'
load '_site_audit'

setup() {
  command -v node >/dev/null || skip "node not installed"
  command -v jq >/dev/null || skip "jq not installed"
}

teardown() { stop_site; }

fp() { jq -c "$1" "$SA_OUT/state/fingerprints.json"; }

@test "fingerprint: usage errors exit 2, --help exits 0" {
  run_sa fingerprint --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"--exemplars"* ]]
  local o="$BATS_TEST_TMPDIR/o"
  run_sa fingerprint --url "http://127.0.0.1:9/" --out "$o" --scheme sepia
  [ "$status" -eq 2 ]
  run_sa fingerprint --url "http://127.0.0.1:9/" --out "$o" --width 12
  [ "$status" -eq 2 ]
  run_sa fingerprint --url "http://127.0.0.1:9/" --out "$o" --exemplars 0
  [ "$status" -eq 2 ]
  run_sa fingerprint --url "http://127.0.0.1:9/" --out "$o" --pages "https://elsewhere.example/x"
  [ "$status" -eq 2 ]
  run_sa fingerprint --url "http://127.0.0.1:9/" --out "$o" --colour red
  [ "$status" -eq 2 ]
}

@test "fingerprint: the button role has exactly 2 clusters spanning the two pages, with the canonical diff and crops" {
  sa_require_browser
  start_site
  run_sa fingerprint --url "$SITE_URL/" --out "$SA_OUT" --pages /drift-a,/drift-b --rate 0
  [ "$status" -eq 0 ]
  [ "$(sa_writes)" -eq 0 ]
  [ "$(fp '[.clusters[] | select(.role == "button")] | length')" -eq 2 ]
  [ "$(fp '.roles.button.signatures')" -eq 2 ]
  [ "$(fp '[.clusters[] | select(.role == "button") | .pages[]] | unique')" = "[\"$SITE_URL/drift-a\",\"$SITE_URL/drift-b\"]" ]
  [ "$(fp '[.clusters[] | select(.role == "button") | .pageCount] | max')" -eq 1 ]
  # The non-canonical cluster differs from the canonical one in radius and padding only.
  [ "$(fp '[.clusters[] | select(.role == "button" and (.canonical | not)) | .diff[].prop] | sort')" = '["padding","radius"]' ]
  [ "$(fp '[.clusters[] | select(.role == "button" and .canonical)] | length')" -eq 1 ]
  # Both headings share one signature across the pages.
  [ "$(fp '[.clusters[] | select(.role == "h1")] | length')" -eq 1 ]
  # Exemplars: selector, document rect, viewport and an existing PNG crop.
  local crop
  for crop in $(fp '.clusters[] | select(.role == "button") | .exemplars[0].crop' | tr -d '"'); do
    [ -f "$SA_OUT/$crop" ]
    [[ "$crop" == screenshots/crops/fingerprint/button/* ]]
  done
  [ "$(fp '[.clusters[] | select(.role == "button") | .exemplars[0] | (.selector | length > 0) and .rect.w > 0 and .viewport == 1440 and .scheme == "light"] | all')" = "true" ]
  [ "$(fp '.gaps | length')" -eq 0 ]
  [ -f "$SA_OUT/state/fingerprint-pages.jsonl" ]
  [ "$(wc -l < "$SA_OUT/state/fingerprint-pages.jsonl" | tr -d ' ')" -eq 2 ]
}

@test "fingerprint: tokens (custom properties, colours, radii, spacings, container widths) are extracted with pages" {
  sa_require_browser
  start_site
  run_sa fingerprint --url "$SITE_URL/" --out "$SA_OUT" --pages /drift-a,/drift-b --rate 0 --no-crops
  [ "$status" -eq 0 ]
  [ ! -d "$SA_OUT/screenshots/crops/fingerprint" ]
  [ "$(fp '.tokens.customProperties[] | select(.name == "--drift-brand") | .values[0].color')" = '"rgb(11, 95, 255)"' ]
  [ "$(fp '.tokens.customProperties[] | select(.name == "--drift-radius") | .values[0].px')" = '"6px"' ]
  [ "$(fp '.tokens.customProperties[] | select(.name == "--drift-pill") | .pages')" = "[\"$SITE_URL/drift-b\"]" ]
  [ "$(fp '.tokens.colors[] | select(.value == "rgb(11, 95, 255)") | (.background >= 2) and (.tokens == ["--drift-brand"]) and (.pages | length == 2)')" = "true" ]
  [ "$(fp '[.tokens.radii[].value] | sort')" = '["6px","999px"]' ]
  [ "$(fp '.tokens.radii[] | select(.value == "999px") | .tokens')" = '["--drift-pill"]' ]
  [ "$(fp '.tokens.containerWidths[] | select(.value == "960px") | .tokens')" = '["--drift-container"]' ]
  [ "$(fp '[.tokens.spacings[].value] | index("24px") != null and index("14px") != null')" = "true" ]
  [ "$(fp '[.tokens.fontSizes[].value] | index("36px") != null')" = "true" ]
  [ "$(fp '.tokens.summary.customProperties')" -ge 6 ]
}

@test "fingerprint: a third page reusing style A joins cluster A; --resume fingerprints only the new page" {
  sa_require_browser
  start_site
  run_sa fingerprint --url "$SITE_URL/" --out "$SA_OUT" --pages /drift-a,/drift-b --rate 0
  [ "$status" -eq 0 ]
  local cluster_a
  cluster_a=$(fp '.clusters[] | select(.role == "button" and (.pages | index("'"$SITE_URL"'/drift-a") != null)) | .id')
  run_sa fingerprint --url "$SITE_URL/" --out "$SA_OUT" --pages /drift-a,/drift-b,/drift-a/again --rate 0 --resume
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | tail -n 1 | jq '.attempted')" -eq 1 ]
  [ "$(fp '[.clusters[] | select(.role == "button")] | length')" -eq 2 ]
  [ "$(fp '.clusters[] | select(.id == '"$cluster_a"') | .pages | sort')" = "[\"$SITE_URL/drift-a\",\"$SITE_URL/drift-a/again\"]" ]
  [ "$(fp '.clusters[] | select(.id == '"$cluster_a"') | .count')" -eq 2 ]
  [ "$(fp '.clusters[] | select(.id == '"$cluster_a"') | .canonical')" = "true" ]
  [ "$(fp '.clusters[] | select(.id == '"$cluster_a"') | .exemplars | length')" -eq 2 ]
  [ "$(wc -l < "$SA_OUT/state/fingerprint-pages.jsonl" | tr -d ' ')" -eq 3 ]
  [ "$(sa_writes)" -eq 0 ]
}

@test "fingerprint: failing pages become gaps; exit 4 when no page loads" {
  sa_require_browser
  start_site
  run_sa fingerprint --url "$SITE_URL/" --out "$SA_OUT" --pages /drift-a,/status/500 --rate 0
  [ "$status" -eq 0 ]
  [ "$(fp '[.gaps[] | select(.item == "'"$SITE_URL"'/status/500" and (.reason | test("HTTP 500")))] | length')" -eq 1 ]
  run_sa fingerprint --url "$SITE_URL/" --out "$BATS_TEST_TMPDIR/none" --pages /status/500
  [ "$status" -eq 4 ]
  [ "$(jq '[.gaps[] | select(.reason | length > 0)] | length' "$BATS_TEST_TMPDIR/none/state/fingerprints.json")" -eq 1 ]
}

@test "fingerprint: --max-pages caps the pages and records each one left out" {
  sa_require_browser
  start_site
  run_sa fingerprint --url "$SITE_URL/" --out "$SA_OUT" --pages /drift-a,/drift-b,/drift-a/again --max-pages 2 --rate 0
  [ "$status" -eq 0 ]
  [ "$(fp '.pages | length')" -eq 2 ]
  [ "$(fp '[.gaps[] | select(.item == "'"$SITE_URL"'/drift-a/again" and (.reason | test("max-pages")))] | length')" -eq 1 ]
}

@test "fingerprint: sheet reads the drift clusters from fingerprints.json" {
  sa_require_browser
  start_site
  run_sa fingerprint --url "$SITE_URL/" --out "$SA_OUT" --pages /drift-a,/drift-b --rate 0
  [ "$status" -eq 0 ]
  run node --input-type=module -e "
    import fs from 'node:fs';
    const { normalizeClusters } = await import('$SA_REPO/scripts/site-audit/sheet.mjs');
    const list = normalizeClusters(JSON.parse(fs.readFileSync(process.argv[1], 'utf8'))).filter((c) => c.role === 'button');
    const ok = list.length === 2 && list.every((c) => c.exemplars.length > 0 && c.exemplars[0].crop && c.style.radius && c.pages === 1);
    console.log(ok ? 'ok' : JSON.stringify(list));
  " "$SA_OUT/state/fingerprints.json" </dev/null
  [ "$status" -eq 0 ]
  [ "$output" = "ok" ]
}
