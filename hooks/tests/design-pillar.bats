#!/usr/bin/env bats
# design-pillar.bats: wiring tests for the framework-adaptive design pillar.
# Covers: adapter detection, layer gating, reconciliation suppression,
# FP exclusions on token-definition surfaces, and the DESIGN_LANE_UNAVAILABLE
# loud-failure contract.
# Spec: docs/integrations/impeccable/improvements/design-pillar-tests.md
#
# All design-pillar work items (DEP-1, LANE-1, FP-1, TEST-1, POLISH-1) are landed: every test below
# asserts hard. The only `skip`s are environment guards (jq / preflight.sh
# absent), never "not yet implemented".

load _helpers

setup() {
  command -v jq >/dev/null || skip "jq not installed"
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  REGISTRY="$REPO_ROOT/skills/_shared/check-registry.json"
  TMPDIR="$(mktemp -d)"; cd "$TMPDIR"
  # Hermetic: a machine-wide global impeccable install must not satisfy the cases
  # that model a target project. The global cases point this at a fixture.
  export BLITZ_IMPECCABLE_GLOBAL_ROOT="$TMPDIR/no-global"
}
teardown() { rm -rf "$TMPDIR"; }

# Shared scoped-grep harness mirroring fp-reduction.md §2.
scoped_hex() {  # $1 = root dir
  grep -rlE '#[0-9a-fA-F]{3,8}' "$1" --include=*.vue --include=*.css --include=*.scss 2>/dev/null \
    | grep -vE '(tailwind\.config\.|quasar\.variables\.|\.tokens\.)' \
    | while read -r f; do
        grep -qE '@theme|createVuetify\(' "$f" && continue
        grep -nE '#[0-9a-fA-F]{3,8}' "$f" \
          | grep -vE '^[0-9]+:[[:space:]]*(/\*|//|\*)' \
          | grep -vE '<(svg|path|rect|circle|polygon|stop)[^>]*(fill|stroke)='
      done
}

# --- FP exclusions (assert hard today) -------------------------------------

@test "raw hex inside @theme does NOT fire" {
  mkdir -p s; printf '@theme {\n  --c: #1a73e8;\n}\n' > s/theme.css
  run scoped_hex "$PWD"
  [ -z "$output" ]
}

@test "raw hex inside tailwind.config / quasar.variables does NOT fire" {
  printf 'colors:{brand:"#1a73e8"}\n' > tailwind.config.js
  printf '$primary: #1976d2;\n' > quasar.variables.scss
  run scoped_hex "$PWD"
  [ -z "$output" ]
}

@test "raw hex in comment or SVG fill does NOT fire" {
  mkdir -p src
  printf '<template><svg><path fill="#00ff00"/></svg></template>\n/* #abcdef */\n' > src/C.vue
  run scoped_hex "$PWD"
  [ -z "$output" ]
}

@test "raw hex in a component style DOES fire (positive control)" {
  mkdir -p src
  printf '<style>.c{background:#eeeeee}</style>\n' > src/C.vue
  run scoped_hex "$PWD"
  echo "$output" | grep -q '#eeeeee'
}

@test "Vuetify createVuetify() theme file is excluded (content guard)" {
  mkdir -p src/plugins
  printf 'export default createVuetify({ theme:{ themes:{ light:{ colors:{ primary:"#1976d2" }}}}})\n' > src/plugins/vuetify.js
  # the .js content-guard file is not in scoped_hex includes, but its hex must
  # never surface; the component below is the true positive.
  printf '<style>.x{color:#abcdef}</style>\n' > src/Comp.vue
  run scoped_hex "$PWD"
  ! echo "$output" | grep -q '#1976d2'   # theme def suppressed
  echo "$output" | grep -q '#abcdef'      # component usage fires
}

