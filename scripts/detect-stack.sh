#!/usr/bin/env bash
set -uo pipefail
# Detect project tech stack for adaptive skill behavior
# Output is injected into skill context via !`bash ${CLAUDE_PLUGIN_ROOT}/scripts/detect-stack.sh`
# The design-adapter profile is cached for 1 hour in .cc-sessions/stack-profile.cache;
# language stacks are recomputed on every call (see below).

CACHE_FILE=".cc-sessions/stack-profile.cache"
CACHE_TTL=3600  # 1 hour in seconds

# Language stacks come from the toolchain table and are computed fresh on every
# call, never cached: detection is a handful of file-existence tests, and a
# cached list would miss a language added minutes ago. Everything below this
# line is the Node/Vue-specific design-adapter profile, which stays cached.
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOOLCHAIN="${CLAUDE_PLUGIN_ROOT:-$(cd "$SELF_DIR/.." && pwd)}/scripts/toolchain.sh"
emit_stacks() {
  local stacks=""
  [ -f "$TOOLCHAIN" ] && stacks=$(bash "$TOOLCHAIN" stacks 2>/dev/null | paste -sd, - 2>/dev/null)
  echo "## Detected Stack Profile"
  echo "- **Language stacks**: ${stacks:-none detected}"
  if [ -n "$stacks" ] && [ -f "$TOOLCHAIN" ]; then
    local lanes
    lanes=$(bash "$TOOLCHAIN" lanes 2>/dev/null | awk -F'\t' '{printf "%s:%s ", $1, $3}')
    [ -n "$lanes" ] && echo "- **Toolchain lanes**: ${lanes% }"
  fi
}
emit_stacks

# Check cache: use if exists and not expired
if [ -f "$CACHE_FILE" ]; then
  if [ "$(uname)" = "Darwin" ]; then
    CACHE_MTIME=$(stat -f %m "$CACHE_FILE" 2>/dev/null || echo "0")
  else
    CACHE_MTIME=$(stat -c %Y "$CACHE_FILE" 2>/dev/null || echo "0")
  fi
  NOW=$(date +%s)
  AGE=$(( NOW - CACHE_MTIME ))
  if [ "$AGE" -lt "$CACHE_TTL" ]; then
    cat "$CACHE_FILE"
    exit 0
  fi
fi

# Generate fresh detection
{
# Framework
if [ -f "nuxt.config.ts" ] || [ -f "nuxt.config.js" ]; then
  echo "- **Framework**: Nuxt 3"
elif [ -f "vite.config.ts" ] || [ -f "vue.config.js" ]; then
  echo "- **Framework**: Vue 3 (Vite)"
else
  echo "- **Framework**: Unknown"
fi

# UI Framework (from package.json)
if [ -f "package.json" ]; then
  if grep -q '"tailwindcss"' package.json 2>/dev/null; then
    echo "- **UI Framework**: Tailwind CSS"
  elif grep -q '"quasar"' package.json 2>/dev/null; then
    echo "- **UI Framework**: Quasar"
  elif grep -q '"vuetify"' package.json 2>/dev/null; then
    echo "- **UI Framework**: Vuetify"
  else
    echo "- **UI Framework**: None detected"
  fi
fi

# Adapter Stack (design pillar): precedence-correct selector.
# Spec: docs/integrations/impeccable/adapter-detection.md. Unlike the UI Framework
# block above, a component framework (Quasar/Vuetify) wins over Tailwind, and
# Quasar+Tailwind is flagged as an incompatibility rather than mislabeled Tailwind.
if [ -f "package.json" ]; then
  PKG="$(cat package.json)"
  _has() { printf '%s' "$PKG" | grep -q "\"$1\""; }
  _ver() { printf '%s' "$PKG" | tr ',' '\n' | grep -E "\"$1\"[[:space:]]*:" | grep -oE '[0-9]+' | head -1; }
  MD3=""
  if _has "@material/web" || _has "@material/material-color-utilities" || _has "material-color-utilities"; then
    MD3="dep"
  elif grep -rqsE -- "--md-sys-(color|typescale|shape)" src 2>/dev/null; then
    MD3="token"
  fi
  PRIMARY="none"; VARIANT=""; SECONDARY=""; SECONDARY_ID="none"; INCOMPAT=""; CONF="low"
  if _has "quasar"; then
    PRIMARY="quasar"; CONF="medium"
    { [ -f "quasar.config.js" ] || [ -f "quasar.config.ts" ] || [ -f "src/css/quasar.variables.scss" ]; } && CONF="high"
    _has "tailwindcss" && INCOMPAT="quasar+tailwind"
  elif _has "vuetify" || _has "@vuetify/v0"; then
    PRIMARY="vuetify"; CONF="medium"
    if _has "@vuetify/v0"; then VARIANT="v0"
    else case "$(_ver vuetify)" in 4) VARIANT="v4";; 3) VARIANT="v3";; *) VARIANT="v?";; esac; fi
    grep -rqs "createVuetify" src 2>/dev/null && CONF="high"
    _has "tailwindcss" && { SECONDARY="tailwind (layout only; color owned by Vuetify)"; SECONDARY_ID="tailwind"; }
  elif _has "tailwindcss" && [ -n "$MD3" ]; then
    PRIMARY="tailwind-md3"; CONF="high"
    case "$(_ver tailwindcss)" in 4) VARIANT="tw4";; 3) VARIANT="tw3";; esac
  elif _has "tailwindcss"; then
    PRIMARY="tailwind"; CONF="medium"
    case "$(_ver tailwindcss)" in 4) VARIANT="v4";; 3) VARIANT="v3";; esac
    grep -rqsE '@import +"tailwindcss"|@theme' src 2>/dev/null && CONF="high"
  fi
  echo "- **Adapter (primary)**: ${PRIMARY}${VARIANT:+ ($VARIANT)}"
  [ -n "$SECONDARY" ] && echo "- **Adapter (secondary)**: $SECONDARY"
  [ -n "$INCOMPAT" ] && echo "- **Adapter conflict**: $INCOMPAT (class collisions + unlayered-CSS specificity war); do NOT recommend Tailwind theming on Quasar"
  echo "- **Adapter confidence**: $CONF"
  # Normalized machine token (stable, single-line, parseable). variant codes
  # collapsed to vN/none; consumers (check --only design, audit --pillar design,
  # hooks/tests/design-pillar.bats) parse THIS line, not the prose above.
  TOK_VARIANT="${VARIANT:-none}"; TOK_VARIANT="${TOK_VARIANT/tw/v}"   # tw4->v4, tw3->v3
  echo "- **Design Adapter (token)**: \`DESIGN_ADAPTER primary=${PRIMARY} variant=${TOK_VARIANT} secondary=${SECONDARY_ID} incompat=${INCOMPAT:-none} confidence=${CONF}\`"
  echo "- **Design lanes**: Layer 0 universal slop always on; Layer 1/2 conformance gated to the primary${SECONDARY:+ + secondary}"
