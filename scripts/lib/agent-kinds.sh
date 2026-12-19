#!/usr/bin/env bash
# scripts/lib/agent-kinds.sh — agent-kind data for the Voorman scripts.
# Source this file; do not execute it.
#
# Pure bash by design: factory-doctor.sh and factory-setup.sh must work
# while things are still missing, so they source this data file but not
# the herdr/jq-dependent shared lib.
#
# The skills CLI installs into per-agent directories. Most harnesses read
# the universal ~/.agents/skills/ directory (opencode, codex, cursor,
# gemini, copilot, cline, amp, …); a few read their own global directory
# (claude → ~/.claude/skills/, hermes → ~/.hermes/skills/). The maps below
# cover the kinds factory.toml documents; kinds the skills CLI's matrix
# does not know fall back to the universal directory (best effort — the
# README's harness-support section says so).

# The blueprint's default agent kind (defaults.agent_kind in factory.toml).
# Crude sed on purpose: the TOML parser may be the thing that is missing.
# Usage: voorman_default_kind <factory.toml>   (fallback: opencode)
voorman_default_kind() {
  local k=""
  if [[ -f "${1:-}" ]]; then
    k="$(sed -n 's/^agent_kind *= *"\(.*\)"/\1/p' "$1" | head -1)"
  fi
  printf '%s' "${k:-opencode}"
}

# The skills-CLI agent id for `npx skills add -a <id>` when the kind does
# NOT read the universal directory; empty otherwise (plain `-g` suffices).
voorman_skills_agent() {
  case "$1" in
    claude) printf 'claude-code' ;;
    hermes) printf 'hermes-agent' ;;
    *)      printf '' ;;
  esac
}

# The global directory the kind reads its skills from.
voorman_skills_dir() {
  case "$1" in
    claude) printf '%s\n' "$HOME/.claude/skills" ;;
    hermes) printf '%s\n' "$HOME/.hermes/skills" ;;
    *)      printf '%s\n' "$HOME/.agents/skills" ;;
  esac
}