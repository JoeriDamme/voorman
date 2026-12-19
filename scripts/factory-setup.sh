#!/usr/bin/env bash
#
# factory-setup.sh — one-time, automatic prerequisite fix for Voorman.
#
# Installs the one thing that is safely automatable at user level (the agent
# skills, via the skills CLI) and prints targeted, platform-aware fix hints
# for what it must not do alone (OS packages, the agent CLI — root and
# distro territory). Idempotent: re-running installs only what is missing
# and is a fast no-op when everything is in place.
#
#   scripts/factory-setup.sh
#   herdr plugin action invoke voorman.team.factory-setup
#
# Dependency-free like factory-doctor (it must work while things are still
# missing): it sources only pure-bash data (scripts/lib/agent-kinds.sh),
# never the herdr-dependent shared lib. Node is only required on the
# install path: a machine whose skills are already present never needs
# node for Voorman. Exit 0 when the factory's needs are met, 1 with
# concrete hints otherwise. Compatible with bash 3.2 (macOS system bash).

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/agent-kinds.sh
source "$ROOT/scripts/lib/agent-kinds.sh"

REQUIRED_SKILLS="to-tickets code-review tdd herdr"
NODE_MIN="22.20"   # the skills CLI's floor (its README: Node.js >= 22.20)

problems=0

ok()   { printf '  ok    %s\n' "$1"; }
bad()  { printf '  FAIL  %s\n' "$1"; problems=$((problems + 1)); }
hint() { printf '        %s\n' "$1"; }

# Platform-aware hints: brew on macOS, apt on Debian/Ubuntu, generic else.
if command -v brew >/dev/null 2>&1; then
  pm="brew"
elif command -v apt-get >/dev/null 2>&1; then
  pm="apt"
else
  pm="generic"
fi

# The blueprint's agent kind decides where skills live and how they get
# installed: most kinds read the universal directory (plain `-g`); claude
# and hermes read their own (npx skills add -a <id>).
kind="$(voorman_default_kind "$ROOT/factory.toml")"
skills_dir="$(voorman_skills_dir "$kind")"
skills_agent="$(voorman_skills_agent "$kind")"

# Install both skill sources globally. $1 (optional): skills-CLI agent id
# for kinds that do not read the universal directory.
install_skills() {
  local flag=""
  [[ -n "${1:-}" ]] && flag="-a $1"
  # $flag is a fixed, known token pair ("-a <id>") — word splitting is the
  # point, and the ids contain no spaces or globs.
  # shellcheck disable=SC2086
  npx --yes skills add mattpocock/skills -g $flag -y &&
  # shellcheck disable=SC2086
  npx --yes skills add herdrdev/herdr --skill herdr -g $flag -y
}

echo "voorman setup"

# ---- skills: the one gap setup fixes itself ---------------------------------
missing=""
for s in $REQUIRED_SKILLS; do
  [[ -d "$skills_dir/$s" ]] || missing="$missing $s"
done

if [[ -z "$missing" ]]; then
  ok "skills present in $skills_dir (kind: $kind)"
else
  printf '  skills missing:%s (kind: %s) — installing into %s\n' \
    "$missing" "$kind" "$skills_dir"
  # The install path needs npx + node; nothing else in Voorman does.
  if ! command -v npx >/dev/null 2>&1; then
    bad "npx — not on PATH (it ships with Node.js)"
    case "$pm" in
      brew) hint "fix: brew install node" ;;
      apt)  hint "fix: curl -fsSL https://deb.nodesource.com/setup_22.x | bash -"
            hint "     apt-get install -y nodejs   (the distro default is too old)" ;;
      *)    hint "fix: install Node.js >= $NODE_MIN from https://nodejs.org" ;;
    esac
  else
    node_ver="$(node --version 2>/dev/null || echo none)"
    ver="${node_ver#v}"                       # e.g. 22.20.0
    if [[ "$ver" != *.* ]]; then
      major="$ver"; minor=0
    else
      major="${ver%%.*}"                      # 22
      rest="${ver#*.}"                        # 20.0
      minor="${rest%%.*}"                     # 20
    fi
    node_ok=0
    if [[ "$major" =~ ^[0-9]+$ && "$minor" =~ ^[0-9]+$ ]]; then
      if [[ "$major" -gt "${NODE_MIN%%.*}" ]] \
         || [[ "$major" -eq "${NODE_MIN%%.*}" && "$minor" -ge "${NODE_MIN#*.}" ]]; then
        node_ok=1
      fi
    fi
    if [[ $node_ok -ne 1 ]]; then
      bad "node $node_ver — the skills CLI needs >= $NODE_MIN"
      case "$pm" in
        brew) hint "fix: brew install node" ;;
        apt)  hint "fix: curl -fsSL https://deb.nodesource.com/setup_22.x | bash -"
              hint "     apt-get install -y nodejs" ;;
        *)    hint "fix: install Node.js >= $NODE_MIN from https://nodejs.org" ;;
      esac
    else
      # -y: the skills CLI's own confirmations; --yes on npx: its
      # "Ok to proceed?" prompt. Both would hang a non-interactive run.
      hint_cmd="npx skills add mattpocock/skills -g"
      [[ -n "$skills_agent" ]] && hint_cmd="$hint_cmd -a $skills_agent"
      if install_skills "$skills_agent"; then
        missing=""
        for s in $REQUIRED_SKILLS; do
          [[ -d "$skills_dir/$s" ]] || missing="$missing $s"
        done
        if [[ -z "$missing" ]]; then
          ok "skills installed and verified in $skills_dir"
        else
          bad "skills still missing after install:$missing"
          hint "fix: run it manually and read the output:"
          hint "     $hint_cmd -y"
        fi
      else
        bad "skills install failed (npx skills add exited non-zero)"
        hint "fix: run it manually and read the output:"
        hint "     $hint_cmd -y"
      fi
    fi
  fi
fi

# ---- jq / python3 / agent CLI: gaps setup cannot fix, hints only -------------
if command -v jq >/dev/null 2>&1; then
  ok "jq"
else
  bad "jq — not on PATH"
  case "$pm" in
    brew) hint "fix: brew install jq" ;;
    apt)  hint "fix: apt-get install -y jq" ;;
    *)    hint "fix: install jq (https://jqlang.github.io/jq/)" ;;
  esac
fi

if command -v python3 >/dev/null 2>&1; then
  if python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' 2>/dev/null; then
    ok "python3 (>= 3.11)"
  else
    bad "python3 — need >= 3.11 (tomllib, for blueprint parsing)"
    case "$pm" in
      brew) hint "fix: brew install python" ;;
      apt)  hint "fix: apt-get install -y python3   (bookworm and newer ship 3.11)" ;;
      *)    hint "fix: install Python >= 3.11 from https://python.org" ;;
    esac
  fi
else
  bad "python3 — not on PATH"
  case "$pm" in
    brew) hint "fix: brew install python" ;;
    apt)  hint "fix: apt-get install -y python3" ;;
    *)    hint "fix: install Python >= 3.11 from https://python.org" ;;
  esac
fi

# (kind was resolved with the skills, above — one resolver, one truth.)
if command -v "$kind" >/dev/null 2>&1; then
  ok "agent CLI: $kind"
else
  bad "agent CLI: $kind — not on PATH"
  hint "fix: the harness layer is yours to install — see the agent's official"
  hint "     docs; or set defaults.agent_kind in factory.toml to an installed agent"
fi

echo ""
if [[ $problems -gt 0 ]]; then
  echo "setup: $problems problem(s) — fix the lines above, then re-run factory-setup"
  exit 1
fi
echo "setup: ready"
exit 0