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
for f in "$ROOT"/scripts/*.sh "$ROOT"/scripts/lib/*.sh "$ROOT"/tests/*.sh; do
  bash -n "$f"
done

# The config parser compiles and the blueprint validates.
python3 -m py_compile "$ROOT/scripts/lib/factory-config.py" "$ROOT/scripts/lib/factory-stats.py"
python3 "$ROOT/scripts/lib/factory-config.py" --project "${1:-$ROOT}" >/dev/null

# jq <= 1.6 lexes keywords (label, if, end, …) as tokens, so a $-variable
# named like one fails to compile — distro jq (Debian bookworm: 1.6) breaks,
# brew jq (1.7+) works. The Voorman scripts must run on both, so no jq
# program may bind or reference a keyword as a variable. (.label field
# access is fine: the lexer matches ".word" as FIELD before the keyword.)
jq_keywords='__loc__|as|break|catch|def|elif|else|end|foreach|if|import|include|label|module|or|reduce|then|try'
# Whole-comment lines are exempt (they document the rule); code lines are not.
if kw_hits="$(grep -rnE "\\\$($jq_keywords)([^a-zA-Z0-9_]|$)" "$ROOT"/scripts/*.sh "$ROOT"/scripts/lib/*.sh \
  | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#')"; then
  printf 'error: jq keyword used as a $-variable name (breaks jq <= 1.6):\n%s\n' "$kw_hits" >&2
  exit 1
fi

# Behavior of the scripts, against a fake Herdr.
"$ROOT/tests/run.sh"

# shellcheck when available (optional here: it is not installed by default).
if command -v shellcheck >/dev/null 2>&1; then
  shellcheck "$ROOT"/scripts/*.sh "$ROOT"/scripts/lib/*.sh
else
  printf 'note: shellcheck not on PATH — skipped (brew install shellcheck)\n'
fi

printf 'check: ok\n'
