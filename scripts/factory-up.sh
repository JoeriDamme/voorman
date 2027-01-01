#!/usr/bin/env bash
#
# factory-up.sh — provision the software factory team in Herdr.
#
# Creates (or reuses) a workspace for the target project, builds the team
# layout from factory.toml, starts one named agent per role, reports role
# metadata for the sidebar, and sends each new agent its role brief.
#
# Usage:
#   factory-up.sh [project-dir] [options]
#
# Options:
#   --dry-run     Print the resolved plan; change nothing (works offline).
#   --no-briefs   Start agents without sending their role brief.
#   --label L     Override the workspace label from factory.toml.
#   --with R,R    Also start these on-demand roles (start = "on-demand" in
#                 factory.toml), or "all". Agents that are live stay as they are.
#   --fresh       Replace every live agent by a new one in the same place, so
#                 it starts without the history of earlier tasks. Refused while
#                 an agent is working or blocked.
#   --no-listener Do not start the standing-presence listener (GitHub mode on).
#   -h, --help    Show this help.
#
# Idempotent: re-running reuses live agents by name. The full roster always
# gets a pane: missing roles fill free shell panes of the team tab; when the
# tab cannot accommodate them and nothing live would be lost, it is rebuilt
# (closed and recreated with the canonical layout); otherwise new panes are
# split in (hybrid layout — factory-down.sh + factory-up.sh for pristine).
#
# Compatible with bash 3.2 (macOS system bash).

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/herdr.sh
source "$ROOT/scripts/lib/herdr.sh"
# shellcheck source=lib/github.sh
source "$ROOT/scripts/lib/github.sh"

DRY_RUN=0
SEND_BRIEFS=1
LABEL_OVERRIDE=""
NO_LISTENER=0
WITH=""
FRESH=0
PROJECT=""

usage() { sed -n '2,31p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run)   DRY_RUN=1 ;;
    --no-briefs) SEND_BRIEFS=0 ;;
    --label)     LABEL_OVERRIDE="${2:?--label requires a value}"; shift ;;
    --with)      WITH="${2:?--with requires a value}"; shift ;;
    --fresh)     FRESH=1 ;;
    --no-listener) NO_LISTENER=1 ;;
    -h|--help)   usage; exit 0 ;;
    -*)          hr::die "unknown option: $1 (see --help)" ;;
    *)           PROJECT="$1" ;;
  esac
  shift
done

PROJECT="${PROJECT:-$PWD}"
[[ -d "$PROJECT" ]] || hr::die "not a directory: $PROJECT"

hr::require jq python3
[[ $DRY_RUN -eq 1 ]] || hr::require herdr

# Blueprint version for run provenance: this repo's commit at provisioning
# time (-dirty when the tree has uncommitted changes). Stamped into brief
# prompts so agents can carry it in report headers.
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

# ---------------------------------------------------------------- config ----
CONFIG_JSON="$(python3 "$ROOT/scripts/lib/factory-config.py" --project "$PROJECT" --with "$WITH")" \
  || hr::die "factory.toml validation failed (see messages above)"

FACTORY_NAME="$(jq -r '.factory.name' <<<"$CONFIG_JSON")"
LABEL="$(jq -r '.factory.workspace_label' <<<"$CONFIG_JSON")"
TAB_LABEL="$(jq -r '.factory.tab_label' <<<"$CONFIG_JSON")"
[[ -n "$LABEL_OVERRIDE" ]] && LABEL="$LABEL_OVERRIDE"

role_count="$(jq '.roles | length' <<<"$CONFIG_JSON")"
LAYOUT_MODE="$(jq -r '.layout.mode // "columns"' <<<"$CONFIG_JSON")"
column_count="$(jq '.layout.columns | length' <<<"$CONFIG_JSON")"
# The team tab hosts the first role of the layout (canonical: orchestrator);
# in tabs mode every other role gets a tab of its own, in column order.
TEAM_ROLE="$(jq -r '.layout.columns[0][0] // .roles[0].id' <<<"$CONFIG_JSON")"

START_EPOCH="$(date +%s)"

