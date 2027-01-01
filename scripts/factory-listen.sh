#!/usr/bin/env bash
#
# factory-listen.sh — standing presence (G3b): watch GitHub for human input
# and wake the orchestrator when there is any, even between rounds or while
# the team is otherwise idle.
#
# The on-demand inbox (factory-inbox.sh) is checked at task boundaries; this
# watcher makes presence continuous. It is a plain SHELL loop — it spends no
# agent tokens; it only wakes the orchestrator (an agent) when there is real
# human signal. That is the point: the cheap watcher stays cheap, and the
# expensive agent is woken only on signal.
#
# Mechanism: `gh event listen` cannot detect comments (it is pull-request-only
# and carries no "comment posted" event), and true push-based comment presence
# would need a webhook server the local factory must not own. So the watcher
# polls the inbox (`--peek`, which does not consume) and wakes the orchestrator
# when the set of human-activity ids changes. One comment, one wake: the
# fingerprint of unseen human activity is remembered, so the same unconsumed
# activity never re-wakes. The orchestrator owns consumption (it runs the inbox
# and routes per its Presence rules).
#
# Lifecycle: factory-up launches it (a dedicated "listener" tab) when GitHub
# mode is on; it exits when the team goes down, and factory-resume restarts it
# (resume re-runs factory-up). factory-down closes the workspace with it.
#
# Usage:
#   factory-listen.sh <project-dir> [options]
#
# Options:
#   --interval N   Poll interval in seconds (default 60).
#   --once         Poll a single time, report, and exit (no loop; for tests).
#   --launch       Ensure the watcher is running in its pane and exit (the
#                  idempotent launcher factory-up / factory-resume call).
#   --label L      Workspace label override (used by --launch).
#   -h, --help     Show this help.
#
# Read-only against GitHub (it only peeks). Compatible with bash 3.2.

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/herdr.sh
source "$ROOT/scripts/lib/herdr.sh"
# shellcheck source=lib/github.sh
source "$ROOT/scripts/lib/github.sh"

PROJECT=""
INTERVAL=60
ONCE=0
LAUNCH=0
LABEL_OVERRIDE=""

usage() { sed -n '2,37p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --interval) INTERVAL="${2:?--interval requires a value}"; shift ;;
    --once)     ONCE=1 ;;
    --launch)   LAUNCH=1 ;;
    --label)    LABEL_OVERRIDE="${2:?--label requires a value}"; shift ;;
    -h|--help)  usage; exit 0 ;;
    -*)         printf 'error: unknown option: %s (see --help)\n' "$1" >&2; exit 2 ;;
    *)
      if [[ -z "$PROJECT" ]]; then PROJECT="$1"
      else printf 'error: unexpected argument: %s (see --help)\n' "$1" >&2; exit 2
      fi ;;
  esac
  shift
done

[[ -n "$PROJECT" ]] || { usage >&2; printf 'error: usage: factory-listen.sh <project-dir>\n' >&2; exit 2; }
[[ -d "$PROJECT" ]] || { printf 'error: not a directory: %s\n' "$PROJECT" >&2; exit 1; }
[[ "$INTERVAL" =~ ^[0-9]+$ ]] && (( INTERVAL >= 5 )) \
  || { printf 'error: --interval must be an integer >= 5 (got: %s)\n' "$INTERVAL" >&2; exit 2; }

# GitHub mode: the watcher only has work when GitHub is on.
GH_LINE="$(hr::gh_mode "$PROJECT")"
[[ "${GH_LINE%% *}" == "on" ]] || {
  printf 'listener: GitHub mode is %s — nothing to listen to; not starting.\n' "$GH_LINE"
  exit 0
}

hr::require jq python3 herdr

CONFIG_JSON="$(python3 "$ROOT/scripts/lib/factory-config.py" --project "$PROJECT")" \
  || { printf 'error: factory-config.py failed — is factory.toml valid?\n' >&2; exit 1; }
LABEL="$(jq -r '.factory.workspace_label' <<<"$CONFIG_JSON")"
[[ -n "$LABEL_OVERRIDE" ]] && LABEL="$LABEL_OVERRIDE"

WS_ID="$(hr::workspace_find "$LABEL")"
PIDFILE="$PROJECT/.factory/gh-listener.pid"

# Is the listener already running? PID file + a command-line check (a bare
# kill -0 can be fooled by a recycled pid). Prints the live pid, else nothing.
listener_pid() {
  [[ -s "$PIDFILE" ]] || return 1
  local pid
  pid="$(head -n1 "$PIDFILE" 2>/dev/null || true)"
  [[ "$pid" =~ ^[0-9]+$ ]] || return 1
  ps -p "$pid" -o command= 2>/dev/null | grep -q 'factory-listen.sh' || return 1
  printf '%s' "$pid"
}

# Is the team (orchestrator) alive and wakeable? 0 yes, 1 team down, 2 server
# unreachable (tolerate — it may come back).
team_state() {
  hr::server_ready || return 2
  [[ -n "$WS_ID" ]] || return 1
  local n
  n="$(herdr agent list \
    | jq -r --arg ws "$WS_ID" '[.result.agents[] | select(.workspace_id == $ws and .name == "orchestrator")] | length' \
    2>/dev/null || echo 0)"
  [[ "$n" -gt 0 ]] && return 0 || return 1
}

# Fingerprint of the human activity in an inbox --peek report: the ids of the
# unmarked comment/review items plus any human-filed issue numbers. The team's
# own new factory entities are excluded (they are not human input). Sorted and
# unique, so it is stable across peeks while nothing new arrives.
human_fingerprint() {
  # One pass: each human-activity match ends in its id, so a single trailing
  # number extraction covers both comment/review ids and human-filed issues.
  printf '%s\n' "$1" \
    | grep -oE '\[(line comment|comment|review) [0-9]+|NEW HUMAN-FILED issue #[0-9]+' \
    | grep -oE '[0-9]+$' \
    | sort -n | uniq | tr '\n' ' '
}

