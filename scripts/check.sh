#!/usr/bin/env bash
# scripts/check.sh — repo guardrail: syntax + blueprint validation.
#
# Usage: scripts/check.sh [project-dir]
#   project-dir: directory factory-config.py validates against
#   (default: this repo). Run before committing brief/script changes.
#
# Compatible with bash 3.2 (macOS system bash).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# Bash syntax for every script (they must stay bash 3.2-parseable).
for f in "$ROOT"/scripts/*.sh "$ROOT"/scripts/lib/*.sh; do
  bash -n "$f"
done

# The config parser compiles and the blueprint validates.
python3 -m py_compile "$ROOT/scripts/lib/factory-config.py"
python3 "$ROOT/scripts/lib/factory-config.py" --project "${1:-$ROOT}" >/dev/null

# shellcheck when available (optional here: it is not installed by default).
if command -v shellcheck >/dev/null 2>&1; then
  shellcheck "$ROOT"/scripts/*.sh "$ROOT"/scripts/lib/*.sh
else
  printf 'note: shellcheck not on PATH — skipped (brew install shellcheck)\n'
fi

printf 'check: ok\n'