# Per-adapter before/after FP matrix (fp-reduction.md §5): each adapter pairs a
# token-definition surface (hex must NOT fire) with a component (hex MUST fire).
# Asserts the scoped rule drops the token-def FPs while keeping the true positive.
@test "per-adapter FP: token-def hex suppressed, component hex kept (md3/vuetify/quasar/tailwind)" {
  mkdir -p src styles
  # token-definition surfaces (raw hex CORRECT here):
  printf '@theme {\n  --md-sys-color-primary: #6750a4;\n}\n' > styles/md3.css          # tailwind-md3
  printf '$primary: #1976d2;\n' > quasar.variables.scss                                  # quasar
  printf 'export default createVuetify({theme:{themes:{light:{colors:{primary:"#3f51b5"}}}}})\n' > src/vuetify.js  # vuetify
  printf 'export default { theme:{ colors:{ brand:"#0ea5e9" }}}\n' > tailwind.config.js   # tailwind
  # component usages (raw hex VIOLATION here), one per line so counts are line-based:
  printf '<style>\n.a{color:#111111}\n.b{background:#222222}\n</style>\n' > src/Card.vue
  before=$(grep -rnE '#[0-9a-fA-F]{3,8}' "$PWD" --include=*.vue --include=*.css --include=*.scss | wc -l)
  run scoped_hex "$PWD"
  after=$(echo "$output" | grep -c '#')
  # before counts the @theme + quasar.variables + component lines; after keeps only the component's two.
  [ "$before" -ge 4 ]            # FPs present pre-scope
  [ "$after" -eq 2 ]             # exactly the two component usages
  echo "$output" | grep -q '#111111'
  echo "$output" | grep -q '#222222'
  ! echo "$output" | grep -q '#6750a4'   # md3 @theme token def
  ! echo "$output" | grep -q '#1976d2'   # quasar variable
}

# --- FP-1: token-def exclusions + color consolidation (assert hard) --------

@test "design.exclude set exists with files + content + line guards" {
  run jq -e '.design.exclude | (.files|length>0) and (.contentGuards|length>0) and (.lineGuards|length>0)' "$REGISTRY"
  [ "$status" -eq 0 ]
}

@test "consolidated color rule carries perAdapter + exclude ref" {
  run jq -r '.. | objects | select(.id=="design-raw-color-literal") | "\(.perAdapter|type) \(.detection.exclude)"' "$REGISTRY"
  echo "$output" | grep -q 'object design.exclude'
}

@test "the 5 duplicate color rules are removed" {
  for id in design-tw-arbitrary-color design-md3-role-conformance \
            design-vuetify-hardcoded-color design-quasar-inline-hex \
            design-quasar-color-outside-brand; do
    run jq -e --arg id "$id" '[.. | objects | select(.id==$id)] | length == 0' "$REGISTRY"
    [ "$status" -eq 0 ]
  done
}

# --- Reconciliation table (assert hard today, straight off registry) -------

@test "bounce-easing suppressed on tailwind-md3 and quasar" {
  run jq -r '.. | objects | select(.id=="design-bounce-easing") | .reconciliation.relaxFor // [] | join(",")' "$REGISTRY"
  echo "$output" | grep -q 'tailwind-md3'
  echo "$output" | grep -q 'quasar'
}

@test "gpt-thin-border-wide-shadow relaxed for all elevation stacks" {
  run jq -r '.. | objects | select(.id=="design-gpt-thin-border-wide-shadow") | .reconciliation.relaxFor // [] | join(",")' "$REGISTRY"
  for a in tailwind tailwind-md3 vuetify quasar; do echo "$output" | grep -q "$a"; done
}

# --- Lane integrity (LANE-1, hard assertions) ------------------------------

@test "no impeccable-owned row is tagged lane: deterministic" {
  run jq -r '[.. | objects | select(.owner=="impeccable" and .lane=="deterministic")] | length' "$REGISTRY"
  [ "$status" -eq 0 ]
  [ "$output" -eq 0 ]
}

@test "check-registry passes the CI schema validator" {
  # Guards the LANE-1 invariant locally: semantic rows must carry
  # detection.type=='semantic' + verdict_authority=='advisory' (the CI gate
  # that v2.2.0 tripped because it was not run locally).
  run bash "$REPO_ROOT/hooks/scripts/check-registry-validate.sh" "$REGISTRY"
  [ "$status" -eq 0 ]
}

