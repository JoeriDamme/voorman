#!/usr/bin/env bash
#
# factory-attention.sh — one-line attention summary for the Herdr status bar.
#
# Prints "factory: N blocked" when a roster agent is blocked (waiting for
# input) and nothing otherwise: Herdr clears a tab_bar_right command entry
# on empty output, so the indicator appears only when there is something
# to look at.
#
# Usage:
#   factory-attention.sh     (no arguments; designed to run on an interval
#                            from ui.tab_bar_right — see
#                            config/sidebar-snippet.toml)
#
# Never fails: any Herdr or config error prints nothing and exits 0 — a
# status-bar entry must not be a failure surface.
# Compatible with bash 3.2 (macOS system bash).

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

command -v jq >/dev/null 2>&1 || exit 0
command -v herdr >/dev/null 2>&1 || exit 0

# Server down / no agents: stay silent.
AGENTS_JSON="$(herdr agent list 2>/dev/null)" || exit 0

# Roster comes from the blueprint, resolved via the script's own repo root —
# this script runs from an arbitrary cwd (tab_bar_right commands inherit the
# focused pane's working directory).
ROSTER_JSON="$(python3 "$ROOT/scripts/lib/factory-config.py" 2>/dev/null \
  | jq -c '[.roles[].id]' 2>/dev/null)" || exit 0

blocked="$(jq -r --argjson roster "$ROSTER_JSON" '
  [ .result.agents[]
    | select(.name as $n | ($roster | index($n)) != null)
    | select(.agent_status == "blocked") ]
  | length' <<<"$AGENTS_JSON" 2>/dev/null)" || exit 0

if [[ "$blocked" =~ ^[0-9]+$ ]] && [[ "$blocked" -gt 0 ]]; then
  printf 'factory: %s blocked\n' "$blocked"
fi
exit 0