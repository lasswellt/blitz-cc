#!/usr/bin/env bash
# pre-commit-validate.sh: PreToolUse guard (Bash|PowerShell) that validates the staged
# files when the command is a `git commit`. BLOCKING, and fail-closed like every
# other blocking guard: blitz_guard_input exits 2 when jq is missing or the payload
# is not a JSON object, and hooks.json wires it with onFailure: "block".
#
# Blocks (exit 2): a staged secret, key or credential file; SKILL.md frontmatter
# violations; version drift on a bump commit; check-registry schema violations; a
# protocol head over its byte cap or without its .reference.md sibling; an
# unresolved section citation. Banned code patterns and broken markdown links warn
# only. Any other command passes without touching the index. Version sync, the
# registry schema, link check, protocol caps and section refs run only when the
# repo being committed is blitz itself (see IS_BLITZ_REPO below).
# Containment: environment-layer guard (user-misuse). Canonical posture: /_shared/security.md.
# Exit 0 = allow, Exit 2 = block
set -euo pipefail
. "$(dirname "$0")/_lib/common.sh"

INPUT=$(cat)
blitz_guard_input pre-commit-validate
COMMAND=$(printf '%s' "$INPUT" | jq -r '.tool_input.command // ""' 2>/dev/null || true)

# Only trigger if the command contains 'git commit'
if [[ "$COMMAND" != *"git commit"* ]]; then
  exit 0
fi

# Get staged files (Added, Copied, Modified)
STAGED_FILES=$(git diff --cached --name-only --diff-filter=ACM 2>/dev/null || true)

if [[ -z "$STAGED_FILES" ]]; then
  exit 0
fi

BLOCKED=0
WARNED=0

# --- Check for secret/sensitive files ---
while IFS= read -r file; do
  [[ -z "$file" ]] && continue
  basename_file=$(basename "$file")
  dir_file=$(dirname "$file")

  # .env files (but not .env.example or .env.development)
  if [[ "$basename_file" =~ ^\.env$ || "$basename_file" =~ ^\.env\. ]]; then
    if [[ "$basename_file" != ".env.example" && \
          "$basename_file" != ".env.development" && \
          "$basename_file" != ".env.test" && \
          "$basename_file" != ".env.production.example" ]]; then
      echo "BLOCKED: Secret file staged: $file" >&2
      BLOCKED=$((BLOCKED + 1))
      continue
    fi
  fi

  # Files with secret/credential in the name
  if [[ "$basename_file" == *secret* || "$basename_file" == *credential* ]]; then
    echo "BLOCKED: Sensitive file staged: $file" >&2
    BLOCKED=$((BLOCKED + 1))
    continue
  fi

  # Key/certificate files
  if [[ "$basename_file" =~ \.(pem|key)$ ]]; then
    echo "BLOCKED: Key file staged: $file" >&2
    BLOCKED=$((BLOCKED + 1))
    continue
  fi

  # Service account JSON files
  if [[ "$basename_file" =~ ^service-account.*\.json$ ]]; then
    echo "BLOCKED: Service account file staged: $file" >&2
    BLOCKED=$((BLOCKED + 1))
    continue
  fi
done <<< "$STAGED_FILES"

# If secret files found, block the commit
if [[ "$BLOCKED" -gt 0 ]]; then
  echo "Commit blocked: $BLOCKED secret/sensitive file(s) in staging area." >&2
  exit 2
fi

# --- Check for banned code patterns (warn, don't block) ---
BANNED_PATTERNS=(
  'return \{\}'
  'return \[\]'
  'return null'
  "throw new Error\('Not implemented'\)"
  "throw new Error\('TODO'\)"
  '//\s*TODO:\s*implement'
  '//\s*FIXME'
  '//\s*PLACEHOLDER'
  '//\s*STUB'
  'console\.log'
  'catch\s*\([^)]*\)\s*\{\s*\}'
  '\(\)\s*=>\s*\{\s*\}'
)

BANNED_LABELS=(
  "return {} placeholder"
  "return [] placeholder"
  "return null placeholder"
  "throw Not implemented"
  "throw TODO"
  "TODO: implement"
  "FIXME"
  "PLACEHOLDER"
  "STUB"
  "console.log"
  "empty catch block"
  "no-op handler"
)