fi

# Firebase
if [ -f "firebase.json" ]; then
  echo "- **Backend**: Firebase/GCP"
  if [ -d "functions" ] || [ -d "backend/functions" ]; then
    echo "- **Cloud Functions**: Yes"
  fi
fi

# Monorepo / Build
if [ -f "nx.json" ]; then
  echo "- **Build System**: Nx monorepo"
elif [ -f "pnpm-workspace.yaml" ]; then
  echo "- **Build System**: pnpm workspaces"
elif [ -f "turbo.json" ]; then
  echo "- **Build System**: Turborepo"
elif [ -f "Cargo.toml" ] && grep -q '^\[workspace\]' Cargo.toml 2>/dev/null; then
  echo "- **Build System**: Cargo workspace"
elif [ -f "go.work" ]; then
  echo "- **Build System**: Go workspace"
elif [ -f "pom.xml" ]; then
  echo "- **Build System**: Maven"
elif [ -f "build.gradle" ] || [ -f "build.gradle.kts" ]; then
  echo "- **Build System**: Gradle"
elif [ -f "package.json" ]; then
  echo "- **Build System**: Single package"
fi

# Package manager / dependency manager
if [ -f "pnpm-lock.yaml" ]; then echo "- **Package Manager**: pnpm"
elif [ -f "yarn.lock" ]; then echo "- **Package Manager**: yarn"
elif [ -f "bun.lockb" ]; then echo "- **Package Manager**: bun"
elif [ -f "package-lock.json" ]; then echo "- **Package Manager**: npm"
fi
if [ -f "uv.lock" ]; then echo "- **Python Deps**: uv"
elif [ -f "poetry.lock" ]; then echo "- **Python Deps**: poetry"
elif [ -f "Pipfile.lock" ]; then echo "- **Python Deps**: pipenv"
elif [ -f "requirements.txt" ]; then echo "- **Python Deps**: pip/requirements.txt"
fi
[ -f "Cargo.lock" ] && echo "- **Rust Deps**: cargo"
[ -f "go.sum" ] && echo "- **Go Deps**: go modules"
[ -f "Gemfile.lock" ] && echo "- **Ruby Deps**: bundler"
[ -f "composer.lock" ] && echo "- **PHP Deps**: composer"

# Test runners outside the Node ecosystem
{ [ -f "pytest.ini" ] || grep -qs 'pytest' pyproject.toml 2>/dev/null; } && echo "- **Testing**: pytest"
[ -f "Cargo.toml" ] && echo "- **Testing**: cargo test"
[ -f "go.mod" ] && echo "- **Testing**: go test"

# Validation, testing, state
if [ -f "package.json" ]; then
  grep -q '"zod"' package.json 2>/dev/null && echo "- **Validation**: Zod"
  grep -q '"vitest"' package.json 2>/dev/null && echo "- **Testing**: Vitest"
  grep -q '"jest"' package.json 2>/dev/null && echo "- **Testing**: Jest"
  grep -q '"pinia"' package.json 2>/dev/null && echo "- **State**: Pinia"
  grep -q '"vuefire"' package.json 2>/dev/null && echo "- **Firestore Binding**: VueFire"
  grep -q '"xstate"' package.json 2>/dev/null && echo "- **State Machines**: XState"
fi

# Authorization
if [ -f "package.json" ]; then
  grep -q '"@openfga"' package.json 2>/dev/null && echo "- **Authorization**: OpenFGA"
fi
} | { mkdir -p "$(dirname "$CACHE_FILE")" 2>/dev/null || true; tee "$CACHE_FILE" 2>/dev/null || true; }

exit 0
