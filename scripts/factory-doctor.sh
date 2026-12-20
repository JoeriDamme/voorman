#!/usr/bin/env bash
#
# factory-doctor.sh — one-stop setup check for Voorman.
#
# Verifies everything the factory needs and prints PASS/FAIL/WARN lines
# with a fix hint per problem. Run it before the first factory-up, or any
# time something feels off:
#
#   scripts/factory-doctor.sh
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
  roster_ids_f="$(sed -n 's/^id = "\([a-z0-9_-]\{1,32\}\)"$/\1/p' "$ROOT/factory.toml")"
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