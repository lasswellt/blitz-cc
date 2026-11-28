#!/usr/bin/env bash
# stop-turn.sh: non-blocking turn-end hook (Stop event, E-040 S2)
#
# Never blocks (no decision JSON, always exit 0). The blocking verification
# gate is a separate script (stop-gate.sh, E-042) so this one stays a pure
# heartbeat. Patches the session record only: state:"idle", last_activity now
# (no-op when absent). It never reads, truncates or delivers the mailbox;
# pending mailbox lines are delivered by blitz_mailbox_drain on the next
# /blitz:* command or session start.
# Does NOT read or store last_assistant_message (containment: TB-1).
set -euo pipefail
. "$(dirname "$0")/_lib/common.sh"

INPUT=$(cat 2>/dev/null || echo "{}")
ROOT=$(blitz_find_root || true)
SESSIONS_DIR="$ROOT/.cc-sessions"
mkdir -p "$SESSIONS_DIR"

SESSION_ID=$(blitz_extract session_id)
[ -z "$SESSION_ID" ] && SESSION_ID=$(blitz_session_id)

blitz_session_update "$SESSION_ID" '.state = "idle" | .last_activity = $now'


exit 0