while IFS= read -r file; do
  [[ -z "$file" ]] && continue
  # Only check source files for code patterns
  if [[ ! "$file" =~ \.(ts|tsx|js|jsx|vue|py|rb|go|rs|java)$ ]]; then
    continue
  fi
  [[ ! -f "$file" ]] && continue

  for i in "${!BANNED_PATTERNS[@]}"; do
    matches=$(grep -nE "${BANNED_PATTERNS[$i]}" "$file" 2>/dev/null || true)
    if [[ -n "$matches" ]]; then
      while IFS= read -r match; do
        lineno="${match%%:*}"
        echo "WARNING: ${BANNED_LABELS[$i]} ($file:$lineno)" >&2
        WARNED=$((WARNED + 1))
      done <<< "$matches"
    fi
  done
done <<< "$STAGED_FILES"

if [[ "$WARNED" -gt 0 ]]; then
  echo "Warning: $WARNED banned pattern(s) found in staged files (commit allowed)." >&2
fi

# --- Check SKILL.md frontmatter conformance for staged SKILL.md files ---
STAGED_SKILLS=$(echo "$STAGED_FILES" | grep -E '^skills/[^/]+/SKILL\.md$' || true)
if [[ -n "$STAGED_SKILLS" ]]; then
  LINT_SCRIPT="${CLAUDE_PLUGIN_ROOT:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}/hooks/scripts/skill-frontmatter-validate.sh"
  if [[ -x "$LINT_SCRIPT" ]]; then
    LINT_EXIT=0
    # shellcheck disable=SC2086
    LINT_OUTPUT=$(echo "$STAGED_SKILLS" | xargs "$LINT_SCRIPT" 2>&1) || LINT_EXIT=$?
    if [[ "$LINT_EXIT" -ne 0 ]]; then
      echo "" >&2
      echo "$LINT_OUTPUT" >&2
      echo "BLOCKED: SKILL.md frontmatter violations in staged files." >&2
      echo "  See .claude/rules/skills.md for the authoring contract." >&2
      exit 2
    fi
  fi
fi

# --- Plugin-internal checks: only when the repo being committed IS blitz ---
# Version sync, registry schema, link check, protocol caps and section refs check
# the plugin's own files. In a consumer project they would measure the installed
# plugin copy (CLAUDE_PLUGIN_ROOT), not the commit, and could block every commit
# there for a defect the user cannot fix (3.16.2: loop.md over its cap). They
# resolve from the repo's own tree, never from CLAUDE_PLUGIN_ROOT.
REPO_ROOT=$(git rev-parse --show-toplevel 2>/dev/null || pwd)
IS_BLITZ_REPO=0
if [[ -d "$REPO_ROOT/skills/_shared" ]] && \
   jq -e '.name == "blitz"' "$REPO_ROOT/.claude-plugin/plugin.json" >/dev/null 2>&1; then
  IS_BLITZ_REPO=1
fi
[[ "$IS_BLITZ_REPO" -eq 1 ]] || exit 0

# --- Check for version-reference drift ---
# Runs on every commit. Warning-only on regular commits; blocks on commits
# that touch .claude-plugin/plugin.json (those are version-bump commits and
# drifted files in the same commit are an explicit bug).
VERSION_SYNC_SCRIPT="$REPO_ROOT/scripts/check-version-sync.sh"
# Fail loudly when the script is missing rather than silently skipping.
# Earlier silent `-x` guard let the version-drift gate no-op for an unknown
# duration when the script vanished. Surface the gap so it gets fixed.
if [[ ! -f "$VERSION_SYNC_SCRIPT" ]]; then
  echo "[pre-commit] WARN: $VERSION_SYNC_SCRIPT not found; version-drift gate disabled." >&2
  echo "[pre-commit]       Restore the script or remove this check from pre-commit-validate.sh." >&2
elif [[ ! -x "$VERSION_SYNC_SCRIPT" ]]; then
  echo "[pre-commit] WARN: $VERSION_SYNC_SCRIPT not executable; fix with chmod +x." >&2
fi
if [[ -x "$VERSION_SYNC_SCRIPT" ]]; then
  SYNC_EXIT=0
  SYNC_OUTPUT=$("$VERSION_SYNC_SCRIPT" 2>&1) || SYNC_EXIT=$?

  if [[ "$SYNC_EXIT" -ne 0 ]]; then
    echo "" >&2
    echo "$SYNC_OUTPUT" >&2

    # Is plugin.json in this commit? If yes, this is a bump commit: block.
    if echo "$STAGED_FILES" | grep -qF ".claude-plugin/plugin.json"; then
      echo "" >&2
      echo "BLOCKED: version-bump commit has drifted version references." >&2
      echo "  This commit stages .claude-plugin/plugin.json but other files are not in sync." >&2
      echo "  Update the drifted files listed above and re-stage, or skip this check" >&2
      echo "  with an explicit --no-verify if this is intentional." >&2
      exit 2
    fi

    # Non-bump commit: warn only. The drift will be fixed in a future commit.
    echo "  (This is a warning; commit allowed. Drift will be re-flagged on every commit until fixed.)" >&2
  fi
