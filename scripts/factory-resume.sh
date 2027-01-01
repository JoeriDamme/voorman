#!/usr/bin/env bash
#
# factory-resume.sh — restart resilience: find orphaned in-flight work and
# re-animate the team around it.
#
# A factory team lives in Herdr panes; anything that kills them (Herdr
# restart, sleep, crash, factory-down) kills the team mid-task, silently.
# The work itself survives — .factory/ artifacts are committed, GitHub
# carries issues/PRs/verdicts, and the inbox checkpoint only advances on
# read. What is lost is the team, and with it the reflex to continue.
#
# This script closes that gap: it detects in-flight tickets with no live
# team, reports what it found, and — unless --dry-run — re-provisions via
# factory-up.sh and dispatches a Resume-mode prompt to the orchestrator:
# reconstruct from the artifacts, reconcile the ticket graph with reality,
# and continue the loop from where it stopped. It never restarts a task
# from scratch and never re-asks a direction the human already gave.
#
# Usage:
#   factory-resume.sh <project-dir> [options]
#
# Options:
#   --label L     Override the workspace label from factory.toml.
#   --dry-run     Report the in-flight state and the plan; change nothing.
#   -h, --help    Show this help.
#
# Exit 0 when there is nothing to resume, when the team is live, or when
# the resume was dispatched; non-zero on hard errors only. Compatible with
# bash 3.2 (macOS system bash).

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/herdr.sh
source "$ROOT/scripts/lib/herdr.sh"
# shellcheck source=lib/github.sh
source "$ROOT/scripts/lib/github.sh"

PROJECT=""
LABEL_OVERRIDE=""
DRY_RUN=0

usage() { sed -n '2,29p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --label)   LABEL_OVERRIDE="${2:?--label requires a value}"; shift ;;
    --dry-run) DRY_RUN=1 ;;
    -h|--help) usage; exit 0 ;;
    -*)        hr::die "unknown option: $1 (see --help)" ;;
    *)
      if [[ -z "$PROJECT" ]]; then PROJECT="$1"
      else hr::die "unexpected argument: $1 (see --help)"
      fi ;;
  esac
  shift
done

[[ -n "$PROJECT" ]] || { usage >&2; hr::die "usage: factory-resume.sh <project-dir>"; }
[[ -d "$PROJECT" ]] || hr::die "not a directory: $PROJECT"

hr::require jq python3
[[ $DRY_RUN -eq 1 ]] || hr::require herdr