@test "every semantic design row is detection.type semantic + advisory" {
  run jq -r '[.. | objects | select(.pillar=="design" and .lane=="semantic")
    | select(.detection.type != "semantic" or .verdict_authority != "advisory") | .id]
    | length' "$REGISTRY"
  [ "$output" -eq 0 ]
}

@test "no deterministic design row shells out to npx" {
  # Scoped to pillar==design: det-11/det-12 legitimately use `npx tsc`.
  run jq -r '[.. | objects | select(.pillar=="design" and .lane=="deterministic") | .detection.command // ""] | map(select(test("npx"))) | length' "$REGISTRY"
  [ "$output" -eq 0 ]
}

# --- Preflight loud-failure (gated on DEP-1) -------------------------------

@test "preflight reports DESIGN_LANE_UNAVAILABLE when impeccable absent" {
  PF="$REPO_ROOT/scripts/design/preflight.sh"
  [ -f "$PF" ] || skip "preflight.sh missing (expected at scripts/design/preflight.sh)"
  # $PWD is the clean BATS_TEST TMPDIR, a target project with no impeccable.
  run bash "$PF" "$PWD"
  [ "$status" -eq 0 ]                                   # never blocks deterministic tier
  echo "$output" | grep -q 'DESIGN_LANE_STATUS deterministic=OK'
  echo "$output" | grep -q 'semantic=ABSENT'
  echo "$output" | grep -q 'DESIGN_LANE_UNAVAILABLE'   # loud failure, stderr merged by `run`
  echo "$output" | grep -q 'install it per its own install instructions'   # actionable, launcher-free hint
}

@test "preflight reports semantic=OK when target has pinned impeccable" {
  PF="$REPO_ROOT/scripts/design/preflight.sh"
  [ -f "$PF" ] || skip "preflight.sh missing (expected at scripts/design/preflight.sh)"
  mkdir -p node_modules/impeccable
  printf '{"name":"impeccable","version":"2.3.2"}' > node_modules/impeccable/package.json
  run bash "$PF" "$PWD"
  [ "$status" -eq 0 ]
  echo "$output" | grep -q 'semantic=OK source=project'
  ! echo "$output" | grep -q 'DESIGN_LANE_UNAVAILABLE'
}

@test "preflight reports bin= for the project-local impeccable binary" {
  PF="$REPO_ROOT/scripts/design/preflight.sh"
  [ -f "$PF" ] || skip "preflight.sh missing (expected at scripts/design/preflight.sh)"
  mkdir -p node_modules/impeccable node_modules/.bin
  printf '{"name":"impeccable","version":"2.3.2"}' > node_modules/impeccable/package.json
  printf '#!/bin/sh\n' > node_modules/.bin/impeccable
  chmod +x node_modules/.bin/impeccable
  run bash "$PF" "$PWD"
  [ "$status" -eq 0 ]
  echo "$output" | grep -qE 'source=project bin=[^ ]*node_modules/\.bin/impeccable( |$)'
}

@test "no registry row runs a package launcher" {
  run bash -c "jq -r '.checks[].detection.command // empty' \"$REGISTRY\" | grep -cE '(^| )(npx|bunx|uvx|pnpm dlx|yarn dlx|pipx run|uv run) '"
  [ "$output" -eq 0 ]
}

@test "preflight accepts a global install at the pin when the target has none" {
  PF="$REPO_ROOT/scripts/design/preflight.sh"
  [ -f "$PF" ] || skip "preflight.sh missing (expected at scripts/design/preflight.sh)"
  mkdir -p global/impeccable
  printf '{"name":"impeccable","version":"2.3.2"}' > global/impeccable/package.json
  BLITZ_IMPECCABLE_GLOBAL_ROOT="$PWD/global" run bash "$PF" "$PWD"
  [ "$status" -eq 0 ]
  echo "$output" | grep -q 'semantic=OK source=global'
  ! echo "$output" | grep -q 'DESIGN_LANE_UNAVAILABLE'
}

