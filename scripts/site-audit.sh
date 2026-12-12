#!/usr/bin/env bash
# site-audit.sh: entry point for /blitz:site-audit collectors (read-only website audit).
#
# Usage:
#   site-audit.sh <subcommand> [--url <url>] [--out <dir>] [--rate <req/s>] [--stub-writes]
#                              [--allow-third-party] [--max-pages N] [--resume] [subcommand flags]
#   site-audit.sh help                       this text (exit 0)
#
# Subcommands (each runs node scripts/site-audit/<subcommand>.mjs):
#   doctor       Playwright/Chromium/axe/Lighthouse availability, target reachability, robots.txt; writes state/run.json
#   crawl        same-origin breadth-first crawl; writes state/pages.json
#   sweep        per-page panel and control sweep; writes state/interactions.jsonl
#   discover     alternates crawl and sweep to a fixed point; writes state/rounds.jsonl
#   capture      full-page shots per page x viewport x scheme; writes screenshots/index.json
#   probe        DOM, page, scheme and a11y probes from registry.json; writes state/probes.jsonl
#   fingerprint  computed-style signatures and clusters; writes state/fingerprints.json
#   vitals       Core Web Vitals (Lighthouse when local, CDP otherwise); writes state/vitals.json
#   seo          metadata, structured data, sitemap diff, broken links; writes state/seo.json
#   sheet        HTML contact sheets; writes visual-drift.html and screenshots/index.md
#   regression   Playwright regression suite; writes regression/
#   coverage     coverage matrix; --check gates completion
#
# Defaults: --out docs/audits/website/<host> under the current directory; --rate 2; --max-pages 200.
# Every browser context blocks every method other than GET/HEAD/OPTIONS (or stubs them with --stub-writes), beacons,
# WebSockets, new windows and analytics hosts.
# The interface is documented in scripts/site-audit/CONTRACT.md. Run with </dev/null from a non-tty shell.
#
# Exit: 0 ok · 2 usage · 3 tool missing (skip) · 4 gate failed
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../hooks/scripts/_lib/common.sh
. "$SCRIPT_DIR/../hooks/scripts/_lib/common.sh" || { echo "site-audit.sh: cannot load hooks/scripts/_lib/common.sh" >&2; exit 2; }

SUBCOMMANDS="doctor crawl sweep discover capture probe fingerprint vitals seo sheet regression coverage"

usage() { sed -n '2,/^# Exit:/p' "$0" | sed 's/^# \{0,1\}//'; }

if [ $# -eq 0 ]; then
  usage >&2
  exit 2
fi

sub="$1"
shift
case "$sub" in
  help|-h|--help) usage; exit 0 ;;
esac

known=0
for s in $SUBCOMMANDS; do
  if [ "$s" = "$sub" ]; then known=1; break; fi
done
if [ "$known" -ne 1 ]; then
  echo "site-audit.sh: unknown subcommand '$sub' (expected one of: $SUBCOMMANDS)" >&2
  exit 2
fi

if ! command -v node >/dev/null 2>&1; then
  echo "site-audit.sh: node not found on PATH; site-audit needs Node.js 18 or newer (skip)" >&2
  exit 3
fi
node_major=$(node -p 'process.versions.node.split(".")[0]' 2>/dev/null || echo 0)
if [ "${node_major:-0}" -lt 18 ]; then
  echo "site-audit.sh: Node.js $node_major is too old; site-audit needs 18 or newer (skip)" >&2
  exit 3
fi

module="$SCRIPT_DIR/site-audit/$sub.mjs"
if [ ! -f "$module" ]; then
  echo "site-audit.sh: subcommand '$sub' is not available in this install ($module missing) (skip)" >&2
  exit 3
fi

status=0
node "$module" "$@" || status=$?
case "$status" in
  0|2|3|4) exit "$status" ;;
  *) echo "site-audit.sh: $sub failed with exit $status" >&2; exit "$status" ;;
esac
