#!/usr/bin/env bash
#
# factory-retro.sh — run a retrospective on a finished factory task.
#
# Bundles the run's evidence (the project's .factory/<task-slug>/ artifacts
# plus the task's git history) into retro/inbox/<date>-<slug>/ in this repo,
# then dispatches a 'retro' agent that runs the retro skill's process against
# the bundle. The agent writes retro/proposals/<date>-<slug>.md — proposals
# only; applying changes to briefs/scripts stays a human-reviewed step.
#
# Usage:
#   factory-retro.sh <project-dir> <task-slug> [options]
#
# Options:
#   --kind K       Agent kind for the retro agent (default: the
#                  blueprint's defaults.agent_kind).
#   --no-agent     Build the evidence bundle only; print the retro prompt.
#   -h, --help     Show this help.
#
# The retro workspace is separate from the team workspace: retros review this
# factory repo, not the target project. See retro/README.md for the loop.
#
# Compatible with bash 3.2 (macOS system bash).

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/herdr.sh
source "$ROOT/scripts/lib/herdr.sh"
# shellcheck source=lib/agent-kinds.sh
source "$ROOT/scripts/lib/agent-kinds.sh"

# Default to the blueprint's agent kind — a claude shop's retro agent
# should not come up as opencode. --kind overrides.
KIND="$(voorman_default_kind "$ROOT/factory.toml")"
NO_AGENT=0
PROJECT=""
SLUG=""

usage() { sed -n '2,23p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --kind)     KIND="${2:?--kind requires a value}"; shift ;;
    --no-agent) NO_AGENT=1 ;;
    -h|--help)  usage; exit 0 ;;
    -*)         hr::die "unknown option: $1 (see --help)" ;;
    *)
      if [[ -z "$PROJECT" ]]; then PROJECT="$1"
      elif [[ -z "$SLUG" ]]; then SLUG="$1"
      else hr::die "unexpected argument: $1"
      fi ;;
  esac
  shift
done

[[ -n "$PROJECT" && -n "$SLUG" ]] || { usage >&2; hr::die "usage: factory-retro.sh <project-dir> <task-slug>"; }
[[ -d "$PROJECT" ]] || hr::die "not a directory: $PROJECT"

EVID="$PROJECT/.factory/$SLUG"
[[ -d "$EVID/reports" ]] || hr::die "no reports in $EVID/reports — did task '$SLUG' run in $PROJECT?"

hr::require jq

DATE="$(date +%Y%m%d)"
BUNDLE="$ROOT/retro/inbox/$DATE-$SLUG"
PROPOSAL="$ROOT/retro/proposals/$DATE-$SLUG.md"

# ---- evidence bundle ------------------------------------------------------
mkdir -p "$BUNDLE" "$ROOT/retro/proposals"
cp -R "$EVID/." "$BUNDLE/"
{
  printf '# Run evidence — git history (%s @ %s)\n\n' "$SLUG" "$PROJECT"
  if git -C "$PROJECT" rev-parse --git-dir >/dev/null 2>&1; then
    printf '## Subjects\n\n```\n'
    git -C "$PROJECT" log --format='%h | %s' 2>/dev/null || true
    printf '```\n\n## Full messages (latest 20)\n\n```\n'
    git -C "$PROJECT" log -20 --format='--- %h ---%n%B' 2>/dev/null || true
    printf '```\n'
  else
    printf '(the project is not a git repository)\n'
  fi
} > "$BUNDLE/git-log.md"

hr::info "Evidence bundle: $BUNDLE"

# ---- retro prompt ----------------------------------------------------------
prompt_file="$(mktemp)"
trap 'rm -f "$prompt_file"' EXIT
cat > "$prompt_file" <<EOF
You are the retro agent for the voorman repo at $ROOT.

Run a retrospective on factory run $SLUG (project: $PROJECT, date: $DATE).

Evidence bundle: $BUNDLE — spec, tickets, all role reports (including the
process notes of the orchestrator), and the git log of the task.

Process: read the retro skill (~/.agents/skills/retro/SKILL.md, or the
project copy) and execute its steps directly — it is written as a
user-invoked command; the human triggered it through factory-retro.sh.
Adapt its improvement categories to the factory: the environment under
review is THIS repo — the role briefs (roles/*.md), the scripts
(scripts/*.sh, scripts/lib/), and the blueprint (factory.toml) — not a
product codebase. Read the current briefs before proposing edits.

Output: write $PROPOSAL using the template in retro/README.md. Findings in
severity order; each with evidence (quoted from the bundle), the exact
proposed change (file + edit), rationale, and risk. Include a no-ops section
for candidates considered and rejected.

Hard rules: propose only — never edit briefs or scripts, never commit,
never touch the project repo. When done, reply with a one-line summary and
send a silent notification:
herdr notification show "retro: $SLUG proposal ready" --body "$PROPOSAL"
EOF

if [[ $NO_AGENT -eq 1 ]]; then
  hr::info ""
  hr::info "--no-agent: bundle ready. Run the retro yourself — e.g. paste the prompt below into an agent session:"
  hr::info ""
  cat "$prompt_file"
  exit 0
fi

hr::require herdr
if ! hr::server_ready; then
  hr::die "no reachable Herdr server. Start one first: run 'herdr' (or 'herdr server'), then re-run — or use --no-agent to build the bundle only."
fi

# ---- retro workspace + agent -----------------------------------------------
WS_LABEL="factory-retro"
workspace_id="$(hr::workspace_find "$WS_LABEL")"
if [[ -z "$workspace_id" ]]; then
  created="$(herdr workspace create --cwd "$ROOT" --label "$WS_LABEL" --no-focus)" \
    || hr::die "workspace create failed:
$created"
  workspace_id="$(jq -r '.result.workspace.workspace_id' <<<"$created")"
  hr::info "Created workspace '$WS_LABEL' ($workspace_id)"
else
  hr::info "Reusing workspace '$WS_LABEL' ($workspace_id)"
fi

retro_pane="$(hr::agent_pane retro)"
if [[ -n "$retro_pane" ]]; then
  hr::info "Reusing live retro agent (pane $retro_pane)"
else
  target_pane="$(herdr pane list --workspace "$workspace_id" \
    | jq -r '.result.panes[0].pane_id // empty')"
  [[ -n "$target_pane" ]] || hr::die "no pane to host the retro agent in $workspace_id"
  hr::pane_rename "$target_pane" "retro"
  hr::report_tokens "$target_pane" "retro" "retro"
  hr::agent_start "retro" "$KIND" "$target_pane" \
    || hr::die "could not start the retro agent ($KIND in $target_pane)"
  hr::info "Started retro agent ($KIND) in pane $target_pane"
fi

hr::agent_prompt_file "retro" "$prompt_file" \
  || hr::die "failed to send the retro prompt"

hr::info ""
hr::info "Retro agent dispatched. It writes: $PROPOSAL (silent notification when done)."
hr::info "Review the proposal, then apply accepted findings by hand or via an"
hr::info "agent session — proposals are never applied automatically (retro/README.md)."
hr::notify "retro: $SLUG dispatched" "proposal: $PROPOSAL" none
