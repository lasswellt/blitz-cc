#!/usr/bin/env bats
# Tests for scripts/dup-scan.sh (registry det-21): count clones touching added lines.
# jscpd is replaced by a fake on PATH that writes $FAKE_REPORT as its JSON report.
load '_helpers'

setup() {
  command -v jq >/dev/null || skip "jq not installed"
  command -v git >/dev/null || skip "git not installed"
  setup_fake_repo
  SCAN="$HOOKS_DIR/../../scripts/dup-scan.sh"
  git init -q . && git config user.email t@example.com && git config user.name t
  mkdir -p src
  printf 'a\nb\nc\nd\ne\n' > src/old.ts
  printf 'x\ny\n' > src/keep.ts
  git add -A && git commit -qm base
  BASE=$(git rev-parse HEAD)
  FAKE_BIN="$FAKE_REPO/.fakebin"; mkdir -p "$FAKE_BIN"
  cat > "$FAKE_BIN/jscpd" <<'SH'
#!/usr/bin/env bash
out=""
while [ $# -gt 0 ]; do case "$1" in --output) out="$2"; shift 2;; *) shift;; esac; done
[ "${1:-}" = "--version" ] && { echo 5.4.3; exit 0; }
mkdir -p "$out" && cp "$FAKE_REPORT" "$out/jscpd-report.json"
SH
  chmod +x "$FAKE_BIN/jscpd"
  export FAKE_REPORT="$FAKE_REPO/.report.json"
}
teardown() { teardown_fake_repo; }

report() { # a a_start a_end b b_start b_end
  jq -nc --arg a "$1" --argjson as "$2" --argjson ae "$3" --arg b "$4" --argjson bs "$5" --argjson be "$6" \
    '{duplicates:[{format:"typescript", lines:($ae-$as+1), tokens:60,
       firstFile:{name:$a, start:$as, end:$ae}, secondFile:{name:$b, start:$bs, end:$be}}]}' > "$FAKE_REPORT"
}

@test "a clone whose copy is a new file counts once" {
  printf 'a\nb\nc\nd\ne\n' > src/new.ts
  report src/old.ts 1 5 src/new.ts 1 5
  run env PATH="$FAKE_BIN:$PATH" bash "$SCAN" --base "$BASE"
  [ "$status" -eq 0 ]
  [ "$output" = "1" ]
}

@test "a clone inside untouched code is debt, not counted" {
  printf 'x\ny\nz\n' >> src/keep.ts
  report src/old.ts 1 5 src/old.ts 1 5
  run env PATH="$FAKE_BIN:$PATH" bash "$SCAN" --base "$BASE"
  [ "$status" -eq 0 ]
  [ "$output" = "0" ]
}

@test "a clone overlapping a modified hunk in a tracked file counts" {
  printf 'a\nb\nc\nd\ne\n' >> src/keep.ts
  report src/old.ts 1 5 src/keep.ts 3 7
  run env PATH="$FAKE_BIN:$PATH" bash "$SCAN" --base "$BASE" --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq '.count')" = "1" ]
  [ "$(printf '%s' "$output" | jq -r '.clones[0].b')" = "src/keep.ts" ]
}

@test "blitz:dup-allowed on the added side suppresses the clone" {
  printf '// blitz:dup-allowed: fixture copy\na\nb\nc\nd\ne\n' > src/new.ts
  report src/old.ts 1 5 src/new.ts 2 6
  run env PATH="$FAKE_BIN:$PATH" bash "$SCAN" --base "$BASE"
  [ "$output" = "0" ]
}

@test "no added lines skips the scan and reports 0" {
  report src/old.ts 1 5 src/keep.ts 1 2
  run env PATH="$FAKE_BIN:$PATH" bash "$SCAN" --base "$BASE"
  [ "$status" -eq 0 ]
  [ "$output" = "0" ]
}

@test "missing jscpd exits 3 (skipped, not passed)" {
  printf 'new\n' > src/new.ts
  # A PATH with no jscpd and no project node_modules/.bin/jscpd.
  mkdir -p "$FAKE_REPO/.nobin"
  for t in git jq; do ln -sf "$(command -v $t)" "$FAKE_REPO/.nobin/$t"; done
  run env PATH="$FAKE_REPO/.nobin:/usr/bin:/bin" bash "$SCAN" --base "$BASE"
  [ "$status" -eq 3 ]
  [[ "$output" == *"skipped, not passed"* ]]
}

@test "an unknown base is a usage error" {
  run bash "$SCAN" --base no-such-ref
  [ "$status" -eq 2 ]
}
