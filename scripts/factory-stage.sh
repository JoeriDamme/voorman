#!/usr/bin/env bash
#
# factory-stage.sh — move the team's sidebar phase for a task.
#
# Reports workspace-level metadata ($task / $phase) that the Herdr
# sidebar renders via [ui.sidebar.spaces] rows (config/sidebar-snippet.toml).
# Pane-level $role/$stage tokens are reported by factory-up.sh at
# provisioning.
#
# Usage:
#   factory-stage.sh <project-dir> <phase> [options]
#
# Arguments:
#   <project-dir>  Target project (resolves the workspace label from
#                  factory.toml, like factory-task.sh).
#   <phase>        Phase token. Convention: intake, build, gate,
#                  closed — free-form strings work too.
#
# Options:
#   --task SLUG    Also set the $task token (the task slug).
#   --clear-task   Clear the $task token.
#   --label L      Override the workspace label from factory.toml.
#   -h, --help     Show this help.
#
# Two things ride along on the phase, so nobody has to remember them:
# - The moment is recorded in .factory/stats/events.tsv, and `closed` prints
#   and saves where the time of the task went (factory-stats.sh).
# - The machine is kept awake from `intake` until `closed` (factory-awake.sh).
#
# factory-task.sh reports task+intake at dispatch; the orchestrator
# moves the phase at milestones (brief). Best-effort by design:
# reporting failures warn but never stop a task loop.
# Compatible with bash 3.2 (macOS system bash).

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/herdr.sh
source "$ROOT/scripts/lib/herdr.sh"

usage() { sed -n '2,34p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }

PROJECT=""
PHASE=""
TASK_SLUG=""
CLEAR_TASK=0
LABEL_OVERRIDE=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --task)       TASK_SLUG="${2:?--task requires a value}"; shift ;;
    --clear-task) CLEAR_TASK=1 ;;
    --label)      LABEL_OVERRIDE="${2:?--label requires a value}"; shift ;;
    -h|--help)    usage; exit 0 ;;
    -*)           hr::die "unknown option: $1 (see --help)" ;;
    *)
      if [[ -z "$PROJECT" ]]; then PROJECT="$1"
      elif [[ -z "$PHASE" ]]; then PHASE="$1"
      else hr::die "unexpected argument: $1 (see --help)"
      fi ;;
  esac
  shift
done

[[ -n "$PROJECT" && -n "$PHASE" ]] \
  || { usage >&2; hr::die "usage: factory-stage.sh <project-dir> <phase> [--task SLUG]"; }
[[ -d "$PROJECT" ]] || hr::die "not a directory: $PROJECT"
[[ $CLEAR_TASK -eq 1 && -n "$TASK_SLUG" ]] \
  && hr::die "--clear-task and --task are mutually exclusive"

# Before anything that needs Herdr: these must also work when the sidebar
# cannot be reached. `kickoff` comes before a task, so it records nothing.
event_slug="${TASK_SLUG:-$(hr::last_task "$PROJECT")}"
if [[ "$PHASE" != "kickoff" && -n "$event_slug" ]]; then
  hr::task_event "$PROJECT" "$event_slug" "$PHASE"
  if [[ "$PHASE" == "closed" ]]; then
    "$ROOT/scripts/factory-awake.sh" "$PROJECT" stop || true
    "$ROOT/scripts/factory-stats.sh" "$PROJECT" "$event_slug" \
      || hr::warn "the time of '$event_slug' could not be measured (non-fatal)"
  else
    "$ROOT/scripts/factory-awake.sh" "$PROJECT" start ${LABEL_OVERRIDE:+--label "$LABEL_OVERRIDE"} \
      || hr::warn "could not keep the machine awake (non-fatal)"
  fi
fi

hr::require jq python3 herdr
hr::server_ready || hr::die "no reachable Herdr server"

CONFIG_JSON="$(python3 "$ROOT/scripts/lib/factory-config.py" --project "$PROJECT")" \
  || hr::die "factory-config.py failed — is factory.toml valid?"
LABEL="$(jq -r '.factory.workspace_label' <<<"$CONFIG_JSON")"
[[ -n "$LABEL_OVERRIDE" ]] && LABEL="$LABEL_OVERRIDE"

ws_id="$(hr::workspace_find "$LABEL")"
[[ -n "$ws_id" ]] || hr::die "no workspace '$LABEL' — provision the team first: scripts/factory-up.sh $PROJECT"

args=(report-metadata "$ws_id" --source "$FACTORY_META_SOURCE" --token "phase=$PHASE")
if [[ -n "$TASK_SLUG" ]]; then
  args+=(--token "task=$TASK_SLUG")
fi
if [[ $CLEAR_TASK -eq 1 ]]; then
  args+=(--clear-token task)
fi

if ! herdr workspace "${args[@]}" >/dev/null 2>&1; then
  hr::warn "could not report sidebar tokens for '$LABEL' — the sidebar may be stale (non-fatal)"
  exit 0
fi
hr::info "sidebar: $LABEL phase=$PHASE${TASK_SLUG:+ task=$TASK_SLUG}"
