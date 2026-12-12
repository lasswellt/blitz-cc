#!/usr/bin/env bash
set -uo pipefail
# Detect project tech stack for adaptive skill behavior
# Output is injected into skill context via !`bash ${CLAUDE_PLUGIN_ROOT}/scripts/detect-stack.sh`
#
# Language stacks and toolchain lanes are recomputed on every call (a handful of
# file-existence tests; a cached list would miss a language added minutes ago).
# The design-adapter profile below them is cached by content, not by clock:
# .cc-sessions/index/stack-profile.<key>, where <key> hashes every input the profile
# reads (the manifests, configs and lockfiles below, the presence of functions/, the
# git index of src/ plus the content of its modified and untracked files, and this script). An edit to any of them misses the
# cache on the next call; nothing else expires it. Outside git, a project with a src/
# directory is never cached (its greps cannot be keyed cheaply).
# BLITZ_STACK_CACHE=0 bypasses the cache.

INDEX_DIR=".cc-sessions/index"

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SELF="$SELF_DIR/$(basename "${BASH_SOURCE[0]}")"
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

# Inputs of the profile below. Keep in step with the detection body.
PROFILE_INPUTS="package.json nuxt.config.ts nuxt.config.js vite.config.ts vue.config.js
quasar.config.js quasar.config.ts src/css/quasar.variables.scss firebase.json nx.json
pnpm-workspace.yaml turbo.json Cargo.toml go.work pom.xml build.gradle build.gradle.kts
pnpm-lock.yaml yarn.lock bun.lockb package-lock.json uv.lock poetry.lock Pipfile.lock
requirements.txt Cargo.lock go.sum Gemfile.lock composer.lock pytest.ini pyproject.toml go.mod"

hash_file() {  # content hash of one file: git's blob id, else cksum
  git hash-object -- "$1" 2>/dev/null || cksum < "$1" 2>/dev/null | awk '{print $1 "-" $2}'
}
sha_stdin() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum | cut -c1-16
  elif command -v shasum >/dev/null 2>&1; then shasum -a 256 | cut -c1-16
  else cksum | awk '{print $1}'; fi
}
profile_key() {  # prints the cache key, or nothing when the profile cannot be keyed
  local f in_git=0
  git rev-parse --is-inside-work-tree >/dev/null 2>&1 && in_git=1
  if [ -d src ] && [ "$in_git" = 0 ]; then return 0; fi
  {
    echo "self:$(hash_file "$SELF")"
    for f in $PROFILE_INPUTS; do [ -f "$f" ] && echo "$f:$(hash_file "$f")"; done
    [ -d functions ] && echo "dir:functions"
    [ -d backend/functions ] && echo "dir:backend/functions"
    if [ -d src ]; then
      echo "src-index:$(git ls-files -s -- src 2>/dev/null | sha_stdin)"
      # modified and untracked files by content: a status line alone stays the same
      # across repeated edits to the same file
      echo "src-worktree:$(git ls-files -z -m -o --exclude-standard -- src 2>/dev/null \
        | xargs -0 git hash-object -- 2>/dev/null | sha_stdin)"
    fi
  } | sha_stdin
}

KEY=""
[ "${BLITZ_STACK_CACHE:-1}" = "0" ] || KEY=$(profile_key)
CACHE_FILE=""
if [ -n "$KEY" ]; then
  CACHE_FILE="$INDEX_DIR/stack-profile.$KEY"
  if [ -f "$CACHE_FILE" ]; then cat "$CACHE_FILE"; exit 0; fi
fi

# Generate fresh detection
PROFILE=$(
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
}
)
[ -n "$PROFILE" ] && printf '%s\n' "$PROFILE"
rm -f .cc-sessions/stack-profile.cache 2>/dev/null   # the pre-3.21 one-hour TTL cache
if [ -n "$CACHE_FILE" ] && mkdir -p "$INDEX_DIR" 2>/dev/null; then
  part="$INDEX_DIR/.stack-profile.$$"
  if printf '%s\n' "$PROFILE" > "$part" 2>/dev/null && mv -f "$part" "$CACHE_FILE" 2>/dev/null; then
    for old in "$INDEX_DIR"/stack-profile.*; do
      [ "$old" = "$CACHE_FILE" ] || rm -f "$old" 2>/dev/null
    done
  fi
  rm -f "$part" 2>/dev/null
fi

exit 0
