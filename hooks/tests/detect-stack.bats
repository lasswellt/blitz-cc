#!/usr/bin/env bats
# detect-stack.bats: scripts/detect-stack.sh caches the design-adapter profile by the
# content of what it reads (.cc-sessions/index/stack-profile.<key>), never by clock.
load _helpers

setup() {
  setup_fake_repo
  DS="$HOOKS_DIR/../../scripts/detect-stack.sh"
  git init -q . && git config user.email t@t && git config user.name t
  printf '{"dependencies":{"vuetify":"^3.5.0"}}\n' > package.json
  git add -A && git commit -qm init
}
teardown() { teardown_fake_repo; }

ds() { run bash "$DS"; }
cache_files() { ls .cc-sessions/index/stack-profile.* 2>/dev/null; }

@test "a second call is served from the cache" {
  ds; [ "$status" -eq 0 ]; [[ "$output" == *"primary=vuetify"* ]]
  [ "$(cache_files | wc -l)" -eq 1 ]
  echo "- **Sentinel**: from cache" >> "$(cache_files)"
  ds; [[ "$output" == *"Sentinel"* ]]
  [[ "$output" == *"Language stacks"* ]]
}

@test "editing package.json misses the cache at once (no TTL)" {
  ds; [[ "$output" == *"primary=vuetify"* ]]
  printf '{"dependencies":{"quasar":"^2.0.0"}}\n' > package.json
  ds; [[ "$output" == *"primary=quasar"* ]]
  [ "$(cache_files | wc -l)" -eq 1 ]
}

@test "a src/ change is part of the key (tailwind -> tailwind-md3)" {
  printf '{"devDependencies":{"tailwindcss":"^4.0.0"}}\n' > package.json
  mkdir -p src; echo 'a {}' > src/app.css
  ds; [[ "$output" == *"primary=tailwind "* ]]
  echo ':root { --md-sys-color-primary: #000; }' >> src/app.css
  ds; [[ "$output" == *"primary=tailwind-md3"* ]]
}

@test "BLITZ_STACK_CACHE=0 writes nothing" {
  BLITZ_STACK_CACHE=0 ds; [ "$status" -eq 0 ]; [[ "$output" == *"primary=vuetify"* ]]
  [ -z "$(cache_files)" ]
}

@test "outside git, a project with src/ is never cached" {
  rm -rf .git; mkdir -p src
  ds; [[ "$output" == *"primary=vuetify"* ]]
  [ -z "$(cache_files)" ]
}

@test "the pre-3.21 TTL cache file is removed and never read" {
  echo "- **Framework**: STALE" > .cc-sessions/stack-profile.cache
  ds; [[ "$output" != *"STALE"* ]]
  [ ! -e .cc-sessions/stack-profile.cache ]
}
