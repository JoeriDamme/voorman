#!/usr/bin/env bash
#
# factory-awake.sh — keep the Mac awake while the team works.
#
# A Mac that nobody touches falls asleep in the middle of a task, on power as
# well as on battery. `start` leaves a small watcher behind that looks once a
# minute whether an agent is working, and if so holds sleep off for another
# 15 minutes (`caffeinate -i`). A team that waits for you does not drain the
# battery. It does not help with the lid closed: that always sleeps.
#
# Usage:
#   factory-awake.sh <project-dir> start|stop|status [--label L]
#
# factory-stage.sh starts it when a task starts and stops it at `closed`; it
# also ends by itself when the team's workspace is gone. On other systems than
# macOS it does nothing.
# Compatible with bash 3.2 (macOS system bash).

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/herdr.sh
source "$ROOT/scripts/lib/herdr.sh"

LEASE=900   # seconds that one sign of work keeps the Mac awake
TICK="${VOORMAN_AWAKE_TICK:-60}"
MAX_MISSES=5

usage() { sed -n '2,18p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }

PROJECT=""
COMMAND=""
LABEL=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --label)   LABEL="${2:?--label requires a value}"; shift ;;
    -h|--help) usage; exit 0 ;;
    -*)        hr::die "unknown option: $1 (see --help)" ;;
    *)
      if [[ -z "$PROJECT" ]]; then PROJECT="$1"
      elif [[ -z "$COMMAND" ]]; then COMMAND="$1"
      else hr::die "unexpected argument: $1 (see --help)"
      fi ;;
  esac
  shift
done

[[ -n "$PROJECT" && -n "$COMMAND" ]] \
  || { usage >&2; hr::die "usage: factory-awake.sh <project-dir> start|stop|status"; }
[[ -d "$PROJECT" ]] || hr::die "not a directory: $PROJECT"
PROJECT="$(cd "$PROJECT" && pwd)"
PIDFILE="$PROJECT/.factory/awake.pid"

# Pid of the running watcher. The command line is checked too: a pid alone can
# belong to another process by now.
watcher_pid() {
  local pid
  [[ -s "$PIDFILE" ]] || return 1
  pid="$(head -n 1 "$PIDFILE")"
  [[ "$pid" =~ ^[0-9]+$ ]] || return 1
  ps -p "$pid" -o command= 2>/dev/null | grep -q 'factory-awake.sh' || return 1
  printf '%s' "$pid"
}

case "$COMMAND" in
  start)
    if ! command -v caffeinate >/dev/null 2>&1; then
      hr::info "awake: no caffeinate on this system — nothing to do"
      exit 0
    fi
    if pid="$(watcher_pid)"; then
      hr::info "awake: already watching (pid $pid)"
      exit 0
    fi
    hr::require jq python3 herdr
    if [[ -z "$LABEL" ]]; then
      LABEL="$(python3 "$ROOT/scripts/lib/factory-config.py" --project "$PROJECT" \
        | jq -r '.factory.workspace_label')" || hr::die "factory-config.py failed"
    fi
    mkdir -p "$PROJECT/.factory"
    # A session of its own: the watcher must outlive the agent or plugin
    # action that started it (macOS has no setsid command).
    python3 - "$PIDFILE" "${BASH_SOURCE[0]}" "$PROJECT" run --label "$LABEL" <<'PY'
import subprocess, sys
child = subprocess.Popen(["bash", *sys.argv[2:]], start_new_session=True,
                         stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                         stderr=subprocess.DEVNULL)
with open(sys.argv[1], "w", encoding="utf-8") as f:
    f.write(f"{child.pid}\n")
PY
    hr::info "awake: the Mac stays awake while the team works (not with the lid closed)"
    ;;
  stop)
    if pid="$(watcher_pid)"; then
      kill "$pid" 2>/dev/null || true
      hr::info "awake: stopped"
    fi
    rm -f "$PIDFILE"
    ;;
  status)
    if pid="$(watcher_pid)"; then
      hr::info "awake: watching (pid $pid)"
    else
      hr::info "awake: not running"
      exit 1
    fi
    ;;
  run) # internal: the watcher itself
    lease=""
    renew() {
      local old="$lease"
      caffeinate -i -t "$LEASE" &
      lease=$!
      [[ -z "$old" ]] || kill "$old" 2>/dev/null || true
    }
    # Leave the pid file alone when a newer watcher already owns it.
    cleanup() {
      [[ -z "$lease" ]] || kill "$lease" 2>/dev/null || true
      [[ "$(head -n 1 "$PIDFILE" 2>/dev/null || true)" != "$$" ]] || rm -f "$PIDFILE"
    }
    trap cleanup EXIT
    trap 'exit 0' INT TERM HUP
    renew
    misses=0
    while (( misses < MAX_MISSES )); do
      # Sleep in the background: a trap has to wait for a foreground child.
      sleep "$TICK" & wait $! || true
      ws="$(hr::workspace_find "$LABEL" 2>/dev/null || true)"
      if [[ -z "$ws" ]]; then misses=$((misses + 1)); continue; fi
      misses=0
      working="$(herdr agent list 2>/dev/null | jq -r --arg ws "$ws" \
        '[.result.agents[] | select(.workspace_id == $ws and .agent_status == "working")] | length' \
        2>/dev/null || echo 0)"
      [[ "${working:-0}" -eq 0 ]] || renew
    done
    ;;
  *) hr::die "unknown command: $COMMAND (expected start, stop or status)" ;;
esac
