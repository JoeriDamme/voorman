#!/usr/bin/env bash
#
# factory-doctor.sh — one-stop setup check for Voorman.
#
# Verifies everything the factory needs and prints PASS/FAIL/WARN lines
# with a fix hint per problem. Run it before the first factory-up, or any
# time something feels off:
#
#   scripts/factory-doctor.sh
#   scripts/factory-doctor.sh <project-dir>   (optional: also reports the
#       project's GitHub-mode state and branch-protection visibility)
#   herdr plugin action invoke voorman.team.factory-doctor
#
# Deliberately dependency-free: no herdr/jq required (discovering what is
# missing is the whole point). It sources only pure-bash data
# (scripts/lib/agent-kinds.sh), never the herdr-dependent shared lib.
# Exit 0 when nothing fails, 1 when at least one check fails (warnings
# never fail the run). Compatible with bash 3.2 (macOS system bash).

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/agent-kinds.sh
source "$ROOT/scripts/lib/agent-kinds.sh"

fails=0
warns=0

pass() { printf '  PASS  %s\n' "$1"; }
warn() { printf '  WARN  %s — %s\n' "$1" "$2"; warns=$((warns + 1)); }
fail() { printf '  FAIL  %s — %s\n' "$1" "$2"; fails=$((fails + 1)); }

echo "voorman doctor"

# ---- herdr CLI + reachable server -------------------------------------------
if command -v herdr >/dev/null 2>&1; then
  if herdr workspace list >/dev/null 2>&1; then
    pass "herdr CLI + reachable server"
  else
    fail "herdr server" "not reachable — start Herdr (run 'herdr' once), then retry"
  fi
else
  fail "herdr" "not on PATH — see https://herdr.dev"
fi

# ---- jq -----------------------------------------------------------------------
if command -v jq >/dev/null 2>&1; then
  pass "jq"
else
  fail "jq" "not on PATH — install it (brew install jq / apt install jq)"
fi

# ---- sleep (macOS) ------------------------------------------------------------
if [[ "$(uname -s)" == "Darwin" ]]; then
  if command -v caffeinate >/dev/null 2>&1; then
    pass "caffeinate (keeps the Mac awake during a task; keep the lid open)"
  else
    warn "caffeinate" "not on PATH — the Mac can fall asleep during a task"
  fi
fi

# ---- python3 >= 3.11 (tomllib) ------------------------------------------------
if command -v python3 >/dev/null 2>&1; then
  pyver="$(python3 -c 'import sys; print("%d.%d" % sys.version_info[:2])' 2>/dev/null || echo "?")"
  if python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' 2>/dev/null; then
    pass "python3 $pyver (>= 3.11, tomllib)"
  else
    fail "python3 $pyver" "need >= 3.11 for tomllib (blueprint parsing)"
  fi
else
  fail "python3" "not on PATH"
fi

# ---- agent CLI (blueprint default kind) --------------------------------------
kind="opencode"
if [[ -f "$ROOT/factory.toml" ]]; then
  # Deliberately crude: sed instead of the TOML parser, which may be the
  # thing that is missing.
  k="$(sed -n 's/^agent_kind *= *"\(.*\)"/\1/p' "$ROOT/factory.toml" | head -1)"
  [[ -n "$k" ]] && kind="$k"
fi
if command -v "$kind" >/dev/null 2>&1; then
  pass "agent CLI: $kind"
else
  warn "agent CLI: $kind" "blueprint default not on PATH — set defaults.agent_kind in factory.toml to an installed agent"
fi

# ---- gh CLI (GitHub mode — optional: the core factory works without it) ------
if command -v gh >/dev/null 2>&1; then
  if gh auth status >/dev/null 2>&1; then
    pass "gh CLI (authenticated)"
  else
    warn "gh CLI" "not authenticated — GitHub mode needs it: gh auth login"
  fi
else
  warn "gh CLI" "not on PATH — GitHub mode unavailable (brew install gh); the rest of the factory works without it"
fi

# ---- skills (the global directory for the blueprint's agent kind) ------------
skills_dir="$(voorman_skills_dir "$kind")"
missing=""
for s in to-tickets code-review tdd herdr; do
  [[ -d "$skills_dir/$s" ]] || missing="$missing $s"
