#!/usr/bin/env bash
#
# factory-stats.sh — measure where the time of a task went.
#
# Splits the time of a task into building, checking, foreman alone and nobody
# busy, from the agents' own session logs. Time the Mac slept is left out.
# factory-stage.sh runs this at `closed`; run it by hand to look again, or to
# measure a task from before the measuring existed (--from and --to).
#
# Usage:
#   factory-stats.sh <project-dir> <task-slug> [options]
#   factory-stats.sh <project-dir> --list
#
# Options:
#   --from TIME   Start, e.g. "2027-01-01 18:23" (default: the recorded intake).
#   --to TIME     End (default: the recorded close, or now while it runs).
#   --no-save     Print only.
#   --list        Print every measured task, with the median and the share
#                 of checking.
#   -h, --help    Show this help.
#
# Results: <project>/.factory/stats/times.csv, one row per run. Only Claude
# Code agents can be measured; other kinds keep their logs elsewhere. Sleep is
# known on macOS only. Needs no Herdr server.
# Compatible with bash 3.2 (macOS system bash).

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/herdr.sh
source "$ROOT/scripts/lib/herdr.sh"

usage() { sed -n '2,25p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }

PROJECT=""
TASK_SLUG=""
LIST=0
args=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    --from)    args+=(--from "${2:?--from requires a value}"); shift ;;
    --to)      args+=(--to "${2:?--to requires a value}"); shift ;;
    --no-save) args+=(--no-save) ;;
    --list)    LIST=1; args+=(--list) ;;
    -h|--help) usage; exit 0 ;;
    -*)        hr::die "unknown option: $1 (see --help)" ;;
    *)
      if [[ -z "$PROJECT" ]]; then PROJECT="$1"
      elif [[ -z "$TASK_SLUG" ]]; then TASK_SLUG="$1"
      else hr::die "unexpected argument: $1 (see --help)"
      fi ;;
  esac
  shift
done

[[ -n "$PROJECT" ]] && [[ -n "$TASK_SLUG" || $LIST -eq 1 ]] \
  || { usage >&2; hr::die "usage: factory-stats.sh <project-dir> <task-slug>"; }
[[ -d "$PROJECT" ]] || hr::die "not a directory: $PROJECT"
hr::require jq python3

ROLES="$(python3 "$ROOT/scripts/lib/factory-config.py" --project "$PROJECT" --with all \
  | jq -c '[.roles[] | {key: .id, value: .stage}] | from_entries')" \
  || hr::die "factory-config.py failed — is factory.toml valid?"

exec python3 "$ROOT/scripts/lib/factory-stats.py" --project "$PROJECT" --roles "$ROLES" \
  ${TASK_SLUG:+--task "$TASK_SLUG"} ${args[@]+"${args[@]}"}
