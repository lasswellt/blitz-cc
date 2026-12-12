#!/usr/bin/env bats
# gen-review-md.bats: scripts/gen-review-md.sh renders the sections that
# quality.reference.md §REVIEW.md export documents, P0/P1 rows by default and
# P2 rows only under --include-p2.

load _helpers

setup() {
  command -v jq >/dev/null || skip "jq not installed"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  GEN="$REPO_ROOT/scripts/gen-review-md.sh"
  setup_fake_repo
  cat > "$FAKE_REPO/reg.json" <<'JSON'
{"checks":[
 {"id":"r-p0","name":"zero","severity":"P0","pillar":"robustness","notes":"n0","escape_hatch":null},
 {"id":"r-p1","name":"one","severity":"P1","pillar":"security","notes":"n1","escape_hatch":"// ok: why"},
 {"id":"r-p2","name":"two","severity":"P2","pillar":"correctness","notes":"n2","escape_hatch":null},
 {"id":"r-p3","name":"three","severity":"P3","pillar":"maintainability","notes":"n3","escape_hatch":null}
]}
JSON
}
teardown() { teardown_fake_repo; }

@test "renders exactly the documented section headings in order" {
  run bash "$GEN" --registry "$FAKE_REPO/reg.json"
  [ "$status" -eq 0 ]
  got=$(printf '%s\n' "$output" | grep '^## ' | paste -sd'|')
  [ "$got" = "## What Important means here|## Always check|## Verification bar|## Do not report|## Re-review convergence" ]
}

@test "the documented section names match quality.reference.md" {
  QREF="$REPO_ROOT/skills/_shared/quality.reference.md"
  for h in "What Important means here" "Always check" "Verification bar" "Do not report" "Re-review convergence"; do
    grep -q "^| $h |" "$QREF" || { echo "missing row: $h"; return 1; }
  done
}

@test "Always check lists P0 and P1 with escape hatch, not P2 or P3" {
  run bash "$GEN" --registry "$FAKE_REPO/reg.json"
  echo "$output" | grep -qF -- '- **zero** (r-p0, P0, robustness): n0'
  echo "$output" | grep -qF -- '- **one** (r-p1, P1, security): n1 Escape hatch: // ok: why.'
  ! echo "$output" | grep -q 'r-p2'
  ! echo "$output" | grep -q 'r-p3'
}

@test "--include-p2 adds P2 rows and still omits P3" {
  run bash "$GEN" --include-p2 --registry "$FAKE_REPO/reg.json"
  [ "$status" -eq 0 ]
  echo "$output" | grep -q '(r-p2, P2, correctness)'
  ! echo "$output" | grep -q 'r-p3'
}
