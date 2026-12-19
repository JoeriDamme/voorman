#!/usr/bin/env bash
#
# factory-down.sh — tear down a factory workspace (and the agents in it).
#
# Usage:
#   factory-down.sh [workspace-label] [options]
#
# Options:
#   --group    Also close linked worktree workspaces (passes --group to
#              herdr workspace close; needed when the foreman created
#              worktrees for parallel developers).
#   --yes      Skip the confirmation prompt (required non-interactively).
#   -h, --help Show this help.
#
# With no label, the label from factory.toml is resolved against the current
# directory ({project} = basename of $PWD).
#
# Compatible with bash 3.2 (macOS system bash).

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/herdr.sh
source "$ROOT/scripts/lib/herdr.sh"

GROUP=0
ASSUME_YES=0
LABEL=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --group) GROUP=1 ;;
    --yes|-y) ASSUME_YES=1 ;;
    -h|--help) sed -n '2,17p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) hr::die "unknown option: $1 (see --help)" ;;
    *) LABEL="$1" ;;
  esac
  shift
done

hr::require jq python3 herdr
hr::server_ready || hr::die "no reachable Herdr server"

if [[ -z "$LABEL" ]]; then
  LABEL="$(python3 "$ROOT/scripts/lib/factory-config.py" --project "$PWD" \
    | jq -r '.factory.workspace_label')"
fi

matches=()
while read -r ws; do [[ -n "$ws" ]] && matches+=("$ws"); done \
  < <(herdr workspace list \
    | jq -r --arg wlabel "$LABEL" '.result.workspaces[] | select(.label == $wlabel) | .workspace_id')

if [[ ${#matches[@]} -eq 0 ]]; then
  hr::info "No workspace labelled '$LABEL' — nothing to do."
  exit 0
fi

printf 'Will close workspace(s) labelled "%s":\n' "$LABEL"
for ws in "${matches[@]}"; do
  panes="$(herdr pane list --workspace "$ws" | jq -r '.result.panes | length')"
  agents="$(herdr agent list \
    | jq -r --arg ws "$ws" \
      '[.result.agents[] | select(.workspace_id == $ws) | .name // .agent] | join(", ")')"
  printf '  %s (%s panes, agents: %s)\n' "$ws" "$panes" "${agents:-none}"
done
printf 'Closing terminates every agent and process inside them.\n'

if [[ $ASSUME_YES -ne 1 ]]; then
  if [[ ! -t 0 ]]; then
    hr::die "refusing to prompt without a terminal; re-run with --yes"
  fi
  read -r -p "Close these workspace(s)? [y/N] " reply
  if [[ "$reply" != "y" && "$reply" != "Y" ]]; then
    hr::info "Aborted."
    exit 0
  fi
fi

for ws in "${matches[@]}"; do
  if [[ $GROUP -eq 1 ]]; then
    if herdr workspace close "$ws" --group >/dev/null 2>&1; then
      hr::info "Closed $ws (with linked worktree group)"
    else
      hr::warn "could not close $ws even with --group"
    fi
  else
    if herdr workspace close "$ws" >/dev/null 2>&1; then
      hr::info "Closed $ws"
    else
      hr::warn "could not close $ws — if it heads a worktree group, re-run with --group"
    fi
  fi
done

hr::notify "Factory down: $LABEL" "workspace(s) closed" done
