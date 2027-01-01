#!/usr/bin/env bash
#
# factory-task.sh — dispatch a task to a provisioned factory team.
#
# Thin wrapper: preflights the team, derives (or takes) a task slug, builds a
# structured dispatch prompt, and sends it to the orchestrator. The foreman
# then runs its own loop (align, spec, tickets, dispatch, gate, close out) —
# the script never drives the team itself. Dispatch also reports the task
# slug + intake phase as sidebar tokens.
#
# Usage:
#   factory-task.sh <project-dir> [task text ...]
#   factory-task.sh <project-dir> --task-file TASK.md
#
# Options:
#   --slug SLUG        Task slug (default: derived from the task text).
#   --task-file FILE   Read the task text from FILE (for long/multiline tasks).
#   --label L          Override the workspace label from factory.toml.
#   --fresh            Replace the live agents by new ones first, so the task
#                      does not carry the history of earlier tasks. Refused
#                      while an agent works. What they know is in .factory/.
#   --watch            After dispatch, follow the orchestrator in bounded
#                      chunks (4 min x 5) and notify on finish/stall.
#   --dry-run          Print the resolved plan and prompt; send nothing.
#   -h, --help         Show this help.
#
# Requires the team to be live: run scripts/factory-up.sh <project-dir> first.
# Compatible with bash 3.2 (macOS system bash).

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/herdr.sh
source "$ROOT/scripts/lib/herdr.sh"
# shellcheck source=lib/github.sh
source "$ROOT/scripts/lib/github.sh"

PROJECT=""
TASK_FILE=""
SLUG=""
LABEL_OVERRIDE=""
WATCH=0
DRY_RUN=0
FRESH=0
task_words=()

usage() { sed -n '2,28p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --slug)       SLUG="${2:?--slug requires a value}"; shift ;;
    --task-file)  TASK_FILE="${2:?--task-file requires a value}"; shift ;;
    --label)      LABEL_OVERRIDE="${2:?--label requires a value}"; shift ;;
    --fresh)      FRESH=1 ;;
    --watch)      WATCH=1 ;;
    --dry-run)    DRY_RUN=1 ;;
    -h|--help)    usage; exit 0 ;;
    -*)           hr::die "unknown option: $1 (see --help)" ;;
    *)
      if [[ -z "$PROJECT" ]]; then PROJECT="$1"
      else task_words+=("$1")
      fi ;;
  esac
  shift
done

[[ -n "$PROJECT" ]] || { usage >&2; hr::die "usage: factory-task.sh <project-dir> [task text]"; }
[[ -d "$PROJECT" ]] || hr::die "not a directory: $PROJECT"

# ---- task text -------------------------------------------------------------
if [[ -n "$TASK_FILE" ]]; then
  [[ -f "$TASK_FILE" ]] || hr::die "task file not found: $TASK_FILE"
  TASK="$(cat "$TASK_FILE")"
