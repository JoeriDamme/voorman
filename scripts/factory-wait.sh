#!/usr/bin/env bash
#
# factory-wait.sh — wait until an agent's report is there.
#
# The report decides, not the state of the agent: an agent whose background
# shell still runs looks "done" to Herdr. Only when an agent has not been
# working for 6 minutes, and its report did not change either, is it stalled.
#
# Usage:
#   factory-wait.sh <project-dir> [options] <agent>=<report> [<agent>=<report> ...]
#
# A relative <report> is relative to the project. With several pairs, it ends
# at the first one that has something to say; wait again for the rest.
#
# Options:
#   --after EPOCH    Only accept a report written at or after this moment. Take
#                    it before you prompt (t=$(date +%s)): a report of an
#                    earlier round is final too.
#   --blockers N     Also end when the reports, finished or not, hold more than
#                    N lines that start with "BLOCKER" (N = those you know).
#   --timeout SEC    Give up waiting after SEC (default 3300). Use 540 when you
#                    cannot run this in the background.
#   --stall SEC      Seconds without any sign of work (default 360).
#   -h, --help       Show this help.
#
# A report is final when its first 3 lines do not say IN PROGRESS and it has
# not changed for 10 seconds. Time that the machine slept does not count.
#
# Exit: 0 final (or new blockers) | 1 timeout, still working: wait again |
#   2 stalled or gone: read the agent before you act | 3 blocked at a dialog |
#   4 wrong call or no team.
# Compatible with bash 3.2 (macOS system bash).

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/herdr.sh
source "$ROOT/scripts/lib/herdr.sh"

usage() { sed -n '2,32p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }
bad() { printf 'error: %s\n' "$*" >&2; exit 4; }

POLL="${VOORMAN_WAIT_POLL:-5}"
QUIET="${VOORMAN_WAIT_QUIET:-10}"
AFTER=0
BLOCKERS=""
TIMEOUT=3300
STALL=360
PROJECT=""
agents=()
reports=()

number() { [[ "$2" =~ ^[0-9]+$ ]] || bad "$1 needs a whole number, got '$2'"; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --after|--blockers|--timeout|--stall)
      number "$1" "${2:-}"
      case "$1" in
        --after) AFTER="$2" ;;
        --blockers) BLOCKERS="$2" ;;
        --timeout) TIMEOUT="$2" ;;
        --stall) STALL="$2" ;;
      esac
      shift ;;
    -h|--help) usage; exit 0 ;;
    -*) bad "unknown option: $1 (see --help)" ;;
    *)
      if [[ -z "$PROJECT" ]]; then PROJECT="$1"
      elif [[ "$1" == ?*=?* ]]; then
        agents+=("${1%%=*}")
        case "${1#*=}" in
          /*) reports+=("${1#*=}") ;;
          *)  reports+=("$PROJECT/${1#*=}") ;;
        esac
      else bad "expected <agent>=<report>, got '$1'"
      fi ;;
  esac
  shift
done

[[ -n "$PROJECT" && ${#agents[@]} -gt 0 ]] || { usage >&2; bad "nothing to wait for"; }
[[ -d "$PROJECT" ]] || bad "not a directory: $PROJECT"
for tool in jq python3 herdr; do
  command -v "$tool" >/dev/null 2>&1 || bad "required command not found: $tool"
done
LABEL="$(python3 "$ROOT/scripts/lib/factory-config.py" --project "$PROJECT" \
  | jq -r '.factory.workspace_label')" || bad "factory-config.py failed"
# Scoped to the team's workspace: a bare name can be an agent of another team.
WS="$(hr::workspace_find "$LABEL" || true)"
[[ -n "$WS" ]] || bad "no workspace '$LABEL' — is the team up?"

changed_at() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null || echo 0; }

is_final() { # $1 = report, $2 = its modification time
  [[ -s "$1" ]] && (( $2 >= AFTER )) && (( $(date +%s) - $2 >= QUIET )) \
    && ! head -n 3 "$1" | grep -q 'IN PROGRESS'
}

still=()   # per pair: seconds without a sign of work
seen=()    # per pair: last modification time
for i in "${!agents[@]}"; do still[i]=0; seen[i]=""; done

# Counted in polls, not by the clock: a machine that slept would otherwise
# wake up to agents that seem stalled.
waited=0
while :; do
  listing="$(herdr agent list 2>/dev/null || true)"
  found=0
  for i in "${!agents[@]}"; do
    agent="${agents[i]}"; report="${reports[i]}"
    changed="$(changed_at "$report")"
    if is_final "$report" "$changed"; then
      printf 'final: %s %s\n' "$agent" "$report"
      exit 0
    fi
    if [[ -n "$BLOCKERS" && -f "$report" ]]; then
      found=$((found + $(grep -cE '^[-*# ]*BLOCKER' "$report" || true)))
    fi
    # No answer from Herdr says nothing about the agent.
    [[ -n "$listing" ]] || continue
    state="$(jq -r --arg ws "$WS" --arg name "$agent" \
      '[.result.agents[] | select(.workspace_id == $ws and .name == $name) | .agent_status][0] // "gone"' \
      <<<"$listing" 2>/dev/null || echo unknown)"
    if [[ "$state" == "blocked" ]]; then
      printf 'blocked: %s waits at a dialog — herdr agent read %s\n' "$agent" "$agent"
      exit 3
    fi
    if [[ "$state" == "working" || "$changed" != "${seen[i]}" ]]; then
      still[i]=0
    else
      still[i]=$((still[i] + POLL))
    fi
    seen[i]="$changed"
    if [[ "$state" == "gone" ]] && (( still[i] >= 3 * POLL )); then
      printf 'gone: %s is not in the team, and there is no final report\n' "$agent"
      exit 2
    fi
    if (( still[i] >= STALL )); then
      printf 'stalled: %s is %s, %ss without a sign of work and no final report — read it before you act: herdr agent read %s\n' \
        "$agent" "$state" "${still[i]}" "$agent"
      exit 2
    fi
  done
  if [[ -n "$BLOCKERS" ]] && (( found > BLOCKERS )); then
    printf 'blockers: %s in the reports so far\n' "$found"
    exit 0
  fi
  if (( waited >= TIMEOUT )); then
    printf 'timeout: still working after %ss — wait again\n' "$waited"
    exit 1
  fi
  sleep "$POLL"
  waited=$((waited + POLL))
done