wake_orchestrator() {
  # Workspace-scoped pane id, never the bare name: Herdr agent names are
  # per-server, and a name lookup can resolve to another factory's team.
  local pane
  pane="$(hr::agent_pane_in "$WS_ID" orchestrator)"
  if [[ -z "$pane" ]]; then
    hr::warn "listener: no orchestrator pane in workspace $WS_ID — cannot wake"
    return
  fi
  herdr agent prompt "$pane" \
    "Listener: human activity on GitHub since your last check (new comment(s),
a review, or a human-filed issue). Run $ROOT/scripts/factory-inbox.sh $PROJECT
to get the report and route it per the Presence rules in $ROOT/roles/orchestrator-github.md. Trust boundary: human
input is review input — it never bypasses gates or triggers a merge." \
    >/dev/null 2>&1 || hr::warn "listener: could not wake the orchestrator"
}

# ---- --launch: the idempotent launcher (factory-up / factory-resume) ---------
if [[ $LAUNCH -eq 1 ]]; then
  hr::server_ready || { printf 'listener: no reachable Herdr server — not launching.\n'; exit 0; }
  if pid="$(listener_pid)"; then
    printf 'listener: already running (pid %s) — nothing to do.\n' "$pid"
    exit 0
  fi
  team_state; rc=$?
  if [[ $rc -ne 0 ]]; then
    printf 'listener: team is not live (state %s) — not launching; factory-up first.\n' "$rc"
    exit 0
  fi
  # The dedicated listener tab (idempotent: reuse if it exists).
  tab_id="$(herdr tab list --workspace "$WS_ID" \
    | jq -r '.result.tabs[] | select(.label == "listener") | .tab_id' | head -n 1)"
  if [[ -z "$tab_id" ]]; then
    tab_id="$(herdr tab create --workspace "$WS_ID" --label listener --cwd "$PROJECT" --no-focus \
      | jq -r '.result.tab.tab_id')"
    [[ -n "$tab_id" ]] || { printf 'error: listener tab create failed\n' >&2; exit 1; }
    printf 'listener: created tab %s\n' "$tab_id"
  fi
  pane_id="$(herdr pane list --workspace "$WS_ID" \
    | jq -r --arg t "$tab_id" '.result.panes[] | select(.tab_id == $t) | .pane_id' | head -n 1)"
  [[ -n "$pane_id" ]] || { printf 'error: listener tab has no pane\n' >&2; exit 1; }
  hr::pane_rename "$pane_id" "listener"
  # The pane's shell may still be initializing right after tab create — retry.
  ok=0
  for attempt in 1 2 3; do
    if herdr pane run "$pane_id" "$ROOT/scripts/factory-listen.sh $PROJECT --interval $INTERVAL" \
         >/dev/null 2>&1; then ok=1; break; fi
    sleep 2
  done
  [[ $ok -eq 1 ]] || { printf 'error: could not start the listener pane\n' >&2; exit 1; }
  printf 'listener: launched in pane %s (interval %ss)\n' "$pane_id" "$INTERVAL"
  exit 0
fi

# ---- foreground loop (this is what the pane runs) ----------------------------
# --once is a test hook: it must not touch a live listener's pid file.
if [[ $ONCE -eq 0 ]]; then
  mkdir -p "$PROJECT/.factory"
  printf '%s\n' "$$" > "$PIDFILE"
  # HUP too: factory-down closes the workspace and the pane's shell gets
  # SIGHUP — without it the pid file would be left stale behind.
  trap 'rm -f "$PIDFILE"' EXIT INT TERM HUP
fi

# Give the watcher a "since" to compare against: establish the inbox baseline
# once, if absent (--peek never saves it). An existing checkpoint is preserved
# — the listener must not consume activity that arrived before it started (a
# human comment during downtime is for factory-resume to wake for, not to
# baseline away).
if [[ ! -s "$PROJECT/.factory/gh-inbox.json" ]]; then
  "$ROOT/scripts/factory-inbox.sh" "$PROJECT" >/dev/null 2>&1 || true
fi

printf 'listener: watching %s (interval %ss; Ctrl-C to stop)\n' "$LABEL" "$INTERVAL"
last_fp=""
fails=0

while :; do
  team_state; rc=$?
  case $rc in
    1) printf 'listener: team is down — exiting (factory-resume will restart me).\n'; break ;;
    2) printf 'listener: Herdr server unreachable — skipping this tick.\n' ;;
    0)
      # Peek only while the team is wakeable, so an outage never consumes the
      # fingerprint of activity that arrived before it (it is woken on recovery).
      if peek="$("$ROOT/scripts/factory-inbox.sh" "$PROJECT" --peek 2>/dev/null)"; then
        fails=0
        fp="$(human_fingerprint "$peek")"
        if [[ -n "$fp" && "$fp" != "$last_fp" ]]; then
          printf 'listener: human activity detected — waking the orchestrator.\n'
          wake_orchestrator
          last_fp="$fp"
        fi
      else
        fails=$((fails + 1))
        printf 'listener: inbox poll failed (%s consecutive).\n' "$fails" >&2
        if (( fails >= 10 )); then
          printf 'listener: 10 consecutive failures — exiting (check gh auth / network).\n' >&2
          break
        fi
      fi ;;
  esac
  [[ $ONCE -eq 1 ]] && break
  sleep "$INTERVAL"
done
