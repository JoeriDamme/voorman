#!/usr/bin/env bash
# tests/run.sh — behavior tests of the scripts, against a fake Herdr.
# Starts no agents and touches no live team. Run by scripts/check.sh.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# The groups wait for timers, and do not depend on each other: run them side
# by side, each with a fake Herdr and a project of its own.
if [[ $# -eq 0 ]]; then
  logs="$(mktemp -d)"; trap 'rm -rf "$logs"' EXIT
  groups=(wait awake team stage); pids=(); failed=0
  for group in "${groups[@]}"; do
    "${BASH_SOURCE[0]}" "$group" >"$logs/$group" 2>&1 & pids+=("$!")
  done
  python3 "$ROOT/tests/test_stats.py" || failed=1
  for i in "${!groups[@]}"; do
    wait "${pids[i]}" || failed=1
    cat "$logs/${groups[i]}"
  done
  exit "$failed"
fi
GROUP="$1"

TMP="$(cd "$(mktemp -d)" && pwd -P)"
trap '"$ROOT/scripts/factory-awake.sh" "$TMP/demo" stop >/dev/null 2>&1 || true; rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin" "$TMP/demo/.factory/t/reports"
export PATH="$TMP/bin:$PATH" FAKE="$TMP" VOORMAN_WAIT_POLL=1 VOORMAN_WAIT_QUIET=0 VOORMAN_AWAKE_TICK=1
P="$TMP/demo"; R="$P/.factory/t/reports"

# The fake answers from $FAKE/agents.json and logs every call.
cat > "$TMP/bin/herdr" <<'F'
#!/usr/bin/env bash
echo "$*" >> "$FAKE/calls"
case "$1 $2" in
  "workspace list") echo '{"result":{"workspaces":[{"workspace_id":"w1","label":"demo"}]}}' ;;
  "agent list") cat "$FAKE/agents.json" ;;
  "pane split") echo '{"result":{"pane":{"pane_id":"new-'"$3"'"}}}' ;;
  "pane close") jq --arg p "$3" '.result.agents |= map(select(.pane_id != $p))' "$FAKE/agents.json" > "$FAKE/a" && mv "$FAKE/a" "$FAKE/agents.json" ;;
  "tab list") echo '{"result":{"tabs":[{"tab_id":"t1","label":"team"}]}}' ;;
  "tab create") echo '{"result":{"tab":{"tab_id":"t9"},"root_pane":{"pane_id":"tab-pane"}}}' ;;
  "pane list") echo '{"result":{"panes":[]}}' ;;
  *) echo '{}' ;;
esac
F
printf '#!/usr/bin/env bash\necho "$$ $*" >> "$FAKE/caffeinate"\nexec sleep 30\n' > "$TMP/bin/caffeinate"
chmod +x "$TMP/bin/"*

team() { # name:status ... in workspace w1, pane = p-<name>
  printf '%s\n' "$@" | jq -R 'split(":") | {name: .[0], agent_status: .[1], workspace_id: "w1", pane_id: ("p-" + .[0])}' \
    | jq -s '{result: {agents: .}}' > "$TMP/agents.json"
}
ok() { printf 'ok    %s\n' "$1"; }
check() { # name, expected exit code, expected text, command...
  local name="$1" code="$2" text="$3" out rc=0; shift 3
  out="$("$@" 2>&1)" || rc=$?
  if [[ $rc -ne $code || "$out" != *"$text"* ]]; then
    printf 'FAIL  %s: exit %s (expected %s), output:\n%s\n' "$name" "$rc" "$code" "$out" >&2; exit 1
  fi
  ok "$name"
}
wait_for() { "$ROOT/scripts/factory-wait.sh" "$P" "$@"; }

if [[ $GROUP == wait ]]; then
# ---- factory-wait --------------------------------------------------------------
team dev-1:working qa:idle
printf 'Status: IN PROGRESS\n' > "$R/dev-1.md"
check "wait: unfinished report, agent works"   1 "timeout"  wait_for --timeout 2 dev-1=.factory/t/reports/dev-1.md
check "wait: idle agent without a report"      2 "stalled"  wait_for --stall 2 qa=.factory/t/reports/qa.md
check "wait: agent that is not there"          2 "gone"     wait_for docs=.factory/t/reports/docs.md
printf 'Status: final\n' > "$R/dev-1.md"
check "wait: final report"                     0 "final: dev-1" wait_for qa=.factory/t/reports/qa.md dev-1="$R/dev-1.md"
check "wait: final report of an earlier round" 1 "timeout"  wait_for --timeout 1 --after $(( $(date +%s) + 60 )) dev-1="$R/dev-1.md"
printf 'Status: IN PROGRESS\n\nBLOCKER: loses rows\n' > "$R/dev-1.md"
check "wait: new blocker"                      0 "blockers: 1" wait_for --blockers 0 dev-1="$R/dev-1.md"
check "wait: known blocker"                    1 "timeout"  wait_for --timeout 1 --blockers 1 dev-1="$R/dev-1.md"
team dev-1:blocked
check "wait: dialog"                           3 "blocked"  wait_for dev-1="$R/dev-1.md"
check "wait: wrong call"                       4 "expected <agent>=<report>" wait_for dev-1