done
if [[ -z "$missing" ]]; then
  pass "skills in $skills_dir (to-tickets, code-review, tdd, herdr)"
else
  warn "skills" "missing:$missing in $skills_dir (kind: $kind) — one command fixes it: factory-setup (plugin action voorman.team.factory-setup); it installs for the configured kind"
fi

# ---- blueprint parses (only meaningful with the parsers present) --------------
if command -v python3 >/dev/null 2>&1 && command -v jq >/dev/null 2>&1; then
  if python3 "$ROOT/scripts/lib/factory-config.py" --project "$ROOT" >/dev/null 2>&1; then
    pass "factory.toml parses"
  else
    fail "factory.toml" "does not parse — run scripts/check.sh for details"
  fi
fi

# ---- factory state (workspace hygiene) ----------------------------------------
# Needs herdr + jq + a reachable server; self-skips otherwise (the checks
# above already report what is missing — doctor stays dependency-free).
fs_issues=0
if command -v herdr >/dev/null 2>&1 && command -v jq >/dev/null 2>&1 \
  && herdr workspace list >/dev/null 2>&1 && [[ -f "$ROOT/factory.toml" ]]; then
  # Crude roster extraction (doctor's style: sed, not the TOML parser).
  # On-demand roles are not missing when they do not run: leave them out.
  roster_ids_f="$(awk '
    /^\[\[roles\]\]/ { if (id != "") print id; id = "" }
    /^id = "/ { split($0, q, "\""); id = q[2] }
    /^start = "on-demand"/ { id = "" }
    END { if (id != "") print id }' "$ROOT/factory.toml")"
  roster_count="$(printf '%s\n' "$roster_ids_f" | grep -c . || true)"
  agents_json="$(herdr agent list 2>/dev/null || echo '{"result":{"agents":[]}}')"
  ws_json="$(herdr workspace list 2>/dev/null || echo '{"result":{"workspaces":[]}}')"

  # Factory workspaces: hosts live agents carrying a $role token, or panes
  # labeled with a roster role id (factory-up renames panes to role ids).
  factory_ws="$(jq -r '.result.agents[] | select((.tokens.role // "") != "") | .workspace_id' <<<"$agents_json" | sort -u)"
  while read -r wid _wlabel; do
    [[ -z "$wid" ]] && continue
    case " $factory_ws " in *" $wid "*) continue ;; esac
    plbl="$(herdr pane list --workspace "$wid" 2>/dev/null \
      | jq -r '.result.panes[]?.label // empty' || true)"
    for rid in $roster_ids_f; do
      if [[ -n "$plbl" ]] && grep -Fxq "$rid" <<<"$plbl"; then
        factory_ws="$(printf '%s\n%s\n' "$factory_ws" "$wid" | grep -v '^$' | sort -u)"
        break
      fi
    done
  done < <(jq -r '.result.workspaces[] | "\(.workspace_id) \(.label)"' <<<"$ws_json")

  # Per-workspace health: how much of the roster is live?
  ids_json="$(printf '%s\n' "$roster_ids_f" | jq -R . | jq -sc .)"
  for fws in $factory_ws; do
    flabel="$(jq -r --arg w "$fws" '.result.workspaces[] | select(.workspace_id == $w) | .label' <<<"$ws_json")"
    live_roster_n="$(jq -r --arg w "$fws" --argjson ids "$ids_json" \
      '[.result.agents[] | select(.workspace_id == $w and (.name as $n | $ids | index($n)))] | length' <<<"$agents_json")"
    if [[ "$live_roster_n" == "0" ]]; then
      warn "factory workspace '$flabel' ($fws): team not live (0/$roster_count)" \
        "restart residue or torn-down team — factory-up rebuilds the tab when it cannot host the roster, or factory-down.sh '$flabel' to clean up"
      fs_issues=$((fs_issues + 1))
    elif [[ "$live_roster_n" -lt "$roster_count" ]]; then
      warn "factory workspace '$flabel' ($fws): team incomplete ($live_roster_n/$roster_count live)" \
        "run factory-up — free panes fill first, gaps split or rebuild the tab"
      fs_issues=$((fs_issues + 1))
    fi

    # Geometry lens: a role pane under ~8 rows starves the TUI's output, and
    # Herdr's state detection reads that output — a cramped pane looks just
    # like a wedged one (the 2048-core run read cramped-for-dead and spent
    # ~22 min on stand-ins). Also flags unlabeled panes in a fully-live team
    # tab: test-split scars (Herdr has no pane-close; a human closes them).
    probe_pane="$(jq -r --arg w "$fws" --argjson ids "$ids_json" \
      '[.result.agents[] | select(.workspace_id == $w and (.name as $n | $ids | index($n)))][0].pane_id // empty' <<<"$agents_json")"
    if [[ -n "$probe_pane" ]]; then
      lay_json="$(herdr pane layout --pane "$probe_pane" 2>/dev/null || true)"
      pane_lbl_f="$(herdr pane list --workspace "$fws" 2>/dev/null \
        | jq -r '.result.panes[]? | "\(.pane_id) \(.label // "")"' || true)"
      while read -r lpid lh; do
        [[ -z "$lpid" ]] && continue
        plbl="$(awk -v p="$lpid" '$1 == p {print substr($0, length($1) + 2)}' <<<"$pane_lbl_f" | head -1)"
        if [[ -n "$plbl" ]] && printf '%s\n' $roster_ids_f | grep -Fxq "$plbl"; then
          if (( lh < 8 )); then
            warn "factory workspace '$flabel' ($fws): role pane '$plbl' ($lpid) is cramped (${lh} rows)" \
              "under ~8 rows the TUI starves and state detection misreads it as wedged — reclaim rows (herdr pane resize --pane $lpid --direction up --amount N) or re-provision (factory-down.sh '$flabel' + factory-up.sh)"
            fs_issues=$((fs_issues + 1))
          fi
        elif [[ -z "$plbl" && "$live_roster_n" == "$roster_count" ]]; then
          warn "factory workspace '$flabel' ($fws): unlabeled pane $lpid in the team tab" \
            "likely a test-split scar — close it in the Herdr UI (Herdr has no pane-close CLI)"
          fs_issues=$((fs_issues + 1))
        fi
      done < <(jq -r '.result.layout.panes[]? | "\(.pane_id) \(.rect.height)"' <<<"$lay_json")
    fi
  done

  # Worktree remnants: herdr-managed worktree dirs without an open workspace.
  if [[ -d "$HOME/.herdr/worktrees" ]]; then
    open_wt="$(herdr worktree list 2>/dev/null \
      | jq -r '.result.worktrees[]? | select(.open_workspace_id != null) | .path' || true)"
    while read -r wt; do
      [[ -z "$wt" ]] && continue
      if [[ -z "$open_wt" ]] || ! grep -Fxq "$wt" <<<"$open_wt"; then
        warn "worktree remnant: $wt" \
          "no open workspace — herdr worktree remove it (or delete the dir once the branch is landed)"
        fs_issues=$((fs_issues + 1))
      fi
    done < <(find "$HOME/.herdr/worktrees" -mindepth 2 -maxdepth 2 -type d 2>/dev/null)
  fi

  if [[ $fs_issues -eq 0 ]]; then
    n_ws="$(printf '%s\n' $factory_ws | grep -c . || true)"
    pass "factory state: $n_ws factory workspace(s), no remnants"
  fi
fi

# ---- optional project scope: GitHub-mode visibility ---------------------------
# factory-doctor.sh <project-dir>: report the project's GitHub-mode state and,
# when it is on, a best-effort look at branch protection (the factory merges
# with --admin and parks when protection refuses — knowing early is kinder).
# The plugin action runs doctor without arguments, so this never changes the
# action surface. Detection is pure git parsing (lib/github.sh); the protection
# read needs gh + jq + timeout(1) and is skipped without them.
if [[ $# -gt 0 && -d "${1:-}" ]]; then
  # shellcheck source=lib/github.sh
  source "$ROOT/scripts/lib/github.sh"
  gh_line="$(hr::gh_mode "$1")"
  gh_mode="${gh_line%% *}"
  if [[ "$gh_mode" == "on" ]]; then
    gh_repo="${gh_line#* }"
    pass "github mode: on ($gh_repo)"
    if command -v gh >/dev/null 2>&1 && command -v jq >/dev/null 2>&1 \
       && gh auth status >/dev/null 2>&1 && command -v timeout >/dev/null 2>&1; then
      defbranch="$(timeout 15 gh api "repos/$gh_repo" --jq '.default_branch' 2>/dev/null || true)"
      prot=""
      if [[ -n "$defbranch" ]]; then
        prot="$(timeout 15 gh api "repos/$gh_repo/branches/$defbranch/protection" 2>/dev/null || true)"
      fi
      if [[ -n "$prot" ]]; then
        prot_note="$(jq -r --arg b "$defbranch" '
            ([ (.required_pull_request_reviews // empty | if . != null then "required reviews" else empty end) ]
             + [ (.required_status_checks // empty | .contexts // [])[] ]) as $items
          | if ($items | length) == 0
              then "branch protection: none visible on \($b)"
              else "branch protection on \($b): \($items | join(", "))" end' <<<"$prot" 2>/dev/null || true)"
        if [[ -n "$prot_note" ]]; then
          if [[ "$prot_note" == *"none visible"* ]]; then
            pass "$prot_note"
          else
            warn "$prot_note" "merges may be refused — the factory retries with --admin, then parks and notifies"
          fi
        fi
      else
        warn "branch protection: not readable" "no admin access (or no timeout(1)) — merges may need --admin or a human; the factory parks in that case"
      fi
    else
      pass "github mode: on ($gh_repo) — protection not checked (needs gh auth + jq + timeout(1))"
    fi
  else
    pass "github mode: $gh_line"
  fi

  # Orphaned in-flight work: tickets not done, but no live team for the
  # project's workspace — the restart-resilience gap (factory-resume.sh
  # reconstructs and re-dispatches). Needs python3 + jq + herdr to resolve
  # the label and the liveness; skipped silently when any is missing (doctor
  # stays forgiving — this warns, it never fails the run).
  if command -v python3 >/dev/null 2>&1 && command -v jq >/dev/null 2>&1 \
     && command -v herdr >/dev/null 2>&1 && herdr workspace list >/dev/null 2>&1; then
    rlabel="$(python3 "$ROOT/scripts/lib/factory-config.py" --project "$1" 2>/dev/null \
      | jq -r '.factory.workspace_label' 2>/dev/null || true)"
    inflight_n="$( { grep -h '^status:' "$1"/.factory/*/tickets/*.md 2>/dev/null || true; } \
      | awk '$2 != "done"' | wc -l | tr -d ' ')"
    if [[ "$inflight_n" -gt 0 && -n "$rlabel" ]]; then
      rws="$(herdr workspace list \
        | jq -r --arg wlabel "$rlabel" '.result.workspaces[] | select(.label == $wlabel) | .workspace_id' \
        | head -n 1)"
      orch_live=0
      if [[ -n "$rws" ]]; then
        orch_live="$(herdr agent list \
          | jq -r --arg ws "$rws" '[.result.agents[] | select(.workspace_id == $ws and .name == "orchestrator")] | length')"
      fi
      if [[ "$orch_live" == "0" ]]; then
        warn "in-flight work, no live team ($rlabel): $inflight_n ticket(s) not done" \
          "restart residue — scripts/factory-resume.sh $1 reconstructs and re-dispatches (or factory-up.sh to provision fresh)"
      elif command -v caffeinate >/dev/null 2>&1 \
        && ! "$ROOT/scripts/factory-awake.sh" "$1" status >/dev/null 2>&1; then
        warn "a task is in flight and nothing keeps the Mac awake" \
          "start it: scripts/factory-awake.sh $1 start"
      fi
    fi
  fi
fi

echo ""
if [[ $fails -gt 0 ]]; then
  echo "doctor: $fails problem(s) to fix (${warns} warning(s))"
  exit 1
fi
if [[ $warns -gt 0 ]]; then
  echo "doctor: ready (${warns} warning(s))"
else
  echo "doctor: ready"
fi
exit 0