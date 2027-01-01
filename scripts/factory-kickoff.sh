#!/usr/bin/env bash
#
# factory-kickoff.sh — open a kickoff session with a provisioned factory team.
#
# A taskless start, or an explicit "I want to think now": dispatches a kickoff
# prompt to the orchestrator instead of a task. The foreman runs its brief's
# Kickoff mode: recon the project, grill the human into a concrete first task,
# write it to .factory/task.md, and dispatch on confirmation. This script
# never drives the session itself — it dispatches, reports the kickoff phase,
# and best-effort focuses the team so the human lands in the room.
#
# Usage:
#   factory-kickoff.sh <project-dir>
#
# Options:
#   --label L     Override the workspace label from factory.toml.
#   --no-focus    Do not focus the factory workspace/team tab (stay put).
#   --dry-run     Print the resolved plan and prompt; send nothing.
#   -h, --help    Show this help.
#
# Requires the team to be live: run scripts/factory-up.sh <project-dir> first
# (the factory-kickoff plugin action provisions first when needed).
# Compatible with bash 3.2 (macOS system bash).

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/herdr.sh
source "$ROOT/scripts/lib/herdr.sh"
# shellcheck source=lib/github.sh
source "$ROOT/scripts/lib/github.sh"

PROJECT=""
LABEL_OVERRIDE=""
DO_FOCUS=1
DRY_RUN=0

usage() { sed -n '2,22p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --label)    LABEL_OVERRIDE="${2:?--label requires a value}"; shift ;;
    --no-focus) DO_FOCUS=0 ;;
    --dry-run)  DRY_RUN=1 ;;
    -h|--help)  usage; exit 0 ;;
    *)
      if [[ -z "$PROJECT" ]]; then PROJECT="$1"
      else hr::die "unexpected argument: $1 (see --help)"
      fi ;;
  esac
  shift
done

[[ -n "$PROJECT" ]] || { usage >&2; hr::die "usage: factory-kickoff.sh <project-dir>"; }
[[ -d "$PROJECT" ]] || hr::die "not a directory: $PROJECT"

# ---- config ------------------------------------------------------------------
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

# The session record for today; the foreman appends to it (one file per day,
# sessions stack — never overwrite an earlier session's notes).
KICKOFF_REL=".factory/kickoff-$(date +%Y-%m-%d).md"

# ---- preflight ----------------------------------------------------------------
if [[ $DRY_RUN -eq 0 ]]; then
  hr::server_ready || hr::die "no reachable Herdr server. Start one first: run 'herdr' (or 'herdr server'), then re-run."
  workspace_id="$(hr::workspace_find "$LABEL")"
  [[ -n "$workspace_id" ]] || hr::die "no workspace '$LABEL' — provision the team first: scripts/factory-up.sh $PROJECT"
  # Workspace-scoped resolution: never a bare name lookup — that can resolve
  # to another factory's team (Herdr names are per-server). Dispatch through
  # the pane id, so work cannot route across projects.
  orch_pane="$(hr::agent_pane_in "$workspace_id" orchestrator)"
  [[ -n "$orch_pane" ]] || hr::die "orchestrator agent is not live in '$LABEL' — run factory-up.sh, then re-run."
  orch_status="$(hr::agent_status_in "$workspace_id" orchestrator)"
  case "$orch_status" in
    working)
      hr::warn "orchestrator is working — the kickoff prompt may queue behind its current work." ;;
    blocked)
      hr::warn "orchestrator is blocked — Herdr rejects prompts to blocked agents;
              unblock it first (herdr agent attach orchestrator) or dispatch will fail." ;;
  esac
  # A task draft becomes the session's starting point: the foreman asks whether
  # it is still the goal or should be rethought (Kickoff mode, step 1).
  if [[ -s "$PROJECT/.factory/task.md" ]]; then
    hr::info "a .factory/task.md draft exists — the session will treat it as the starting point."
  fi
fi