fi
if [[ $GROUP == awake ]]; then
# ---- factory-awake -------------------------------------------------------------
team dev-1:working
"$ROOT/scripts/factory-awake.sh" "$P" start >/dev/null
sleep 3
check "awake: watcher runs"                    0 "watching" "$ROOT/scripts/factory-awake.sh" "$P" status
(( $(wc -l < "$TMP/caffeinate") >= 2 )) || { echo "FAIL  awake: work does not renew" >&2; exit 1; }
ok "awake: work renews"
team dev-1:idle; sleep 2; before="$(wc -l < "$TMP/caffeinate")"; sleep 3
[[ "$before" == "$(wc -l < "$TMP/caffeinate")" ]] || { echo "FAIL  awake: renews for an idle team" >&2; exit 1; }
ok "awake: an idle team does not renew"
last="$(tail -n 1 "$TMP/caffeinate" | cut -d' ' -f1)"
"$ROOT/scripts/factory-awake.sh" "$P" stop >/dev/null; sleep 1
check "awake: stopped"                         1 "not running" "$ROOT/scripts/factory-awake.sh" "$P" status
if kill -0 "$last" 2>/dev/null; then echo "FAIL  awake: caffeinate left behind" >&2; exit 1; fi
ok "awake: nothing left behind"

fi
if [[ $GROUP == team ]]; then
# ---- on-demand roles and fresh agents --------------------------------------------
config() { python3 "$ROOT/scripts/lib/factory-config.py" --project "$P" "$@" | jq -c '[.roles[].id, .layout.columns[][]] | map(select(. == "qa-2")) | length'; }
check "config: on-demand role is left out"     0 "0" config
check "config: --with brings it in"            0 "2" config --with qa-2
team orchestrator:idle dev-1:working
: > "$TMP/calls"
check "fresh: refused while an agent works"    1 "dev-1(working)" "$ROOT/scripts/factory-up.sh" "$P" --fresh --no-briefs
if grep -q '^pane close' "$TMP/calls"; then echo "FAIL  fresh: closed a pane anyway" >&2; exit 1; fi
team orchestrator:idle dev-1:done qa-2:idle
check "fresh: replaces the live agents"        0 "8 started, 0 reused" "$ROOT/scripts/factory-up.sh" "$P" --fresh --no-briefs
grep -q '^agent start dev-1 .*--pane new-p-dev-1' "$TMP/calls" || { echo "FAIL  fresh: dev-1 not in its own place" >&2; exit 1; }
if grep -q '^agent start qa-2' "$TMP/calls"; then echo "FAIL  fresh: started an on-demand role" >&2; exit 1; fi
ok "fresh: same place, on-demand role stays away"

fi
if [[ $GROUP == stage ]]; then
# ---- factory-stage: the clock and the watcher ride along ---------------------------
team orchestrator:working
export CLAUDE_CONFIG_DIR="$TMP/claude"
logs="$CLAUDE_CONFIG_DIR/projects/$(printf '%s' "$P" | tr -c 'A-Za-z0-9' '-')"; mkdir -p "$logs"
stage() { "$ROOT/scripts/factory-stage.sh" "$P" "$@"; }
check "stage: kickoff starts no clock"         0 "phase=kickoff" stage kickoff --clear-task
[[ ! -e "$P/.factory/stats/events.tsv" ]] || { echo "FAIL  stage: kickoff was recorded" >&2; exit 1; }
check "stage: intake keeps the Mac awake"      0 "stays awake" stage intake --task my-task
now() { date -u +%Y-%m-%dT%H:%M:%SZ; }
printf '{"type":"user","timestamp":"%s","message":{"content":"You are dev-1 (Developer) on the Herdr software factory team, working in %s. Go"}}\n' "$(now)" "$P" > "$logs/s.jsonl"
sleep 2
printf '{"type":"system","subtype":"turn_duration","timestamp":"%s"}\n' "$(now)" >> "$logs/s.jsonl"
check "stage: closed measures the last task"   0 "my-task: 0 min" stage closed
check "stage: closed lets the Mac sleep"       1 "not running" "$ROOT/scripts/factory-awake.sh" "$P" status
check "stats: the task is in the list"         0 "1 task(s)" "$ROOT/scripts/factory-stats.sh" "$P" --list
fi