@test "preflight flags a global install at the wrong version with a global hint" {
  PF="$REPO_ROOT/scripts/design/preflight.sh"
  [ -f "$PF" ] || skip "preflight.sh missing (expected at scripts/design/preflight.sh)"
  mkdir -p global/impeccable
  printf '{"name":"impeccable","version":"2.2.0"}' > global/impeccable/package.json
  BLITZ_IMPECCABLE_GLOBAL_ROOT="$PWD/global" run bash "$PF" "$PWD"
  [ "$status" -eq 0 ]
  echo "$output" | grep -q 'semantic=VERSION_MISMATCH source=global'
  echo "$output" | grep -q 'expected 2.3.2; install impeccable 2.3.2 globally'
  echo "$output" | grep -q 'DESIGN_LANE_UNAVAILABLE'
}

@test "preflight prefers the target project's copy over a global one" {
  # the project bin leads PATH, so the project's version is the one that executes.
  PF="$REPO_ROOT/scripts/design/preflight.sh"
  [ -f "$PF" ] || skip "preflight.sh missing (expected at scripts/design/preflight.sh)"
  mkdir -p node_modules/impeccable global/impeccable
  printf '{"name":"impeccable","version":"2.2.0"}' > node_modules/impeccable/package.json
  printf '{"name":"impeccable","version":"2.3.2"}' > global/impeccable/package.json
  BLITZ_IMPECCABLE_GLOBAL_ROOT="$PWD/global" run bash "$PF" "$PWD"
  echo "$output" | grep -q 'semantic=VERSION_MISMATCH source=project'
}

# --- Adapter detection (TEST-1: parse the DESIGN_ADAPTER token) ------------

# Emit the normalized token for the fixture in $PWD.
adapter_token() { bash "$REPO_ROOT/scripts/detect-stack.sh" 2>/dev/null | grep -oE 'DESIGN_ADAPTER [^`]*'; }

@test "detect-stack resolves tailwind-md3 from tailwind + --md-sys role tokens" {
  printf '{"dependencies":{"tailwindcss":"^4.0.0"}}' > package.json
  mkdir src; printf '.a{--md-sys-color-primary:#000}' > src/a.css
  run adapter_token
  echo "$output" | grep -q 'primary=tailwind-md3'
  echo "$output" | grep -q 'variant=v4'
}

@test "detect-stack: component framework wins over tailwind (vuetify primary)" {
  printf '{"dependencies":{"vuetify":"^3.5.0","tailwindcss":"^3.4.0"}}' > package.json
  run adapter_token
  echo "$output" | grep -q 'primary=vuetify'
  echo "$output" | grep -q 'variant=v3'
  echo "$output" | grep -q 'secondary=tailwind'   # tailwind layered, not primary
}

@test "detect-stack: vuetify v4 variant distinguished from v3" {
  printf '{"dependencies":{"vuetify":"^4.0.8"}}' > package.json
  run adapter_token
  echo "$output" | grep -q 'primary=vuetify'
  echo "$output" | grep -q 'variant=v4'
}

@test "detect-stack: quasar + tailwind flagged as incompatibility, not secondary" {
  printf '{"dependencies":{"quasar":"^2.14.0","tailwindcss":"^4.0.0"}}' > package.json
  run adapter_token
  echo "$output" | grep -q 'primary=quasar'
  echo "$output" | grep -q 'incompat=quasar+tailwind'
  ! echo "$output" | grep -q 'secondary=tailwind'
}

@test "detect-stack: no UI stack resolves to primary=none" {
  printf '{"dependencies":{"vue":"^3.4.0"}}' > package.json
  run adapter_token
  echo "$output" | grep -q 'primary=none'
}

# --- Layer gating (TEST-1: selection harness mirroring review --only design) -

