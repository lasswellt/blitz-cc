#!/usr/bin/env bats
# Tests for scripts/drift-scan.sh (region-aware drift scan over git-tracked files)
load '_helpers'

setup() {
  command -v jq >/dev/null || skip "jq not installed"
  setup_fake_repo
  SCAN="$HOOKS_DIR/../../scripts/drift-scan.sh"
  cp -r "$HOOKS_DIR/../tests/fixtures/drift/." "$FAKE_REPO/"
  (cd "$FAKE_REPO" && git init -q && git add -A)
  # untracked worktree copy: must never be counted
  mkdir -p "$FAKE_REPO/.claude/worktrees/x"
  cp -r "$FAKE_REPO/apps" "$FAKE_REPO/.claude/worktrees/x/"
  export BLITZ_DRIFT_ROOT="$FAKE_REPO" BLITZ_TODAY=2026-06-01
}
teardown() { teardown_fake_repo; }

total() { jq -r --arg c "$1" '.categories[$c].total' <<<"$output"; }

@test "per-category counts on the fixture" {
  run bash "$SCAN"
  [ "$status" -eq 0 ]
  [ "$(total hex)" = 3 ]
  [ "$(total undefined-token)" = 1 ]
  [ "$(total raw-control)" = 1 ]
  [ "$(total hand-rolled-card)" = 1 ]
  [ "$(total hand-rolled-modal)" = 1 ]
  [ "$(total inline-svg-icon)" = 1 ]
  [ "$(total terminology)" = 1 ]
  [ "$(total todo)" = 2 ]
  [ "$(jq -r '."$schema"' <<<"$output")" = "blitz-drift-counts/1.0" ]
}

@test "ds package source is not counted for raw-control" {
  run bash "$SCAN" --category raw-control
  [ "$(jq -c '.categories["raw-control"].by_file | keys' <<<"$output")" = '["apps/web/src/views/Example.vue"]' ]
}

@test "var() fallback not counted, bare hex on the same line is" {
  bash "$SCAN" --category hex --hits "$FAKE_REPO/h.jsonl" >/dev/null
  run jq -r '.line' "$FAKE_REPO/h.jsonl"
  [[ "$output" == *"17"* ]]
  [[ "$output" != *"15"* ]]
  [ "$(wc -l < "$FAKE_REPO/h.jsonl")" -eq 3 ]
}

@test "worktree copy and dist are excluded" {
  run bash "$SCAN"
  [ "$(jq -r '[.categories[].by_file | keys[]] | map(select(test("worktrees|dist"))) | length' <<<"$output")" = 0 ]
}

@test "html comment containing <button> is not counted" {
  bash "$SCAN" --category raw-control --hits "$FAKE_REPO/h.jsonl" >/dev/null
  [ "$(jq -r '.line' "$FAKE_REPO/h.jsonl")" = 3 ]
}

@test "todo: tracked not counted, expired counted, future not counted" {
  bash "$SCAN" --category todo --hits "$FAKE_REPO/h.jsonl" >/dev/null
  run jq -r '.check + ":" + (.line|tostring)' "$FAKE_REPO/h.jsonl"
  [[ "$output" == *"todo-untracked:1"* ]]
  [[ "$output" == *"todo-expired:3"* ]]
  [ "$(wc -l < "$FAKE_REPO/h.jsonl")" -eq 2 ]
}

@test "undefined-token flags only the undefined name" {
  bash "$SCAN" --category undefined-token --hits "$FAKE_REPO/h.jsonl" >/dev/null
  [ "$(jq -r '.snippet' "$FAKE_REPO/h.jsonl")" = ".c { color: var(--color-missing); }" ]
}

@test "empty token_files skips undefined-token with a marker" {
  jq '.token_files = []' "$FAKE_REPO/.blitz-drift.json" > "$FAKE_REPO/alt.json"
  run bash "$SCAN" --config "$FAKE_REPO/alt.json"
  [ "$(total undefined-token)" = 0 ]
  [ "$(jq -r '.categories["undefined-token"].skipped' <<<"$output")" = "no token_files" ]
}

@test "hits jsonl imports cleanly through findings.sh generic" {
  bash "$SCAN" --hits "$FAKE_REPO/h.jsonl" >/dev/null
  export BLITZ_FINDINGS_FILE="$FAKE_REPO/findings.jsonl"
  run bash "$HOOKS_DIR/../../scripts/findings.sh" import --format generic "$FAKE_REPO/h.jsonl"
  [ "$status" -eq 0 ]
  [ "$(wc -l < "$BLITZ_FINDINGS_FILE")" -eq "$(wc -l < "$FAKE_REPO/h.jsonl")" ]
}

@test "paths intersect with git ls-files" {
  run bash "$SCAN" src
  [ "$(total todo)" = 2 ]
  [ "$(total hex)" = 0 ]
}

