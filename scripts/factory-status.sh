#!/usr/bin/env bash
#
# factory-status.sh — show the state of every factory role.
#
# Usage:
#   factory-status.sh [workspace-label]
#
# Without a label, lists all roster agents across all workspaces. With a
# label, scopes the table to that workspace and shows its layout summary.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/herdr.sh
source "$ROOT/scripts/lib/herdr.sh"

LABEL="${1:-}"

hr::require jq herdr
hr::server_ready || hr::die "no reachable Herdr server"

CONFIG_JSON="$(python3 "$ROOT/scripts/lib/factory-config.py" --project "$PWD" --with all)"
ROSTER="$(jq -r '.roles[].id' <<<"$CONFIG_JSON")"

# Roster membership check + join agent list against the roster.
AGENTS_JSON="$(herdr agent list)"

printf '%-14s %-10s %-9s %-8s %s\n' "ROLE" "KIND" "STATUS" "PANE" "WORKSPACE"
printf '%s\n' "--------------------------------------------------------------"

found=0
while read -r id; do
  line="$(jq -r --arg name "$id" '
    .result.agents[]
    | select(.name == $name)
    | [.agent, .agent_status, .pane_id, .workspace_id]
    | @tsv' <<<"$AGENTS_JSON" | head -n 1)"
  if [[ -n "$line" ]]; then
    IFS=$'\t' read -r kind status pane ws <<<"$line"
    printf '%-14s %-10s %-9s %-8s %s\n' "$id" "$kind" "$status" "$pane" "$ws"
    found=$((found + 1))
  else
    printf '%-14s %-10s %-9s %-8s %s\n' "$id" "-" "-" "-" \
      "$(jq -r --arg name "$id" 'if .on_demand | index($name) then "on demand" else "not running" end' <<<"$CONFIG_JSON")"
  fi
done <<<"$ROSTER"

if [[ $found -eq 0 ]]; then
  hr::info ""
  hr::info "No factory agents are running. Start one with scripts/factory-up.sh"
  exit 0
fi

if [[ -n "$LABEL" ]]; then
  ws_id="$(hr::workspace_find "$LABEL")"
  if [[ -z "$ws_id" ]]; then
    hr::info ""
    hr::warn "no workspace labelled '$LABEL'"
    exit 0
  fi
  hr::info ""
  hr::info "Workspace '$LABEL' ($ws_id):"
  herdr tab list --workspace "$ws_id" \
    | jq -r '.result.tabs[] | "  tab \(.tab_id) \(.label) — \(.pane_count) panes, agents \(.agent_status)"'
  herdr pane list --workspace "$ws_id" \
    | jq -r '.result.panes[] | "  pane \(.pane_id) agent=\(.agent // "shell") status=\(.agent_status // "-")"'
fi