hr::info "$FACTORY_NAME — project: $PROJECT"
if [[ "$LAYOUT_MODE" == "tabs" ]]; then
  hr::info "workspace label: $LABEL | layout: tabs (team tab: $TEAM_ROLE, one tab per role) | roles: $role_count"
else
  hr::info "workspace label: $LABEL | tab: $TAB_LABEL | roles: $role_count | columns: $column_count"
fi
hr::info "factory blueprint version: $FACTORY_VERSION"
not_started="$(jq -r '(.on_demand - [.roles[].id]) | join(",")' <<<"$CONFIG_JSON")"
[[ -z "$not_started" ]] \
  || hr::info "on demand, not started now: $not_started (start with --with $not_started)"

# GitHub mode (README "GitHub mode"): resolved once here; the dispatch
# prompts (factory-task.sh, factory-kickoff.sh) re-resolve it for the foreman.
GH_MODE_LINE="$(hr::gh_mode "$PROJECT")"
GH_MODE="${GH_MODE_LINE%% *}"
hr::info "GitHub mode: $GH_MODE_LINE"
if [[ "$(hr::gh_wanted "$PROJECT")" == "on" && "$GH_MODE" == "off" ]]; then
  hr::warn "GitHub mode requested in .factory/github.toml but unavailable: ${GH_MODE_LINE#* } — running local-only"
fi

# ------------------------------------------------------------- roster (bash 3.2) --
roster_ids=()
while read -r id; do roster_ids+=("$id"); done < <(jq -r '.roles[].id' <<<"$CONFIG_JSON")

roster_idx() { # $1 = role id -> prints roster index
  local target="$1" i
  for i in "${!roster_ids[@]}"; do
    if [[ "${roster_ids[$i]}" == "$target" ]]; then printf '%s' "$i"; return 0; fi
  done
  return 1
}

# ------------------------------------------------------------- dry run -----
if [[ $DRY_RUN -eq 1 ]]; then
  hr::info ""
  hr::info "GitHub mode: $GH_MODE_LINE"
  hr::info ""
  if [[ "$LAYOUT_MODE" == "tabs" ]]; then
    hr::info "Layout plan (tabs): team tab '$TAB_LABEL' hosts $TEAM_ROLE; one tab per role:"
    while read -r rid; do
      if [[ "$rid" == "$TEAM_ROLE" ]]; then
        hr::info "  tab '$TAB_LABEL': $rid"
      else
        hr::info "  tab '$rid': $rid"
      fi
    done < <(jq -r '.layout.columns[][]' <<<"$CONFIG_JSON")
  else
    hr::info "Layout plan (root pane = first role of first column):"
    for ((c = 0; c < column_count; c++)); do
      col="$(jq -c ".layout.columns[$c]" <<<"$CONFIG_JSON")"
      ratio="$(jq -r ".layout.column_ratios[$c] // empty" <<<"$CONFIG_JSON")"
      hr::info "  column $c${ratio:+ (right-split ratio $ratio)}: $(jq -r 'join(" -> ")' <<<"$col")"
    done
  fi
  hr::info ""
  hr::info "Roles:"
  while read -r id kind stage brief; do
    hr::info "  $id  kind=$kind  stage=$stage  brief=$brief"
  done < <(jq -r '.roles[] | [.id, .kind, .stage, .brief] | @tsv' <<<"$CONFIG_JSON")
  hr::info ""
  hr::info "Dry run: nothing was created. Re-run without --dry-run to provision."
  exit 0
fi

# ------------------------------------------------------------ preflight ----
if ! hr::server_ready; then
  hr::die "no reachable Herdr server. Start one first: run 'herdr' in any terminal
(or 'herdr server' for a headless server), then re-run factory-up."
fi

# ---- name-collision guard ----------------------------------------------------
# Herdr agent names are unique per SERVER, not per workspace: two factories
# cannot share role names, and a name-only lookup can resolve to another
# project's team — how one factory's work once leaked into another's panes
# (snipv2's resume signal landing in tetris's orchestrator). Before touching
# the layout, refuse loudly when a roster name is already live somewhere else.
agents_json="$(herdr agent list)"
ws_json="$(herdr workspace list)"
target_ws="$(hr::workspace_find "$LABEL")"
collision_lines=""
for rid in "${roster_ids[@]}"; do
  while read -r cws; do
    [[ -z "$cws" || "$cws" == "$target_ws" ]] && continue
    clabel="$(jq -r --arg w "$cws" \
      '.result.workspaces[] | select(.workspace_id == $w) | .label // $w' <<<"$ws_json")"
    collision_lines="${collision_lines}    '$rid' is live in workspace '$clabel' ($cws)