@test "bad config JSON exits 2" {
  echo '{not json' > "$FAKE_REPO/bad.json"
  run bash "$SCAN" --config "$FAKE_REPO/bad.json"
  [ "$status" -eq 2 ]
}

@test "script never evals and never walks the filesystem" {
  ! grep -nE '(^|[^[:alnum:]_])eval[[:space:]]' "$SCAN"
  ! grep -nE '\bfind \.' "$SCAN"
}

@test "token_files (globs) are definitions: not counted for hex, feed undefined-token" {
  mkdir -p "$FAKE_REPO/themes"
  printf ':root { --color-dark: #111111; }\n' > "$FAKE_REPO/themes/dark.css"
  printf '.z { color: var(--color-dark); }\n' > "$FAKE_REPO/z.css"
  (cd "$FAKE_REPO" && git add -A)
  jq '.token_files = ["tokens.css","themes/*.css"]' "$FAKE_REPO/.blitz-drift.json" > "$FAKE_REPO/alt.json"
  run bash "$SCAN" --config "$FAKE_REPO/alt.json"
  [ "$(total hex)" = 3 ]
  [ "$(total undefined-token)" = 1 ]
}

@test "svg with fill still counts for inline-svg-icon" {
  printf '<template>\n  <svg fill="none"><path d="M0"/></svg>\n</template>\n' > "$FAKE_REPO/Icon.vue"
  (cd "$FAKE_REPO" && git add -A)
  run bash "$SCAN"
  [ "$(total inline-svg-icon)" = 2 ]
}

@test "modal class matches whole class tokens only" {
  printf '<template>\n  <div class="admin-drawer-overlay">a</div>\n  <div class="drawer open">b</div>\n</template>\n' > "$FAKE_REPO/Drawer.vue"
  (cd "$FAKE_REPO" && git add -A)
  run bash "$SCAN"
  [ "$(total hand-rolled-modal)" = 2 ]
  bash "$SCAN" --category hand-rolled-modal --hits "$FAKE_REPO/h.jsonl" >/dev/null
  run jq -r 'select(.path == "Drawer.vue") | .line' "$FAKE_REPO/h.jsonl"
  [ "$output" = 3 ]
}

@test "tracked path containing a newline is scanned and reported with its real path" {
  mkdir -p "$FAKE_REPO/src"
  printf 'a { color: #123456; }\n' > "$FAKE_REPO/src/nl"$'\n'"name.css"
  (cd "$FAKE_REPO" && git add -A)
  run bash "$SCAN" --category hex
  [ "$status" -eq 0 ]
  [ "$(jq -r '.categories.hex.by_file["src/nl\nname.css"]' <<<"$output")" = 1 ]
}

@test "line starting with an html comment still counts a control after the comment" {
  printf '<template>\n  <!-- c --> <button>x</button>\n</template>\n' > "$FAKE_REPO/Cmt.vue"
  (cd "$FAKE_REPO" && git add -A)
  run bash "$SCAN" --category raw-control
  [ "$(jq -r '.categories["raw-control"].by_file["Cmt.vue"]' <<<"$output")" = 1 ]
}

@test "control inside an html comment followed by plain text is not counted" {
  printf '<template>\n  <!-- <button> --> text\n</template>\n' > "$FAKE_REPO/Cmt2.vue"
  (cd "$FAKE_REPO" && git add -A)
  run bash "$SCAN" --category raw-control
  [ "$(jq -r '.categories["raw-control"].by_file["Cmt2.vue"] // 0' <<<"$output")" = 0 ]
}

@test "default config (no components) skips raw-control, card and modal with a marker" {
  run bash "$SCAN" --config "$HOOKS_DIR/../../templates/drift.default.json"
  [ "$status" -eq 0 ]
  [ "$(total raw-control)" = 0 ]
  [ "$(jq -r '.categories["raw-control"].skipped' <<<"$output")" = "no components configured" ]
  [ "$(total hand-rolled-card)" = 0 ]
  [ "$(jq -r '.categories["hand-rolled-modal"].skipped' <<<"$output")" = "no components configured" ]
  [ "$(jq -r '.categories["inline-svg-icon"].skipped // "none"' <<<"$output")" = none ]
}

@test "raw-control counts only tags whose component is configured" {
  printf '<template>\n  <button>a</button>\n  <input>\n</template>\n' > "$FAKE_REPO/Two.vue"
  (cd "$FAKE_REPO" && git add -A)
  run bash "$SCAN" --category raw-control
  [ "$(jq -r '.categories["raw-control"].by_file["Two.vue"]' <<<"$output")" = 1 ]
  [ "$(jq -r '.categories["raw-control"] | has("skipped")' <<<"$output")" = false ]
}