# Rows fire iff adapter in inclusion(primary) AND relaxFor !contains primary.
# inclusion: none->{universal}; tailwind->{universal,tailwind};
# tailwind-md3->{universal,tailwind,tailwind-md3}; vuetify->{universal,vuetify};
# quasar->{universal,quasar}. Returns the fired design row ids.
select_design() {  # $1 = primary
  local primary="$1" incl
  case "$primary" in
    tailwind)     incl='["universal","tailwind"]' ;;
    tailwind-md3) incl='["universal","tailwind","tailwind-md3"]' ;;
    vuetify)      incl='["universal","vuetify"]' ;;
    quasar)       incl='["universal","quasar"]' ;;
    *)            incl='["universal"]' ;;
  esac
  jq -r --argjson incl "$incl" --arg p "$primary" '
    [.. | objects | select(.pillar=="design" and (.adapter as $a | $incl | index($a))
      and ((.reconciliation.relaxFor // []) | index($p) | not))] | .[].id' "$REGISTRY"
}

@test "Layer-0 universal rows fire on every stack" {
  for p in tailwind tailwind-md3 vuetify quasar none; do
    run select_design "$p"
    echo "$output" | grep -q 'design-side-tab'      # a Layer-0 universal slop row
  done
}

@test "Layer-2 MD3 rows NOT selected on a tailwind-only stack" {
  run select_design tailwind
  # md3 conformance rows are adapter:tailwind-md3, excluded for primary=tailwind
  ! echo "$output" | grep -q 'design-md3-typescale-conformance'
  ! echo "$output" | grep -q 'design-md3-elevation-conformance'
  # but the tailwind Layer-2 rows ARE selected
  echo "$output" | grep -q 'design-tw-legacy-v3-class'
}

@test "Layer-2 MD3 rows ARE selected on a tailwind-md3 stack" {
  run select_design tailwind-md3
  echo "$output" | grep -q 'design-md3-typescale-conformance'
  echo "$output" | grep -q 'design-tw-legacy-v3-class'   # composite: tailwind rows too
}

@test "reconciliation suppresses bounce-easing-static on tailwind-md3 and quasar" {
  run select_design tailwind-md3
  ! echo "$output" | grep -q 'design-bounce-easing-static'
  run select_design quasar
  ! echo "$output" | grep -q 'design-bounce-easing-static'
  run select_design tailwind
  echo "$output" | grep -q 'design-bounce-easing-static'   # fires where not relaxed
}

# --- impeccable exit contract ----------------------------------------------
# impeccable exits 0 with `[]` when clean and 2 with the findings JSON when it
# finds anything, the inverse of the generic command shape, where 2 means a
# broken detector. Without a per-row contract every finding is scored `error`.

@test "every row that runs impeccable declares exit 2 as the finding case" {
  run jq -r '.checks[] | select((.detection.command // "") | test("impeccable detect"))
             | select(.detection.exit != {"pass":[0],"finding":[2],"error":[1]}) | .id' "$REGISTRY"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ "$(jq '[.checks[] | select((.detection.command // "") | test("impeccable detect"))] | length' "$REGISTRY")" -gt 0 ]
}

@test "the registry validator rejects an impeccable row without the contract" {
  jq '(.checks[] | select(.id=="design-side-tab") | .detection) |= del(.exit)' "$REGISTRY" > bad.json
  run bash "$REPO_ROOT/hooks/scripts/check-registry-validate.sh" "$PWD/bad.json"
  [ "$status" -ne 0 ]
  echo "$output" | grep -q 'design-side-tab: runs `impeccable detect`'
}

@test "the installed impeccable CLI still honours the declared contract" {
  # Guards the pin: if a future impeccable changes its exit codes, this fails
  # instead of the design lane silently misreading every run.
  command -v impeccable >/dev/null || skip "impeccable not installed"
  # On PATH is not the same as runnable: a version-manager shim (mise, asdf)
  # with no version selected exits 1 before impeccable starts, which would
  # read here as a contract break.
  impeccable --version >/dev/null 2>&1 || skip "impeccable on PATH but does not run (unresolved shim?)"
  printf '<style>.c{border-radius:8px;border-left:4px solid #6366f1}</style><div class="c">x</div>\n' > finding.html
  printf '<p>plain</p>\n' > clean.html
  run impeccable detect --json finding.html
  [ "$status" -eq 2 ]
  echo "$output" | jq -e 'length > 0'
  run impeccable detect --json clean.html
  [ "$status" -eq 0 ]
  echo "$output" | jq -e 'length == 0'
}