"
  done < <(jq -r --arg name "$rid" \
    '.result.agents[] | select(.name == $name) | .workspace_id' <<<"$agents_json")
done
if [[ -n "$collision_lines" ]]; then
  hr::die "agent name collision — another factory is live on this server:
$collision_lines
Herdr agent names are unique per server, so two factories cannot run at once.
Tear the other one down first (scripts/factory-down.sh <its-label> --yes),
then re-run factory-up."
fi

# Skill checklist (non-blocking). The foreman needs the herdr skill; all roles
# reference Matt Pocock skills that must be installed in the target project.
hr::info ""
hr::info "Skill checklist:"
if herdr --skill >/dev/null 2>&1; then
  hr::info "  [ok] herdr skill is bundled with the binary (herdr --skill)"
else
  hr::warn "could not read the bundled herdr skill (herdr --skill failed)"
fi
hr::info "  [ ] skills available to the agents — global (~/.agents/skills/, via"
hr::info "      'npx skills add <repo> -g') or per project ('npx skills add <repo>'):"
hr::info "        - mattpocock/skills  (engineering/productivity skills used by the roles)"
hr::info "        - herdrdev/herdr --skill herdr  (Herdr control, required by the foreman)"
required_skills="$(jq -r '[.roles[].skills[]] | unique | join(", ")' <<<"$CONFIG_JSON")"
hr::info "      skills referenced by the roster: $required_skills"
hr::info "  [ ] overnight/unattended runs: keep the lid open. The Mac is kept awake"
hr::info "      while the team works on a task (factory-awake.sh), but a closed lid"
hr::info "      always sleeps, and then all work stops."

