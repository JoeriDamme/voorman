#!/usr/bin/env bash
#
# factory-gh.sh — at-a-glance GitHub state for a Voorman project or task.
#
# Prints the repo's issues and pull requests with their states — filtered to
# one task (its issues, its per-unit PRs, and the latest verdict per role on
# each PR) when a task slug is given, or the recent activity otherwise. It is
# strictly read-only: it never creates, edits, merges, or closes anything.
#
# GitHub mode must be on for the project (a GitHub origin remote); otherwise
# it says why and exits. Requires the gh CLI, jq, and a reachable GitHub.
#
# Usage:
#   factory-gh.sh <project-dir> [task-slug]
#
#   <project-dir>   target project (as factory-up / factory-task take it)
#   [task-slug]     filter to one task's issues and PRs (default: recent all)
#
# Compatible with bash 3.2 (macOS system bash).

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/github.sh
source "$ROOT/scripts/lib/github.sh"

usage() { sed -n '2,20p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }

PROJECT=""
SLUG=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    -*)        printf 'error: unknown option: %s (see --help)\n' "$1" >&2; exit 2 ;;
    *)
      if [[ -z "$PROJECT" ]]; then PROJECT="$1"
      elif [[ -z "$SLUG" ]]; then SLUG="$1"
      else printf 'error: unexpected argument: %s (see --help)\n' "$1" >&2; exit 2
      fi ;;
  esac
  shift
done

[[ -n "$PROJECT" ]] || { usage >&2; printf 'error: usage: factory-gh.sh <project-dir> [task-slug]\n' >&2; exit 2; }
[[ -d "$PROJECT" ]] || { printf 'error: not a directory: %s\n' "$PROJECT" >&2; exit 1; }

# ---- resolve GitHub mode (lib/github.sh: pure git parsing, no network) --------
GH_LINE="$(hr::gh_mode "$PROJECT")"
GH_MODE="${GH_LINE%% *}"
if [[ "$GH_MODE" != "on" ]]; then
  printf 'GitHub mode: %s\n' "$GH_LINE"
  printf 'Nothing to show — the factory runs local-only for this project.\n'
  printf 'Enable it with "mode = on" in %s/.factory/github.toml (README: GitHub mode).\n' "$PROJECT"
  exit 0
fi
REPO="${GH_LINE#* }"

command -v gh  >/dev/null 2>&1 || { printf 'error: gh CLI not on PATH — install it (brew install gh)\n' >&2; exit 1; }
command -v jq  >/dev/null 2>&1 || { printf 'error: jq not on PATH\n' >&2; exit 1; }

# ---- latest verdict per role for one PR (best effort; empty on any failure) ---
verdicts_for_pr() { # $1 = repo, $2 = pr number -> "role:VERDICT role:VERDICT "
  local repo="$1" pr="$2" bodies
  bodies="$(gh pr view "$pr" --repo "$repo" --json comments,reviews 2>/dev/null \
    | jq -r '(((.comments // [])[]?).body), (((.reviews // [])[]?).body)' 2>/dev/null)" || return 0
  [[ -n "$bodies" ]] || return 0
  printf '%s\n' "$bodies" | hr::gh_verdict_parse \
    | awk '{ v[$1] = $2 } END { for (r in v) printf "%s:%s ", r, v[r] }'
}

# ---- fetch --------------------------------------------------------------------
ISSUES="$(gh issue list --repo "$REPO" --state all --limit 100 \
           --json number,state,title,body 2>/dev/null)" \
  || { printf 'error: could not list issues for %s — check gh auth (gh auth status)\n' "$REPO" >&2; exit 1; }
PRS="$(gh pr list --repo "$REPO" --state all --limit 100 \
        --json number,state,headRefName,title,body 2>/dev/null)" \
  || { printf 'error: could not list pull requests for %s — check gh auth (gh auth status)\n' "$REPO" >&2; exit 1; }

# ---- filter to a task when a slug is given ------------------------------------
# A task's PRs carry a factory/<task-slug>/… branch; issues and PR bodies link
# .factory/<task-slug>/. Title match is a tolerant fallback.
if [[ -n "$SLUG" ]]; then
  ISSUES="$(jq --arg task "$SLUG" \
    '[ .[] | select((.body | contains(".factory/" + $task)) or (.title | ascii_downcase | contains($task))) ]' \
    <<<"$ISSUES")"
  PRS="$(jq --arg task "$SLUG" --arg branch "factory/$SLUG" \
    '[ .[] | select((.headRefName | startswith($branch)) or (.body | contains(".factory/" + $task)) or (.title | ascii_downcase | contains($task))) ]' \
    <<<"$PRS")"
fi

# ---- print --------------------------------------------------------------------
printf 'GitHub mode: on (%s)\n' "$REPO"
if [[ -n "$SLUG" ]]; then
  printf 'Task: %s\n' "$SLUG"
else
  printf 'Recent activity (all tasks — pass a task slug to filter)\n'
fi

N_ISS="$(jq 'length' <<<"$ISSUES")"
printf '\nIssues (%s):\n' "$N_ISS"
if [[ "$N_ISS" -eq 0 ]]; then
  printf '  (none)\n'
else
  jq -r '.[] | [ .number, .state, .title ] | @tsv' <<<"$ISSUES" \
    | awk -F'\t' '{ printf "  #%-4s %-8s %s\n", $1, $2, $3 }'
fi

N_PRS="$(jq 'length' <<<"$PRS")"
printf '\nPull requests (%s):\n' "$N_PRS"
if [[ "$N_PRS" -eq 0 ]]; then
  printf '  (none)\n'
else
  while IFS=$'\t' read -r num state branch title; do
    [[ -n "$num" ]] || continue
    printf '  #%-4s %-8s %s\n' "$num" "$state" "$title"
    printf '          branch: %s' "$branch"
    if [[ -n "$SLUG" ]]; then
      v="$(verdicts_for_pr "$REPO" "$num")"
      [[ -n "$v" ]] && printf '  verdict: %s' "$v"
    fi
    printf '\n'
  done < <(jq -r '.[] | [ .number, .state, .headRefName, .title ] | @tsv' <<<"$PRS")
fi
