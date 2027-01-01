#!/usr/bin/env bash
#
# plugin-action.sh — Herdr plugin action dispatcher for the software factory.
#
# Herdr invokes this with HERDR_PLUGIN_ACTION_ID=factory-<name> (manifest
# actions pass the short name as $1). The action surface takes no CLI
# arguments, so inputs come from the plugin config dir
# ($HERDR_PLUGIN_CONFIG_DIR; falls back to ./.plugin-config for manual
# testing outside Herdr):
#
#   project    absolute path of the target project (required by up/down/
#              task/retro; status works without it)
#   task.md    task text dispatched by the task action. Optional when the
#              project carries its own .factory/task.md (the preferred
#              flow: drop the task into the repo, no config dir involved)
#   task-slug  optional slug override for the task action
#   fresh      set to "on" to replace the agents by new ones before each
#              task action (factory-task.sh --fresh; default: off)
#   retro-slug optional task slug for the retro action (default: the
#              newest directory under the project's .factory/)
#   kickoff    set to "off" to disable the auto kickoff session when
#              factory-start finds no task (default: on — a taskless start
#              opens a kickoff session; the explicit kickoff action ignores
#              this switch)
#
# Actions: start, up, down, task, kickoff, status, gh, resume, retro, doctor,
#   setup.
#   factory-start chains doctor + setup + up + task (or kickoff when no task
#   is found) — the quick start in one command; the others are the individual
#   steps. factory-kickoff chains doctor + setup + up + kickoff — "I want to
#   think now", team up or not.
# Output and exit codes go to the plugin log:
#   herdr plugin log list --plugin voorman.team
#
# Compatible with bash 3.2 (macOS system bash).

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if [[ $# -gt 0 ]]; then
  ACTION="$1"; shift
else
  ACTION="${HERDR_PLUGIN_ACTION_ID#factory-}"
fi
[[ -n "$ACTION" ]] || { echo "usage: plugin-action.sh <start|up|down|task|kickoff|status|gh|resume|retro|doctor|setup>" >&2; exit 2; }

CONFIG_DIR="${HERDR_PLUGIN_CONFIG_DIR:-$ROOT/.plugin-config}"

read_config() {
  if [[ -f "$CONFIG_DIR/$1" ]]; then
    head -n1 "$CONFIG_DIR/$1" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//'
  fi
}

require_project() {
  if [[ -z "$project" || ! -d "$project" ]]; then
    echo "error: no usable target project — neither configured nor derivable" >&2
    echo "from the invoking pane. Write the project's absolute path to:" >&2
    echo "  $CONFIG_DIR/project" >&2
    echo "…or invoke the action from a pane whose cwd is the project." >&2
    exit 1
  fi
}

# Label resolution mirrors factory-up.sh: factory.toml's workspace_label
# with {project} replaced by the project's basename.
resolve_label() {
  python3 "$ROOT/scripts/lib/factory-config.py" --project "$project" \
    | jq -r '.factory.workspace_label'
}

# Chosen task file: project-local first (drop .factory/task.md into the
# repo — no config dir to discover), config dir as the alternative.
# Prints the path when one exists, nothing otherwise.
resolve_task_file() {
  local f="$project/.factory/task.md"
  if [[ ! -s "$f" ]]; then
    f="$CONFIG_DIR/task.md"
  fi
  if [[ -s "$f" ]]; then
    printf '%s\n' "$f"
  fi
}

project="$(read_config project)"
project_source="config"
# Fallback: the cwd of the pane that invoked the action — the common flow is
# "cd into the project, press the binding", with no config to maintain.
# Herdr serializes PluginInvocationContext flat ({"focused_pane_cwd": …, …});
# the nested .context shape only appears in event receipts, so read flat
# first and keep nested as tolerance.
if [[ -z "$project" && -n "${HERDR_PLUGIN_CONTEXT_JSON:-}" ]] \
   && command -v jq >/dev/null 2>&1; then
  pane_cwd="$(jq -r '(.focused_pane_cwd // .context.focused_pane_cwd) // empty' \
    <<<"$HERDR_PLUGIN_CONTEXT_JSON" 2>/dev/null || true)"
  if [[ -n "$pane_cwd" && -d "$pane_cwd" ]]; then
    project="$pane_cwd"
    project_source="invoking pane cwd"
  fi
fi
# A pane's cwd is where its shell STARTED; bare shells without shell
# integration never report `cd`. When that lands on $HOME, an action would
# silently provision the user's home directory — ignore the pane instead
# and let require_project point at the pin route. An explicit config pin
# to $HOME stays the user's own choice and is not second-guessed.
if [[ -n "$project" && "$project_source" == "invoking pane cwd" ]] \
   && [[ "$project" == "$HOME" || "$project" == "$HOME/" ]]; then
  echo "warning: the invoking pane reports cwd $project — your home directory." >&2
  echo "Panes without shell integration do not track cd, so this cwd is likely" >&2
  echo "stale. Ignoring it for this action." >&2
  project=""
fi
[[ -n "$project" ]] && echo "project: $project (resolved from $project_source)"

case "$ACTION" in
  start)
    require_project
    # Per-phase timing: provisioning used to be a black box that felt endless;
    # the seconds land in the plugin log so the next slow run is data.
    t_phase="$(date +%s)"
    echo "== 1/4 setup check =="
    if ! "$ROOT/scripts/factory-doctor.sh"; then
      echo "" >&2
      echo "Setup has problems — fix the FAIL lines above, then re-run factory-start." >&2
      exit 1
    fi
    t_check="$(( $(date +%s) - t_phase ))"
    t_phase="$(date +%s)"
    echo "== 2/4 fix what's missing (setup check: ${t_check}s) =="
    if ! "$ROOT/scripts/factory-setup.sh"; then
      echo "" >&2
      echo "Setup could not fix everything above — resolve the hints, then" >&2
      echo "re-run factory-start." >&2
      exit 1
    fi
    t_setup="$(( $(date +%s) - t_phase ))"
    t_phase="$(date +%s)"
    echo "== 3/4 provision (fix: ${t_setup}s) =="
    "$ROOT/scripts/factory-up.sh" "$project"
    t_up="$(( $(date +%s) - t_phase ))"
    t_phase="$(date +%s)"
    echo "== 4/4 dispatch (provision: ${t_up}s) =="
    task_file="$(resolve_task_file)"
    if [[ -z "$task_file" ]]; then
      # No task: open a kickoff session by default — the foreman grills the
      # human into a concrete first task. "off" in the config dir restores the
      # old dead-end message for people who just want the team standing.
      if [[ "$(read_config kickoff)" == "off" ]]; then
        echo "The team is up, but there is no task to dispatch (auto-kickoff is off)."
        echo "Write the task to: $project/.factory/task.md"
        echo "Then dispatch:    herdr plugin action invoke voorman.team.factory-task"
        exit 0
      fi
      echo "No task found — opening a kickoff session: the foreman will grill you"
      echo "into a concrete first task. Join it in the orchestrator pane."
      exec "$ROOT/scripts/factory-kickoff.sh" "$project"
    fi
    echo "task: $task_file"
    slug="$(read_config task-slug)"
    if [[ -n "$slug" ]]; then
      exec "$ROOT/scripts/factory-task.sh" "$project" --task-file "$task_file" --slug "$slug"
    else
      exec "$ROOT/scripts/factory-task.sh" "$project" --task-file "$task_file"
    fi
    ;;
  up)
    require_project
    exec "$ROOT/scripts/factory-up.sh" "$project"
    ;;
  down)
    require_project
    exec "$ROOT/scripts/factory-down.sh" "$(resolve_label)" --group --yes
    ;;
  task)
    require_project
    task_file="$(resolve_task_file)"
    if [[ -z "$task_file" ]]; then
      echo "error: no task text found." >&2
      echo "Write the task (markdown or plain text) to one of:" >&2
      echo "  $project/.factory/task.md   (project-local, preferred)" >&2
      echo "  $CONFIG_DIR/task.md         (plugin config dir)" >&2
      echo "Optionally set a slug in: $CONFIG_DIR/task-slug" >&2
      exit 1
    fi
    echo "task: $task_file"
    slug="$(read_config task-slug)"
    task_args=(--task-file "$task_file")
    [[ -z "$slug" ]] || task_args+=(--slug "$slug")
    [[ "$(read_config fresh)" != "on" ]] || task_args+=(--fresh)
    exec "$ROOT/scripts/factory-task.sh" "$project" "${task_args[@]}"
    ;;
  kickoff)
    require_project
    t_phase="$(date +%s)"
    echo "== 1/3 setup check =="
    if ! "$ROOT/scripts/factory-doctor.sh"; then
      echo "" >&2
      echo "Setup has problems — fix the FAIL lines above, then re-run factory-kickoff." >&2
      exit 1
    fi
    t_check="$(( $(date +%s) - t_phase ))"
    t_phase="$(date +%s)"
    echo "== 2/3 fix what's missing (setup check: ${t_check}s) =="
    if ! "$ROOT/scripts/factory-setup.sh"; then
      echo "" >&2
      echo "Setup could not fix everything above — resolve the hints, then" >&2
      echo "re-run factory-kickoff." >&2
      exit 1
    fi
    t_setup="$(( $(date +%s) - t_phase ))"
    t_phase="$(date +%s)"
    echo "== 3/3 provision + open the session (fix: ${t_setup}s) =="
    "$ROOT/scripts/factory-up.sh" "$project"
    exec "$ROOT/scripts/factory-kickoff.sh" "$project"
    ;;
  status)
    if [[ -n "$project" && -d "$project" ]]; then
      exec "$ROOT/scripts/factory-status.sh" "$(resolve_label)"
    else
      exec "$ROOT/scripts/factory-status.sh"
    fi
    ;;
  gh)
    require_project
    exec "$ROOT/scripts/factory-gh.sh" "$project"
    ;;
  resume)
    require_project
    exec "$ROOT/scripts/factory-resume.sh" "$project"
    ;;
  doctor)
    exec "$ROOT/scripts/factory-doctor.sh"
    ;;
  setup)
    exec "$ROOT/scripts/factory-setup.sh"
    ;;
  retro)
    require_project
    slug="$(read_config retro-slug)"
    if [[ -z "$slug" ]]; then
      slug="$(ls -t "$project/.factory" 2>/dev/null | head -n1 || true)"
    fi
    if [[ -z "$slug" || ! -d "$project/.factory/$slug/reports" ]]; then
      echo "error: no task evidence found under $project/.factory/." >&2
      echo "Set the task slug in: $CONFIG_DIR/retro-slug" >&2
      exit 1
    fi
    exec "$ROOT/scripts/factory-retro.sh" "$project" "$slug"
    ;;
  *)
    echo "error: unknown action '$ACTION' (expected start|up|down|task|kickoff|status|gh|resume|retro|doctor|setup)" >&2
    exit 2
    ;;
esac
