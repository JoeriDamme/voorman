#!/usr/bin/env bash
# Shared helpers for the Voorman scripts. Source this file;
# do not execute it.
#
# All helpers assume: herdr CLI + jq on PATH, a running Herdr server, and
# `set -euo pipefail` in the calling script. Herdr CLI errors print JSON on
# stderr and exit 1; usage errors exit 2.

# Marker source for metadata this factory reports to Herdr (sidebar tokens).
FACTORY_META_SOURCE="voorman"

hr::die() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}

hr::warn() {
  printf 'warning: %s\n' "$*" >&2
}

hr::info() {
  printf '%s\n' "$*"
}

# Require commands to exist. Usage: hr::require jq python3
hr::require() {
  local cmd
  for cmd in "$@"; do
    command -v "$cmd" >/dev/null 2>&1 || hr::die "required command not found: $cmd"
  done
}

# Succeed only if a Herdr server is reachable.
hr::server_ready() {
  herdr workspace list >/dev/null 2>&1
}

# Print workspace_id for the first workspace with the given label (empty if none).
# Variable names avoid jq keywords ($label breaks jq <= 1.6 — see check.sh guard).
hr::workspace_find() {
  herdr workspace list \
    | jq -r --arg wlabel "$1" \
      '.result.workspaces[] | select(.label == $wlabel) | .workspace_id' \
    | head -n 1
}

# Print pane_id hosting the agent with the given live name (empty if none).
# GLOBAL lookup: Herdr agent names are unique per SERVER, not per workspace —
# this can resolve to another factory's team. Prefer hr::agent_pane_in when a
# workspace is known; dispatch through the returned pane id, never a bare
# name, so work can never route across projects (the snipv2/tetris leak).
hr::agent_pane() {
  herdr agent list \
    | jq -r --arg name "$1" \
      '.result.agents[] | select(.name == $name) | .pane_id' \
    | head -n 1
}

# Print lifecycle status (idle|working|blocked|done|unknown) of a named agent.
# GLOBAL lookup — see hr::agent_pane; prefer hr::agent_status_in.
hr::agent_status() {
  herdr agent list \
    | jq -r --arg name "$1" \
      '.result.agents[] | select(.name == $name) | .agent_status' \
    | head -n 1
}

# Print pane_id hosting the named agent WITHIN the given workspace (empty if
# none). Workspace-scoped resolution: the only safe lookup for dispatch and
# reuse decisions — it cannot resolve to another factory's team.
hr::agent_pane_in() { # $1 = workspace_id, $2 = agent name
  herdr agent list \
    | jq -r --arg ws "$1" --arg name "$2" \
      '.result.agents[] | select(.workspace_id == $ws and .name == $name) | .pane_id' \
    | head -n 1
}

# Print lifecycle status of a named agent within the given workspace.
hr::agent_status_in() { # $1 = workspace_id, $2 = agent name
  herdr agent list \
    | jq -r --arg ws "$1" --arg name "$2" \
      '.result.agents[] | select(.workspace_id == $ws and .name == $name) | .agent_status' \
    | head -n 1
}

# Split a pane; print the NEW pane id. Usage: hr::pane_split <pane> <right|down> [ratio]
hr::pane_split() {
  local pane="$1" direction="$2" ratio="${3:-}"
  local out
  if [[ -n "$ratio" ]]; then
    out=$(herdr pane split "$pane" --direction "$direction" --ratio "$ratio" --no-focus) \
      || hr::die "pane split failed for $pane ($direction, ratio=$ratio):
$out"
  else
    out=$(herdr pane split "$pane" --direction "$direction" --no-focus) \
      || hr::die "pane split failed for $pane ($direction):
$out"
  fi
  jq -r '.result.pane.pane_id' <<<"$out"
}

# Rename a pane (display label). Failures are non-fatal.
hr::pane_rename() {
  herdr pane rename "$1" "$2" >/dev/null 2>&1 || true
}

# Start a named agent in an existing shell pane.
# Usage: hr::agent_start <name> <kind> <pane_id> [extra args...]
hr::agent_start() {
  local name="$1" kind="$2" pane="$3" err attempt
  shift 3
  # A fresh workspace's root pane can report "not an available shell" for a
  # few seconds while its shell initializes (seen live: factory-up via
  # factory-resume right after workspace create). Retry on pane-busy only —
  # bounded: 3 attempts.
  for attempt in 1 2 3; do
    if [[ $# -gt 0 ]]; then
      if err="$(herdr agent start "$name" --kind "$kind" --pane "$pane" --timeout 60000 -- "$@" 2>&1 >/dev/null)"; then
        return 0
      fi
    else
      if err="$(herdr agent start "$name" --kind "$kind" --pane "$pane" --timeout 60000 2>&1 >/dev/null)"; then
        return 0
      fi
    fi
    case "$err" in
      *pane_busy*|*"not an available shell"*)
        [[ $attempt -lt 3 ]] || break
        sleep 3 ;;
      *)
        break ;;
    esac
  done
  hr::warn "agent start failed for $name ($kind in $pane): $err"
  return 1
}

# Send a role brief (file contents) as a prompt to a named agent.
hr::agent_prompt_file() {
  local name="$1" file="$2" err
  if err="$(herdr agent prompt "$name" "$(cat "$file")" 2>&1 >/dev/null)"; then
    return 0
  fi
  hr::warn "prompt failed for $name from $file: $err"
  return 1
}

# Report display-only sidebar tokens for a pane (role/stage). Non-fatal.
hr::report_tokens() {
  local pane="$1" role="$2" stage="$3"
  herdr pane report-metadata "$pane" \
    --source "$FACTORY_META_SOURCE" \
    --token "role=$role" \
    --token "stage=$stage" >/dev/null 2>&1 || true
}

# Send a desktop/in-app notification. Non-fatal.
hr::notify() {
  herdr notification show "$1" --body "${2:-}" --sound "${3:-none}" >/dev/null 2>&1 || true
}

# List pane ids in a workspace's tab that host no agent (candidate shells).
# Falls back to the workspace's first tab when tab_label matches nothing.
# Usage: hr::free_panes <workspace_id> [tab_label]  -> one pane_id per line
hr::free_panes() {
  local workspace="$1" tab_label="${2:-}"
  local tab_id
  if [[ -n "$tab_label" ]]; then
    tab_id=$(herdr tab list --workspace "$workspace" \
      | jq -r --arg tlabel "$tab_label" \
        '.result.tabs[] | select(.label == $tlabel) | .tab_id' \
      | head -n 1)
  fi
  if [[ -z "$tab_id" ]]; then
    tab_id=$(herdr tab list --workspace "$workspace" \
      | jq -r '.result.tabs[0].tab_id // empty')
  fi
  [[ -n "$tab_id" ]] || return 0
  herdr pane list --workspace "$workspace" \
    | jq -r --arg tab "$tab_id" \
      '.result.panes[] | select(.tab_id == $tab) | select((.agent // null) == null) | .pane_id'
}


# Record a moment of a task for factory-stats.sh: <time> TAB <slug> TAB <event>.
# Best effort — measuring never stops a task.
# Usage: hr::task_event <project> <task-slug> <event>
hr::task_event() {
  local file="$1/.factory/stats/events.tsv"
  { mkdir -p "$(dirname "$file")" \
    && printf '%s\t%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$2" "$3" >> "$file"; } 2>/dev/null || true
}

# Slug of the task that was recorded last (empty if none).
hr::last_task() {
  [[ -s "$1/.factory/stats/events.tsv" ]] || return 0
  tail -n 1 "$1/.factory/stats/events.tsv" | cut -f2
}