# Canonical layout on a root pane: columns split right (optional ratios),
# roles within a column stack downward. Fills role_pane[] for every roster
# role. Used for fresh workspaces and for rebuilding a degraded team tab.
place_canonical_layout() { # $1 = root pane
  local container=() c prev pane idx row rid ratio row_ratios
  container[0]="$1"
  for ((c = 1; c < column_count; c++)); do
    ratio="$(jq -r ".layout.column_ratios[$((c - 1))] // empty" <<<"$CONFIG_JSON")"
    container[$c]="$(hr::pane_split "${container[$((c - 1))]}" right "$ratio")"
  done
  for ((c = 0; c < column_count; c++)); do
    # A downward split with ratio r gives the previous pane r of its space
    # and the new pane the remainder (verified: pane resize reports the
    # split's ratio as the previous pane's share). A plain 0.5 halves the
    # stack: the last role ends up with 1/8 of the column, and one mid-run
    # test split can grind it to a couple of rows — where the TUI (and
    # Herdr's output-based state detection) reads as wedged. Derive each
    # ratio from [layout.row_weights] so final heights are proportional to
    # the weights:
    #   r_k = w_{k-1} / sum(w_{k-1}..w_n)   (suffix-sum denominator)
    row_ratios="$(jq -c --argjson c "$c" '
      . as $cfg
      | ($cfg.layout.columns[$c] | map($cfg.layout.row_weights[.] // 1)) as $w
      | ($w | length) as $n
      | [range(1; $n) as $k | $w[$k-1] / ($w[($k-1):] | add)]
      ' <<<"$CONFIG_JSON")"
    prev=""
    row=0
    while read -r rid; do
      if [[ $row -eq 0 ]]; then
        pane="${container[$c]}"
      else
        ratio="$(jq -r ".[$((row - 1))]" <<<"$row_ratios")"
        pane="$(hr::pane_split "$prev" down "$ratio")"
      fi
      idx="$(roster_idx "$rid")"
      role_pane[$idx]="$pane"
      prev="$pane"
      row=$((row + 1))
    done < <(jq -r ".layout.columns[$c][]" <<<"$CONFIG_JSON")
  done
}

# Create a tab; print "<tab_id> <root_pane_id>".
tab_create_with_root() { # $1 = workspace, $2 = label
  local out
  out="$(herdr tab create --workspace "$1" --cwd "$PROJECT" --label "$2" --no-focus)" \
    || hr::die "tab create failed for label '$2':
$out"
  printf '%s %s\n' \
    "$(jq -r '.result.tab.tab_id' <<<"$out")" \
    "$(jq -r '.result.root_pane.pane_id // empty' <<<"$out")"
}

# First agent-free pane of a tab (empty when the tab hosts none).
tab_free_pane() { # $1 = workspace, $2 = tab_id
  herdr pane list --workspace "$1" \
    | jq -r --arg t "$2" \
      '.result.panes[] | select(.tab_id == $t) | select((.agent // null) == null) | .pane_id' \
    | head -n 1
}

# Tabs layout: the team tab hosts TEAM_ROLE alone — the pane the human
# watches — and every other role gets a tab labeled with its role id, so the
# tab bar becomes the roster overview. Agents are addressable by name/pane
# regardless of which tab hosts them, so delegation is unaffected. Fills
# role_pane[] for the missing roles; creates tabs as needed; never closes
# anything. $2 = root pane on a fresh workspace ("" on reuse, where the team
# tab may already exist).
place_tabs_layout() { # $1 = workspace_id, $2 = root pane (fresh) or ""
  local ws="$1" root="${2:-}" rid idx tab_lbl tab_id pane pair
  local tabs_json
  tabs_json="$(herdr tab list --workspace "$ws")"
  while read -r rid; do
    idx="$(roster_idx "$rid")"
    [[ -n "${role_pane[$idx]}" ]] && continue
    tab_lbl="$rid"
    [[ "$rid" == "$TEAM_ROLE" ]] && tab_lbl="$TAB_LABEL"
    tab_id="$(jq -r --arg t "$tab_lbl" \
      '.result.tabs[] | select(.label == $t) | .tab_id' <<<"$tabs_json" | head -n 1)"
    if [[ -n "$tab_id" ]]; then
      pane="$(tab_free_pane "$ws" "$tab_id")"
      if [[ -z "$pane" ]]; then
        # The tab exists but hosts no free shell: split one in rather than
        # close whatever sits there.
        pane="$(herdr pane list --workspace "$ws" \
          | jq -r --arg t "$tab_id" \
            '.result.panes[] | select(.tab_id == $t) | .pane_id' \
          | tail -n 1)"
        pane="$(hr::pane_split "$pane" down)"
      fi
    elif [[ -n "$root" && "$rid" == "$TEAM_ROLE" ]]; then
      # Fresh workspace: the root pane is in the team tab (its rename is
      # best-effort, so the label lookup above may have missed it).
      pane="$root"
    else
      pair="$(tab_create_with_root "$ws" "$tab_lbl")"
      pane="${pair##* }"
      [[ -n "$pane" ]] || hr::die "tab '$tab_lbl' returned no root pane"
    fi
    role_pane[$idx]="$pane"
  done < <(jq -r '.layout.columns[][]' <<<"$CONFIG_JSON")
}

# ------------------------------------------------------------- workspace ---
workspace_id="$(hr::workspace_find "$LABEL")"
new_workspace=0
root_pane=""
tab_id=""
tab_is_factory=0
if [[ -n "$workspace_id" ]]; then
  hr::info ""
  hr::info "Reusing workspace '$LABEL' ($workspace_id)"
  tabs_json="$(herdr tab list --workspace "$workspace_id")"
  tab_id="$(jq -r --arg tlabel "$TAB_LABEL" \
    '.result.tabs[] | select(.label == $tlabel) | .tab_id' <<<"$tabs_json" | head -n 1)"
  if [[ -n "$tab_id" ]]; then
    tab_is_factory=1
  else
    # Fallback: the workspace's first tab — may be the user's own. Placement
    # is conservative here (fill + split only, never rebuild).
    tab_id="$(jq -r '.result.tabs[0].tab_id // empty' <<<"$tabs_json")"
  fi
else
  new_workspace=1
  created="$(herdr workspace create --cwd "$PROJECT" --label "$LABEL" --no-focus)" \
    || hr::die "workspace create failed:
$created"
  workspace_id="$(jq -r '.result.workspace.workspace_id' <<<"$created")"
  tab_id="$(jq -r '.result.tab.tab_id' <<<"$created")"
  root_pane="$(jq -r '.result.root_pane.pane_id' <<<"$created")"
  herdr tab rename "$tab_id" "$TAB_LABEL" >/dev/null 2>&1 || true
  hr::info "Created workspace '$LABEL' ($workspace_id), tab '$TAB_LABEL' ($tab_id), root pane $root_pane"
fi

# ------------------------------------------------------- pass 1: reuse -----
# Reuse is workspace-scoped on purpose: a bare name lookup can resolve to
# another factory's team (Herdr names are per-server). Agents live in other
# workspaces were already refused by the collision guard.
role_pane=()
role_live=()
for ((i = 0; i < ${#roster_ids[@]}; i++)); do
  role_pane[$i]=""
  role_live[$i]=0
  pane="$(hr::agent_pane_in "$workspace_id" "${roster_ids[$i]}")"
  if [[ -n "$pane" ]]; then
    role_pane[$i]="$pane"
    role_live[$i]=1
  fi
done

# --fresh: an agent has no "start over" that works for every kind, so its pane
# is replaced. Split first and close after: a tab never becomes empty, and the
# new agent sits where the old one was.
if [[ $FRESH -eq 1 ]]; then
  # On-demand agents that are live but were not asked for are closed too: they
  # carry the same history, and come back fresh with --with.
  extra_panes=()
  busy=""
  while IFS=$'\t' read -r name pane status; do
    [[ -n "$name" ]] || continue
    case "$status" in working|blocked) busy="$busy $name($status)" ;; esac
    roster_idx "$name" >/dev/null || extra_panes+=("$name=$pane")
  done < <(jq -r --arg ws "$workspace_id" --argjson cfg "$CONFIG_JSON" '
    ([$cfg.roles[].id] + $cfg.on_demand) as $ids
    | .result.agents[] | select(.workspace_id == $ws)
    | select(.name as $n | $ids | index($n))
    | [.name, .pane_id, .agent_status] | @tsv' <<<"$(herdr agent list)")
  [[ -z "$busy" ]] || hr::die "--fresh refused, agents are not finished:$busy
Wait until they are done, or tear the team down with factory-down.sh."
  for extra in ${extra_panes[@]+"${extra_panes[@]}"}; do
    herdr pane close "${extra#*=}" >/dev/null 2>&1 \
      || hr::die "--fresh: could not close ${extra%%=*} (pane ${extra#*=})"
  done
  for ((i = 0; i < ${#roster_ids[@]}; i++)); do
    [[ "${role_live[$i]}" == "1" ]] || continue
    old_pane="${role_pane[$i]}"
    role_pane[$i]="$(hr::pane_split "$old_pane" down)"
    herdr pane close "$old_pane" >/dev/null 2>&1 \
      || hr::die "--fresh: could not close ${roster_ids[$i]} (pane $old_pane)"
    role_live[$i]=0
    # The name is free only when Herdr has noticed that the agent is gone.
    for attempt in 1 2 3 4 5 6 7 8 9 10; do
      [[ -n "$(hr::agent_pane_in "$workspace_id" "${roster_ids[$i]}")" ]] || break
      sleep 1
    done
  done
  hr::info "Fresh start: every live agent is replaced."
fi

missing=()
for ((i = 0; i < ${#roster_ids[@]}; i++)); do
  [[ -z "${role_pane[$i]}" ]] && missing+=("${roster_ids[$i]}")
done

hr::info ""
if [[ ${#missing[@]} -gt 0 ]]; then
  hr::info "Missing agents: ${missing[*]}"
else
  [[ $FRESH -eq 1 ]] || hr::info "All roles already live — nothing to start."
fi

# ------------------------------------------------- pass 2: place & start ---
rebuilt=0
splits=0

if [[ $new_workspace -eq 1 ]]; then
  if [[ "$LAYOUT_MODE" == "tabs" ]]; then
    place_tabs_layout "$workspace_id" "$root_pane"
  else
    place_canonical_layout "$root_pane"
  fi
elif [[ "$LAYOUT_MODE" == "tabs" ]]; then
  # Reused workspace, tabs layout: every missing role gets its own tab
  # (created when absent). Nothing is ever closed — role tabs are dedicated.
  place_tabs_layout "$workspace_id" ""
else
  # Reused workspace: the full roster always gets a pane. Free shell panes of
  # the team tab are filled first (roster order); a gap is closed by rebuilding
  # the team tab — only when nothing live would be lost and the tab is
  # provably the factory's — or by splitting new panes in (hybrid layout).
  if [[ ${#missing[@]} -gt 0 ]]; then
    free=()
    while read -r p; do [[ -n "$p" ]] && free+=("$p"); done \
      < <(hr::free_panes "$workspace_id" "$TAB_LABEL")
    tab_panes_json="$(herdr pane list --workspace "$workspace_id")"
    tab_pane_ids="$(jq -r --arg t "$tab_id" '.result.panes[] | select(.tab_id == $t) | .pane_id' <<<"$tab_panes_json")"

    if [[ ${#missing[@]} -gt ${#free[@]} ]]; then
      # --- gap exists: rebuild when safe, else split-to-fill ---
      rebuild=1
      # (a) no roster agent is live anywhere (pass 1 would have reused it)
      for ((i = 0; i < ${#roster_ids[@]}; i++)); do
        [[ "${role_live[$i]}" == "1" ]] && rebuild=0
      done
      # (b) the tab is the factory's: label match (tab_is_factory) or a pane
      #     carrying a roster label (factory-up renames panes to role ids)
      while read -r lbl; do
        [[ -z "$lbl" ]] && continue
        for rid in "${roster_ids[@]}"; do
          [[ "$lbl" == "$rid" ]] && tab_is_factory=1
        done
      done < <(jq -r --arg t "$tab_id" '.result.panes[] | select(.tab_id == $t) | .label // empty' <<<"$tab_panes_json")
      [[ $tab_is_factory -eq 0 ]] && rebuild=0
      # (c) no live non-roster agent inside the tab — rebuilding closes it
      live_agents_json="$(herdr agent list)"
      while read -r aname apane; do
        [[ -z "$aname" || -z "$apane" ]] && continue
        in_tab=0
        for tp in $tab_pane_ids; do [[ "$apane" == "$tp" ]] && in_tab=1; done
        [[ $in_tab -eq 0 ]] && continue
        is_roster=0
        for rid in "${roster_ids[@]}"; do [[ "$aname" == "$rid" ]] && is_roster=1; done
        if [[ $is_roster -eq 0 ]]; then
          rebuild=0
          hr::warn "live non-roster agent '$aname' sits in the team tab — rebuild refused (it would be closed)"
        fi
      done < <(jq -r '.result.agents[] | "\(.name) \(.pane_id)"' <<<"$live_agents_json")

      if [[ $rebuild -eq 1 ]]; then
        hr::info "team tab '$tab_id' cannot host the roster and nothing live is inside — rebuilding with the canonical layout"
        herdr tab close "$tab_id" >/dev/null 2>&1 \
          || hr::die "tab close failed for '$tab_id' — inspect: herdr tab list --workspace $workspace_id"
        new_tab_json="$(herdr tab create --workspace "$workspace_id" --cwd "$PROJECT" --label "$TAB_LABEL" --no-focus)" \
          || hr::die "tab create failed — inspect: herdr tab list --workspace $workspace_id"
        tab_id="$(jq -r '.result.tab.tab_id' <<<"$new_tab_json")"
        root_pane="$(jq -r '.result.root_pane.pane_id' <<<"$new_tab_json")"
        [[ -n "$tab_id" && -n "$root_pane" ]] || hr::die "unexpected tab create shape: $new_tab_json"
        for ((i = 0; i < ${#roster_ids[@]}; i++)); do role_pane[$i]=""; done
        place_canonical_layout "$root_pane"
        rebuilt=1
      elif [[ $tab_is_factory -eq 0 ]]; then
        hr::info "team tab is not provably the factory's (no '$TAB_LABEL' label, no roster-labeled pane) — split-to-fill instead of rebuilding"
      fi
    fi

    if [[ $rebuilt -eq 0 ]]; then
      # Fill free shell panes of the team tab, in roster order.
      free_idx=0
      for rid in "${missing[@]}"; do
        if [[ $free_idx -lt ${#free[@]} ]]; then
          role_pane["$(roster_idx "$rid")"]="${free[$free_idx]}"
          free_idx=$((free_idx + 1))
        else
          break
        fi
      done
      # Split-to-fill: every remaining role gets a fresh pane, chained
      # downward from the last placed pane (or the tab's first). Nothing
      # existing is closed; the layout may deviate from the canonical columns.
      prev=""
      if [[ $free_idx -gt 0 ]]; then
        prev="${free[$((free_idx - 1))]}"
      else
        prev="$(head -n 1 <<<"$tab_pane_ids")"
      fi
      for ((m = free_idx; m < ${#missing[@]}; m++)); do
        pane="$(hr::pane_split "$prev" down)"
        role_pane["$(roster_idx "${missing[$m]}")"]="$pane"
        prev="$pane"
        splits=$((splits + 1))
      done
      if [[ $splits -gt 0 ]]; then
        hr::info "split $splits new pane(s) to place the full roster (hybrid layout — factory-down.sh + factory-up.sh for the canonical one)"
      fi
    fi
  fi
fi

# Start, label, annotate, brief.
#
# Agent starts run in PARALLEL — one background job per missing role. The
# roster used to come up strictly one agent at a time: eight sequential
# `agent start` calls (each blocking on Herdr's readiness detection, up to a
# 60s timeout) plus eight sequential brief submissions made factory-start feel
# endless. Each job writes its outcome to its own log; results are reported in
# roster order once all jobs finish.
workdir="$(mktemp -d)"
trap 'rm -rf "$workdir"' EXIT

started=0
reused=0
skipped=0

# Label + annotate every placed pane (fast metadata calls; kept sequential).
for ((i = 0; i < ${#roster_ids[@]}; i++)); do
  pane="${role_pane[$i]}"
  [[ -n "$pane" ]] || continue
  hr::pane_rename "$pane" "${roster_ids[$i]}"
  stage="$(jq -r --arg id "${roster_ids[$i]}" \
    '.roles[] | select(.id == $id) | .stage' <<<"$CONFIG_JSON")"
  hr::report_tokens "$pane" "${roster_ids[$i]}" "$stage"
done

pids=()
job_roles=()
for ((i = 0; i < ${#roster_ids[@]}; i++)); do
  id="${roster_ids[$i]}"
  pane="${role_pane[$i]}"
  [[ -n "$pane" ]] || { skipped=$((skipped + 1)); continue; }

  if [[ "${role_live[$i]}" == "1" ]]; then
    reused=$((reused + 1))
    hr::info "  $id: reused (pane $pane, status $(hr::agent_status_in "$workspace_id" "$id"))"
    continue
  fi

  kind="$(jq -r --arg id "$id" '.roles[] | select(.id == $id) | .kind' <<<"$CONFIG_JSON")"
  brief="$(jq -r --arg id "$id" '.roles[] | select(.id == $id) | .brief' <<<"$CONFIG_JSON")"
  title="$(jq -r --arg id "$id" '.roles[] | select(.id == $id) | .title' <<<"$CONFIG_JSON")"

  extra=()
  while read -r a; do [[ -n "$a" ]] && extra+=("$a"); done \
    < <(jq -r --arg id "$id" '.roles[] | select(.id == $id) | .args[]' <<<"$CONFIG_JSON")

  brief_file="$workdir/brief-$id.md"
  if [[ $SEND_BRIEFS -eq 1 ]]; then
    {
      printf 'You are %s (%s) on the Herdr software factory team, working in %s.\n' \
        "$id" "$title" "$PROJECT"
      printf 'This factory serves exactly one project: %s — its repo and its\n' "$PROJECT"
      printf '.factory/ graph are your whole world. A signal about any other\n'
      printf 'repository is misrouted: report it, never act on it.\n'
      printf 'Factory repo: %s — role briefs live in roles/ there.\n' "$ROOT"
      printf 'Factory blueprint version: %s — carry it in your report headers.\n' \
        "$FACTORY_VERSION"
      printf 'Adopt the following role brief. When you have read it, reply with a\n'
      printf 'single line confirming you are ready.\n\n'
      printf -- '--- BEGIN ROLE BRIEF ---\n'
      cat "$brief"
      printf -- '\n--- END ROLE BRIEF ---\n'
    } > "$brief_file"
  fi

  log="$workdir/start-$id.log"
  (
    t0="$(date +%s)"
    ok=0
    if [[ ${#extra[@]} -gt 0 ]]; then
      hr::agent_start "$id" "$kind" "$pane" "${extra[@]}" && ok=1
    else
      hr::agent_start "$id" "$kind" "$pane" && ok=1
    fi
    if [[ $ok -ne 1 ]]; then
      printf 'failed\n'
      exit 0
    fi
    if [[ $SEND_BRIEFS -eq 1 ]]; then
      if hr::agent_prompt_file "$id" "$brief_file"; then
        printf 'started %ss, brief sent\n' "$(( $(date +%s) - t0 ))"
      else
        printf 'started %ss, brief FAILED\n' "$(( $(date +%s) - t0 ))"
      fi
    else
      printf 'started %ss (brief skipped)\n' "$(( $(date +%s) - t0 ))"
    fi
    exit 0
  ) >"$log" 2>&1 &
  pids+=("$!")
  job_roles+=("$i")
done

# Collect — report in roster order.
for ((j = 0; j < ${#pids[@]}; j++)); do
  wait "${pids[$j]}" || true
  i="${job_roles[$j]}"
  id="${roster_ids[$i]}"
  res="$(head -n1 "$workdir/start-$id.log" 2>/dev/null || printf 'failed')"
  case "$res" in
    started*)
      started=$((started + 1))
      hr::info "  $id: $res (pane ${role_pane[$i]})"
      ;;
    *)
      skipped=$((skipped + 1))
      hr::warn "  $id: could not start in ${role_pane[$i]} — skipped"
      tail -n +2 "$workdir/start-$id.log" 2>/dev/null | sed 's/^/    /' || true
      ;;
  esac
done

# ------------------------------------------------------------- summary -----
hr::info ""
hr::info "Factory up: $started started, $reused reused, $skipped skipped ($(($(date +%s) - START_EPOCH))s)."
notify_body="$started started, $reused reused"
if [[ $rebuilt -eq 1 ]]; then
  hr::info "Team tab rebuilt — canonical layout restored."
  notify_body="$notify_body, tab rebuilt"
fi
if [[ $splits -gt 0 ]]; then
  notify_body="$notify_body, $splits pane(s) split to fill"
fi
if [[ "$GH_MODE" == "on" ]]; then
  notify_body="$notify_body, github on"
fi
hr::notify "Factory ready: $LABEL" "$notify_body" done

# ---- standing presence (G3b listener) ---------------------------------------
# GitHub mode on: launch the resident watcher so the team reacts to human input
# even between rounds / while idle. Idempotent — factory-listen.sh --launch
# skips when it is already running. --no-listener opts out.
if [[ "$GH_MODE" == "on" && $NO_LISTENER -eq 0 ]]; then
  "$ROOT/scripts/factory-listen.sh" "$PROJECT" --launch --label "$LABEL" \
    || hr::warn "the listener could not be started — see factory-listen.sh --help"
fi

hr::info ""
hr::info "Next steps:"
hr::info "  - Watch the team in the Herdr sidebar (workspace '$LABEL')."
hr::info "  - Focus the foreman:  herdr agent attach orchestrator"
hr::info "  - Give it work:       scripts/factory-task.sh $PROJECT \"<task>\"  (or: herdr agent prompt orchestrator \"<task>\")"
hr::info "  - Status overview:    scripts/factory-status.sh"
if [[ "$GH_MODE" != "on" && ! -f "$PROJECT/.factory/github.toml" ]]; then
  hr::info ""
  hr::info "GitHub mode is off. To let the team work issues and PRs on GitHub,"
  hr::info "write 'mode = on' to $PROJECT/.factory/github.toml (needs a GitHub"
  hr::info "origin remote + an authenticated gh CLI — see README 'GitHub mode')."
fi