fi

# --- Check check-registry.json schema when staged (block on violation) ---
if echo "$STAGED_FILES" | grep -qE '^skills/_shared/check-registry\.json$'; then
  REG_SCRIPT="$REPO_ROOT/hooks/scripts/check-registry-validate.sh"
  if [[ -x "$REG_SCRIPT" ]]; then
    REG_EXIT=0
    REG_OUTPUT=$("$REG_SCRIPT" 2>&1) || REG_EXIT=$?
    if [[ "$REG_EXIT" -ne 0 ]]; then
      echo "" >&2
      echo "$REG_OUTPUT" >&2
      echo "BLOCKED: check-registry.json schema violations (see skills/_shared/quality.md)." >&2
      exit 2
    fi
  fi
fi

# --- Check for broken markdown links (warn-only) ---
LINK_SCRIPT="$REPO_ROOT/hooks/scripts/markdown-link-validate.sh"
if [[ -x "$LINK_SCRIPT" ]]; then
  LINK_EXIT=0
  LINK_OUTPUT=$("$LINK_SCRIPT" 2>&1) || LINK_EXIT=$?
  if [[ "$LINK_EXIT" -ne 0 ]]; then
    echo "" >&2
    echo "$LINK_OUTPUT" >&2
    echo "  (Warning; commit allowed. Fix broken links and re-stage.)" >&2
  fi
fi

# --- Protocol head byte caps (block on regrowth) ---
# Each skills/_shared/<name>.md is the contract EVERY consumer loads, and its
# .reference.md is loaded on demand. Without a cap the heads drift back toward
# the 141 KB the six protocols cost before 3.1.0, when one /blitz:build that
# followed its own cross-references pulled ~41.5K tokens of protocol before
# reading a line of project code. Raise a cap only by moving content out.
PROTO_ROOT="$REPO_ROOT/skills/_shared"
proto_cap() {
  local name="$1" cap="$2" f="$PROTO_ROOT/$1.md" size
  [[ -f "$f" ]] || return 0
  size=$(wc -c < "$f" | tr -d ' ')
  if [[ "$size" -gt "$cap" ]]; then
    echo "" >&2
    echo "BLOCKED: skills/_shared/$name.md is ${size}B, over its ${cap}B contract cap." >&2
    echo "  Move the detail into skills/_shared/$name.reference.md and link it from the head." >&2
    echo "  The head is what every skill loads on every invocation; the reference is on demand." >&2
    return 1
  fi
  return 0
}
PROTO_FAIL=0
proto_cap loop     9500  || PROTO_FAIL=1
# agents.md grew past 8,000 B in 3.14.0 (model and effort tables); 15000 is the SKILL.md body cap, and a trim back toward 8,000 is still owed.
proto_cap agents   15000 || PROTO_FAIL=1
proto_cap quality  7500  || PROTO_FAIL=1
proto_cap sessions 10000 || PROTO_FAIL=1
proto_cap security 12000 || PROTO_FAIL=1
proto_cap output   7500  || PROTO_FAIL=1
[[ "$PROTO_FAIL" -eq 1 ]] && exit 2

# Every protocol head must have its reference sibling and point at it.
for n in loop agents quality sessions security output; do
  [[ -f "$PROTO_ROOT/$n.md" ]] || continue
  if [[ ! -f "$PROTO_ROOT/$n.reference.md" ]]; then
    echo "BLOCKED: skills/_shared/$n.md has no $n.reference.md sibling." >&2
    exit 2
  fi
  if ! grep -q "$n.reference.md" "$PROTO_ROOT/$n.md"; then
    echo "BLOCKED: skills/_shared/$n.md does not link its reference; the tail would be unreachable." >&2
    exit 2
  fi
done

# --- Section references resolve (block on drift) ---
# The head/reference split moves sections between files; a "§N" citation can
# stop resolving while its link still does, which is why link validation alone
# missed three rounds of this.
REFS_SCRIPT="$REPO_ROOT/scripts/check-section-refs.sh"
if [[ -x "$REFS_SCRIPT" ]]; then
  REFS_OUT=$("$REFS_SCRIPT" 2>&1) || {
    echo "" >&2
    echo "$REFS_OUT" >&2
    echo "BLOCKED: unresolved section citation(s)." >&2
    exit 2
  }
fi

# No secrets found: allow the commit
exit 0
