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