# ---- in-flight tickets (pure file scan — the ticket graph is the truth) -------
INFLIGHT_N=0
TICKET_SUMMARY=""
for tickets_dir in "$PROJECT"/.factory/*/tickets; do
  [[ -d "$tickets_dir" ]] || continue
  slug="$(basename "$(dirname "$tickets_dir")")"
  task_open=0
  task_lines=""
  for tf in "$tickets_dir"/*.md; do
    [[ -f "$tf" ]] || continue
    tstatus="$(grep -m1 '^status:' "$tf" | awk '{print $2}')"
    [[ -n "$tstatus" ]] || tstatus="unknown"
    tname="$(basename "$tf" .md)"
    tassigned="$(grep -m1 '^assigned:' "$tf" | awk '{print $2}')"
    [[ -n "$tassigned" ]] || tassigned="(empty)"
    if [[ "$tstatus" != "done" ]]; then
      task_open=$((task_open + 1))
      INFLIGHT_N=$((INFLIGHT_N + 1))
      task_lines="${task_lines}      ${tname}  status: ${tstatus}  assigned: ${tassigned}
"
    fi
  done
  if [[ $task_open -gt 0 ]]; then
    TICKET_SUMMARY="${TICKET_SUMMARY}    task ${slug}: ${task_open} ticket(s) not done
${task_lines}"
  fi
done

GH_MODE_LINE="$(hr::gh_mode "$PROJECT")"

# ---- nothing in flight ---------------------------------------------------------
if [[ $INFLIGHT_N -eq 0 ]]; then
  hr::info "GitHub mode: $GH_MODE_LINE"
  hr::info "No in-flight work under $PROJECT/.factory/ — nothing to resume."
  exit 0
fi

hr::info "GitHub mode: $GH_MODE_LINE"
hr::info "In-flight work found ($INFLIGHT_N ticket(s) not done):"
printf '%s' "$TICKET_SUMMARY"

# ---- team liveness (best effort — dry-run works without a Herdr server) --------
CONFIG_JSON="$(python3 "$ROOT/scripts/lib/factory-config.py" --project "$PROJECT")" \
  || hr::die "factory-config.py failed — is factory.toml valid?"
LABEL="$(jq -r '.factory.workspace_label' <<<"$CONFIG_JSON")"
[[ -n "$LABEL_OVERRIDE" ]] && LABEL="$LABEL_OVERRIDE"

TEAM_LIVE="unknown"
if command -v herdr >/dev/null 2>&1 && hr::server_ready; then
  ws_id="$(hr::workspace_find "$LABEL")"
  if [[ -n "$ws_id" ]]; then
    orch_n="$(herdr agent list \
      | jq -r --arg ws "$ws_id" '[.result.agents[] | select(.workspace_id == $ws and .name == "orchestrator")] | length')"
    if [[ "$orch_n" -gt 0 ]]; then TEAM_LIVE="yes"; else TEAM_LIVE="no"; fi
  else
    TEAM_LIVE="no"
  fi
fi

if [[ "$TEAM_LIVE" == "yes" ]]; then
  hr::info ""
  hr::info "Team is live (workspace '$LABEL', orchestrator present) — nothing to resume."
  hr::info "If the task looks stalled, poke the orchestrator: herdr agent attach orchestrator"
  exit 0
fi

hr::info ""
hr::info "Orphaned in-flight work: no live team for workspace '$LABEL'."
[[ "$TEAM_LIVE" == "unknown" ]] \
  && hr::warn "liveness unconfirmed (Herdr not reachable) — treating the team as down."

# ---- dry run: report the plan, change nothing ----------------------------------
if [[ $DRY_RUN -eq 1 ]]; then
  hr::info ""
  hr::info "--dry-run: the resume plan (nothing changed):"
  hr::info "  1. factory-up.sh $PROJECT   (re-provision the roster; reuses any live agents)"
  hr::info "  2. dispatch a Resume-mode prompt to the orchestrator — reconstruct,"
  hr::info "     reconcile the graph with reality, continue the loop:"
  printf '%s' "$TICKET_SUMMARY"
  exit 0
fi

hr::server_ready || hr::die "no reachable Herdr server — start one (run 'herdr'), then re-run factory-resume."

# ---- apply: re-provision -------------------------------------------------------
FACTORY_VERSION="unknown"
if git -C "$ROOT" rev-parse --git-dir >/dev/null 2>&1; then
  FACTORY_VERSION="$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || true)"
  if [[ -n "$FACTORY_VERSION" ]]; then
    [[ -z "$(git -C "$ROOT" status --porcelain 2>/dev/null)" ]] \
      || FACTORY_VERSION="$FACTORY_VERSION-dirty"
  fi
fi

hr::info ""
hr::info "== re-provisioning (factory-up) =="
"$ROOT/scripts/factory-up.sh" "$PROJECT" --label "$LABEL"

# ---- apply: resume prompt ------------------------------------------------------
# Sidebar task slug: the first in-flight task (the prompt lists them all; the
# foreman picks the most recent when several are in flight).
resume_slug="$(printf '%s' "$TICKET_SUMMARY" | grep -oE 'task [a-z0-9_-]+:' | head -1 | sed 's/^task //; s/:$//')"

GH_PROMPT_LINE="GitHub mode: $GH_MODE_LINE"
[[ "${GH_MODE_LINE%% *}" != "on" ]] \
  || GH_PROMPT_LINE="$GH_PROMPT_LINE. Read $ROOT/roles/orchestrator-github.md first: the GitHub loop is there."

prompt_file="$(mktemp)"
trap 'rm -f "$prompt_file"' EXIT
cat > "$prompt_file" <<EOF
Resume dispatched via factory-resume.sh (factory blueprint version: $FACTORY_VERSION).

Project:   $PROJECT
Factory scripts: $ROOT/scripts
$GH_PROMPT_LINE

The team was restarted mid-task. This is NOT a new task and NOT a kickoff —
the work exists and the direction was already given. Run your brief's Resume
mode: reconstruct, reconcile, and continue. Do not re-decompose, do not
re-confirm direction, do not restart from scratch.

Scope: this project only ($PROJECT). Tickets, PRs, or signals belonging to
another project are misrouted — report them to the human, never continue
them from this team.

In-flight state (from .factory/ at dispatch time):
$TICKET_SUMMARY
1. Reconstruct before acting — the ticket graph is a hint, artifacts are
   truth. Run factory-inbox.sh (the human may have commented during the
   downtime), factory-gh.sh for this task's issues/PRs/verdicts, git log,
   and read the ticket files + reports under .factory/.
2. Reconcile the graph with reality: a ticket marked working may already be
   merged, one marked ready may already have an open PR. Correct the
   statuses, then continue the loop from the earliest unfinished step — the
   round in flight, the merge pending, the gate half-run.
3. If several tasks are in flight, resume the most recent and report the
   rest. If the evidence contradicts itself enough that continuing would be
   a guess, park: document, notify the human, stop.
EOF

# Dispatch through the workspace-scoped pane id — never a bare name lookup:
# Herdr agent names are per-server, and a name can resolve to another
# factory's team (how one project's work once leaked into another's panes).
ws_id="$(hr::workspace_find "$LABEL")"
orch_pane=""
[[ -n "$ws_id" ]] && orch_pane="$(hr::agent_pane_in "$ws_id" orchestrator)"
[[ -n "$orch_pane" ]] \
  || hr::die "orchestrator is not live after re-provision — inspect: herdr agent attach orchestrator"

if ! hr::agent_prompt_file "$orch_pane" "$prompt_file"; then
  hr::die "failed to dispatch the resume prompt — inspect: herdr agent attach orchestrator"
fi

# Sidebar: the work resumes mid-flight; report the task + build phase.
[[ -n "$resume_slug" ]] && \
  "$ROOT/scripts/factory-stage.sh" "$PROJECT" build --task "$resume_slug" --label "$LABEL" \
    >/dev/null 2>&1 || true

hr::notify "factory resume: $LABEL" "in-flight work re-dispatched ($INFLIGHT_N ticket(s))" none
hr::info ""
hr::info "Resume dispatched. Follow: herdr agent attach orchestrator"
hr::info "Artifacts: $PROJECT/.factory/  |  the foreman reconciles and continues."