elif [[ ${#task_words[@]} -gt 0 ]]; then
  TASK="${task_words[*]}"
else
  TASK=""
fi
TASK="$(printf '%s' "$TASK" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
[[ -n "$TASK" ]] || hr::die "empty task — pass task text as arguments or --task-file"

# ---- slug --------------------------------------------------------------------
if [[ -z "$SLUG" ]]; then
  SLUG="$(printf '%s' "$TASK" \
    | tr '[:upper:]' '[:lower:]' \
    | tr -cs 'a-z0-9' '-' \
    | sed 's/^-*//; s/-*$//' \
    | cut -d- -f1-5 | cut -c1-32 | sed 's/-*$//')"
fi
[[ "$SLUG" =~ ^[a-z][a-z0-9_-]{0,31}$ ]] \
  || hr::die "invalid task slug '$SLUG' — pass --slug (pattern: [a-z][a-z0-9_-]{0,31})"

# ---- preflight ---------------------------------------------------------------
hr::require jq python3
[[ $DRY_RUN -eq 1 ]] || hr::require herdr

CONFIG_JSON="$(python3 "$ROOT/scripts/lib/factory-config.py" --project "$PROJECT")" \
  || hr::die "factory-config.py failed — is factory.toml valid?"
LABEL="$(jq -r '.factory.workspace_label' <<<"$CONFIG_JSON")"
[[ -n "$LABEL_OVERRIDE" ]] && LABEL="$LABEL_OVERRIDE"

FACTORY_VERSION="unknown"
if git -C "$ROOT" rev-parse --git-dir >/dev/null 2>&1; then
  FACTORY_VERSION="$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || true)"
  if [[ -n "$FACTORY_VERSION" ]]; then
    [[ -z "$(git -C "$ROOT" status --porcelain 2>/dev/null)" ]] \
      || FACTORY_VERSION="$FACTORY_VERSION-dirty"
  else
    FACTORY_VERSION="unknown"
  fi
fi

if [[ $DRY_RUN -eq 0 ]]; then
  hr::server_ready || hr::die "no reachable Herdr server. Start one first: run 'herdr' (or 'herdr server'), then re-run."
  workspace_id="$(hr::workspace_find "$LABEL")"
  [[ -n "$workspace_id" ]] || hr::die "no workspace '$LABEL' — provision the team first: scripts/factory-up.sh $PROJECT"
  if [[ $FRESH -eq 1 ]]; then
    "$ROOT/scripts/factory-up.sh" "$PROJECT" --label "$LABEL" --fresh \
      || hr::die "no fresh team — nothing was dispatched"
  fi
  # Workspace-scoped resolution: never a bare name lookup — that can resolve
  # to another factory's team (Herdr names are per-server). Dispatch through
  # the pane id, so work cannot route across projects.
  orch_pane="$(hr::agent_pane_in "$workspace_id" orchestrator)"
  [[ -n "$orch_pane" ]] || hr::die "orchestrator agent is not live in '$LABEL' — run factory-up.sh, then re-dispatch."
  orch_status="$(hr::agent_status_in "$workspace_id" orchestrator)"
  case "$orch_status" in
    working)
      hr::warn "orchestrator is working — the prompt may queue behind its current work." ;;
    blocked)
      hr::warn "orchestrator is blocked — Herdr rejects prompts to blocked agents;
              unblock it first (herdr agent attach orchestrator) or dispatch will fail." ;;
  esac
  if [[ -d "$PROJECT/.factory/$SLUG" ]]; then
    hr::warn ".factory/$SLUG already exists — the orchestrator will treat this as a
          continuation unless it decides otherwise (Decision policy)."
  fi
fi

# ---- dispatch prompt ---------------------------------------------------------
# GitHub mode is resolved once, here, and stated in the prompt — the foreman
# follows it without re-guessing (README "GitHub mode").
GH_MODE_LINE="$(hr::gh_mode "$PROJECT")"
GH_MODE="${GH_MODE_LINE%% *}"
GH_PROMPT_LINE="GitHub mode: $GH_MODE_LINE."
if [[ "$GH_MODE" == "on" ]]; then
  GH_PROMPT_LINE="$GH_PROMPT_LINE Work the GitHub loop: read $ROOT/roles/orchestrator-github.md first, then decompose into units, create an issue per unit, land each through a PR with review verdicts, and merge in dependency order. Check the inbox first (factory-inbox.sh) — the human may have left input since the last task."
fi

FRESH_LINE=""
if [[ $FRESH -eq 1 ]]; then
  previous="$(hr::last_task "$PROJECT")"
  FRESH_LINE="
This team was started fresh for this task: nobody remembers earlier work. What
carries over is in the files. Read .factory/rules.md when it exists, not more.
"
  [[ -z "$previous" ]] || FRESH_LINE="$FRESH_LINE
The last task was $previous: .factory/$previous/reports/orchestrator.md.
"
fi

prompt_file="$(mktemp)"
trap 'rm -f "$prompt_file"' EXIT
cat > "$prompt_file" <<EOF
New task dispatched via factory-task.sh (factory blueprint version: $FACTORY_VERSION).

Task slug: $SLUG
Project:   $PROJECT
Factory scripts: $ROOT/scripts
$GH_PROMPT_LINE
$FRESH_LINE
Task:
$TASK

Run your standard loop from your brief: align autonomously (Decision policy),
spec if non-trivial, decompose into tickets under .factory/$SLUG/tickets/,
dispatch developers, run the gate by risk, and close out per the
Gate and close-out rules. Put every artifact for this task under
.factory/$SLUG/ and carry the blueprint version in report headers.
EOF

hr::info "task '$SLUG' -> orchestrator (workspace: $LABEL, blueprint: $FACTORY_VERSION)"
hr::info "project: $PROJECT"
hr::info "github mode: $GH_MODE_LINE"

if [[ $DRY_RUN -eq 1 ]]; then
  hr::info ""
  hr::info "--dry-run: prompt that would be sent:"
  hr::info ""
  sed 's/^/    /' "$prompt_file"
  exit 0
fi

# ---- send ---------------------------------------------------------------------
# Dispatch through the workspace-scoped pane id (see preflight), never the
# bare name — a name lookup can resolve to another factory's orchestrator.
if ! hr::agent_prompt_file "$orch_pane" "$prompt_file"; then
  hr::die "failed to dispatch to orchestrator — inspect the pane: herdr agent attach orchestrator"
fi
# Sidebar visibility: task slug + intake phase (best-effort; factory-stage.sh
# resolves the same label, so pass it through explicitly).
"$ROOT/scripts/factory-stage.sh" "$PROJECT" intake --task "$SLUG" --label "$LABEL" \
  >/dev/null 2>&1 || true
[[ $FRESH -eq 0 ]] || hr::task_event "$PROJECT" "$SLUG" fresh
hr::notify "task dispatched: $SLUG" "$PROJECT" none
hr::info "Dispatched. Follow: herdr agent attach orchestrator"
hr::info "Artifacts: $PROJECT/.factory/$SLUG/  |  closeout: .../reports/orchestrator.md"

# ---- optional watch -----------------------------------------------------------
[[ $WATCH -eq 1 ]] || exit 0

chunk_ms=240000   # 4 minutes per chunk
max_chunks=5
hr::info "Watching orchestrator (up to $max_chunks x $((chunk_ms / 60000)) min chunks)..."
for ((i = 1; i <= max_chunks; i++)); do
  if ! herdr agent wait "$orch_pane" \
        --until idle --until done --until blocked \
        --timeout "$chunk_ms" >/dev/null 2>&1; then
    hr::info "chunk $i/$max_chunks: still working"
    continue
  fi
  status="$(hr::agent_status_in "$workspace_id" orchestrator)"
  case "$status" in
    blocked)
      hr::notify "task $SLUG: orchestrator blocked" "needs attention: herdr agent attach orchestrator" none ;;
    *)
      hr::notify "task $SLUG: orchestrator $status" "check .factory/$SLUG/reports/orchestrator.md" none ;;
  esac
  hr::info "orchestrator reached '$status' — task loop ended (or paused). Done."
  exit 0
done
hr::notify "task $SLUG: still running after ~$((max_chunks * chunk_ms / 60000)) min" \
  "no stall signal; inspect: herdr agent attach orchestrator" none
hr::info "Watch budget exhausted — orchestrator may still be working. Escalated by notification."