# ---- dispatch prompt ---------------------------------------------------------
# GitHub mode is stated when a decision exists (config, rules, or no remote —
# the foreman follows it without re-guessing). When none is recorded but a
# GitHub origin is there to work with, the mode is undecided and the session
# asks the human (Kickoff mode, consent step): a silent local-only default is
# how a team once shipped local while the human expected issues and PRs.
GH_MODE_LINE="$(hr::gh_mode "$PROJECT")"
GH_MODE="${GH_MODE_LINE%% *}"
GH_REPO="$(hr::gh_repo "$PROJECT")"
if [[ "$GH_MODE" == "off" && -z "$(hr::gh_wanted "$PROJECT")" && -n "$GH_REPO" ]]; then
  GH_PROMPT_LINE="GitHub mode: undecided — origin points at GitHub ($GH_REPO), but no decision is recorded (.factory/github.toml is absent). Ask the human during the session (Kickoff mode, consent step — logistics, not direction): run the GitHub loop (issues + PRs on $GH_REPO), or local-only? Record the answer in the session record and write it to .factory/github.toml (mode = on|off) so no later session asks again. GitHub: dispatch the confirmed task under the GitHub loop ($ROOT/roles/orchestrator-github.md) and start the listener (factory-listen.sh --launch) so issue comments reach you. Local-only: dispatch under the standard loop."
else
  GH_PROMPT_LINE="GitHub mode: $GH_MODE_LINE (a task confirmed by the session is dispatched under it)"
  [[ "$GH_MODE" != "on" ]] || GH_PROMPT_LINE="$GH_PROMPT_LINE. The GitHub loop is in $ROOT/roles/orchestrator-github.md."
fi

prompt_file="$(mktemp)"
trap 'rm -f "$prompt_file"' EXIT
cat > "$prompt_file" <<EOF
Kickoff session dispatched via factory-kickoff.sh (factory blueprint version: $FACTORY_VERSION).

Project: $PROJECT
Factory scripts: $ROOT/scripts
$GH_PROMPT_LINE

No task is dispatched. Run your brief's Kickoff mode: recon the project first
(git log, README, tests, TODOs, CI), then open the session with grounded
observations and a shortlist — grill the human one question at a time (ask;
never answer for them). If .factory/task.md exists, treat it as the starting
point. Write the session record (observations + open questions) to
$PROJECT/$KICKOFF_REL before your first question (append, never overwrite an
earlier session). On the human's explicit yes: report the task slug and
intake phase (factory-stage.sh) and run your standard loop from the confirmed
task. No answer? The session parks itself — your question waits in the pane,
the record is on disk. Never pick a direction alone.
EOF

hr::info "kickoff session -> orchestrator (workspace: $LABEL, blueprint: $FACTORY_VERSION)"
hr::info "project: $PROJECT"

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
  hr::die "failed to dispatch kickoff — inspect the pane: herdr agent attach orchestrator"
fi

# Sidebar visibility: phase kickoff, task token cleared (a session precedes any
# task; the foreman reports intake + slug when the session converges).
"$ROOT/scripts/factory-stage.sh" "$PROJECT" kickoff --clear-task --label "$LABEL" \
  >/dev/null 2>&1 || true

# Land the human in the room: focus the factory workspace and its team tab
# (best-effort; the orchestrator is the root pane). --no-focus skips this.
if [[ $DO_FOCUS -eq 1 ]]; then
  herdr workspace focus "$workspace_id" >/dev/null 2>&1 || true
  tab_label="$(jq -r '.factory.tab_label // empty' <<<"$CONFIG_JSON")"
  [[ -n "$tab_label" ]] || tab_label="team"
  tab_id="$(herdr tab list --workspace "$workspace_id" \
    | jq -r --arg t "$tab_label" \
      '[.result.tabs[] | select(.label == $t)][0].tab_id // .result.tabs[0].tab_id // empty' \
      2>/dev/null || true)"
  if [[ -n "$tab_id" ]]; then
    herdr tab focus "$tab_id" >/dev/null 2>&1 || true
  fi
fi

hr::notify "kickoff session: the foreman is ready" "join it: herdr agent attach orchestrator (or click its pane)" none
hr::info "Kickoff session open. Join the conversation: herdr agent attach orchestrator"
if [[ $DO_FOCUS -eq 1 ]]; then
  hr::info "(or click the orchestrator pane — the team tab is now focused)"
fi
hr::info "Session record: $PROJECT/$KICKOFF_REL"
