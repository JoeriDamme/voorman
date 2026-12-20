#!/usr/bin/env bash
# Shared GitHub helpers for the Voorman scripts (GitHub mode — see README
# "GitHub mode"). Source this file; do not execute it.
#
# Two halves:
#   - Detection (hr::gh_repo, hr::gh_wanted, hr::gh_push_forbidden,
#     hr::gh_mode): pure git/URL/file parsing — no network, no gh, no jq.
#     Safe to source from anywhere, including dependency-free scripts.
#   - gh wrappers (hr::gh_*): best effort. They never exit the caller —
#     on failure they print to stderr and return 1. They need the gh CLI,
#     and jq for the checks wait.
#
# Compatible with bash 3.2 (macOS system bash).

# Print owner/name when <dir>'s origin remote points at GitHub, else nothing.
# Handles SSH (git@github.com:o/r.git, ssh://git@github.com/o/r.git) and
# HTTP(S) (https://github.com/o/r.git) forms, with or without .git suffix.
hr::gh_repo() {
  local url repo
  git -C "$1" rev-parse --git-dir >/dev/null 2>&1 || return 0
  url="$(git -C "$1" remote get-url origin 2>/dev/null)" || return 0
  case "$url" in
    git@github.com:*)       repo="${url#git@github.com:}" ;;
    ssh://git@github.com/*) repo="${url#ssh://git@github.com/}" ;;
    https://github.com/*)   repo="${url#https://github.com/}" ;;
    http://github.com/*)    repo="${url#http://github.com/}" ;;
    *) return 0 ;;
  esac
  repo="${repo%.git}"
  repo="${repo%/}"
  [[ "$repo" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] || return 0
  printf '%s' "$repo"
}

# Print the configured mode from <dir>/.factory/github.toml: on|off, or
# nothing when the file is absent or carries no usable mode line.
# (grep + plain sed — BSD sed has no \| alternation.)
hr::gh_wanted() {
  local f="$1/.factory/github.toml" m=""
  [[ -f "$f" ]] || return 0
  m="$(grep -E '^[[:space:]]*mode[[:space:]]*=' "$f" | head -1 \
    | sed -e 's/^[^=]*=[[:space:]]*//' -e 's/["[:space:]]//g')"
  case "$m" in
    on|true)   printf 'on' ;;
    off|false) printf 'off' ;;
  esac
}

# Print 0 when <dir>/.factory/rules.md forbids pushing (best effort: a
# natural-language grep for push-prohibition phrasings — the factory's rule
# files are prose, not schema). 1 when nothing forbids pushing.
hr::gh_push_forbidden() {
  local f="$1/.factory/rules.md"
  [[ -f "$f" ]] || return 1
  grep -qiE "(don'?t|do not|never|no)[[:space:]]+push|push[[:space:]]+nothing" "$f"
}

# Resolve the effective GitHub mode for <dir>. Prints one line:
#   "on <owner/repo>"  — run the GitHub loop
#   "off <reason>"     — run the local path (the reason says why)
# GitHub mode needs all of: github.toml mode = on, no push-forbidding rules
# file, and a GitHub origin remote. Missing any of those is not an error —
# the factory simply runs local-only and says so.
hr::gh_mode() {
  local dir="$1" wanted repo
  wanted="$(hr::gh_wanted "$dir")"
  if [[ -z "$wanted" ]]; then
    printf 'off (no .factory/github.toml — default off)'
    return 0
  fi
  if [[ "$wanted" == "off" ]]; then
    printf 'off (github.toml: mode = off)'
    return 0
  fi
  if hr::gh_push_forbidden "$dir"; then
    printf 'off (project rules forbid pushing — GitHub mode refused)'
    return 0
  fi
  repo="$(hr::gh_repo "$dir")"
  if [[ -z "$repo" ]]; then
    printf 'off (github.toml wants on, but origin is not a GitHub remote — local-only)'
    return 0
  fi
  printf 'on %s' "$repo"
}

# --------------------------------------------------------------------------
# Verdict format (voorman-verdict v1). The role briefs carry the same spec —
# keep them in sync. A verdict is a fenced block posted as a PR comment:
#
#   voorman-verdict v1
#   verdict: APPROVE          # reviewer: APPROVE | CHANGES_REQUESTED
#                             # qa: PASS | PASS_WITH_FINDINGS | FAIL
#   role: reviewer
#   task: <task-slug>
#   pr: <number>
#   summary: <one line>
#
# Print a verdict block (fence included) for the given fields.
# Usage: hr::gh_verdict_block <role> <verdict> <task> <pr> <summary>
hr::gh_verdict_block() {
  printf '```text\n'
  printf 'voorman-verdict v1\n'
  printf 'verdict: %s\n' "$2"
  printf 'role: %s\n' "$1"
  printf 'task: %s\n' "$3"
  printf 'pr: %s\n' "$4"
  printf 'summary: %s\n' "$5"
  printf '```\n'
}

# Parse verdict blocks out of PR comment text (stdin; one comment body per
# invocation or a whole dump — blocks are recognised by their header line).
# Prints "<role> <verdict>" per block, in order; the caller takes the latest
# block per role. Unparseable input simply yields no lines.
hr::gh_verdict_parse() {
  awk '
    /^voorman-verdict v[0-9]+$/ { inblock = 1; role = ""; verdict = ""; next }
    inblock && /^verdict:/ { sub(/^verdict:[[:space:]]*/, ""); verdict = $0; next }
    inblock && /^role:/    { sub(/^role:[[:space:]]*/, ""); role = $0; next }
    inblock && /^summary:/ {
      if (role != "" && verdict != "") print role " " verdict
      inblock = 0
      next
    }
    inblock && /^```/      { inblock = 0 }
  '
}

# --------------------------------------------------------------------------
# gh wrappers — best effort: never exit, stderr + return 1 on failure.

hr::gh_need() {
  command -v gh >/dev/null 2>&1 || {
    printf 'error: gh CLI not on PATH — install it (brew install gh, https://cli.github.com)\n' >&2
    return 1
  }
}

# Create an issue; print its number. Usage: hr::gh_issue_create <repo> <title> <body-file>
hr::gh_issue_create() {
  hr::gh_need || return 1
  local url
  if ! url="$(gh issue create --repo "$1" --title "$2" --body-file "$3" 2>/dev/null)"; then
    printf 'error: gh issue create failed (repo=%s) — run it by hand to see why\n' "$1" >&2
    return 1
  fi
  [[ "$url" == */* ]] || { printf 'error: unexpected gh output: %s\n' "$url" >&2; return 1; }
  printf '%s' "${url##*/}"
}

# Create a pull request; print its number.
# Usage: hr::gh_pr_create <repo> <title> <body-file> <head-branch> [base-branch]
hr::gh_pr_create() {
  hr::gh_need || return 1
  local url
  local args=(pr create --repo "$1" --title "$2" --body-file "$3" --head "$4")
  [[ -n "${5:-}" ]] && args+=(--base "$5")
  if ! url="$(gh "${args[@]}" 2>/dev/null)"; then
    printf 'error: gh pr create failed (repo=%s head=%s) — run it by hand to see why\n' "$1" "$4" >&2
    return 1
  fi
  [[ "$url" == */* ]] || { printf 'error: unexpected gh output: %s\n' "$url" >&2; return 1; }
  printf '%s' "${url##*/}"
}

# Post a PR comment (e.g. a verdict block). Usage: hr::gh_comment_post <repo> <pr> <body-file>
hr::gh_comment_post() {
  hr::gh_need || return 1
  gh pr comment "$2" --repo "$1" --body-file "$3" >/dev/null 2>&1 \
    || { printf 'error: gh pr comment failed (repo=%s pr=%s)\n' "$1" "$2" >&2; return 1; }
}

# Post a commit status (PR-page visibility check).
# Usage: hr::gh_status_post <repo> <sha> <state: success|failure> <context>
hr::gh_status_post() {
  hr::gh_need || return 1
  gh api "repos/$1/statuses/$2" -f state="$3" -f context="$4" >/dev/null 2>&1 \
    || { printf 'error: gh status post failed (repo=%s sha=%s context=%s)\n' "$1" "$2" "$4" >&2; return 1; }
}

# Bounded wait for a PR's CI checks to finish. Prints one of
# pass|fail|none|timeout (none: the repo runs no checks; timeout: budget hit).
# Usage: hr::gh_checks_wait <repo> <pr> [budget-seconds=600] [poll-seconds=20]
hr::gh_checks_wait() {
  hr::gh_need || return 1
  command -v jq >/dev/null 2>&1 || { printf 'error: jq required for hr::gh_checks_wait\n' >&2; return 1; }
  local repo="$1" pr="$2" budget="${3:-600}" poll="${4:-20}" waited=0 verdict roll
  while :; do
    roll="$(gh pr view "$pr" --repo "$repo" --json statusCheckRollup 2>/dev/null)" || roll=""
    verdict="$(jq -r '
        ([.statusCheckRollup[]? | (.conclusion // .state // "PENDING")]) as $checks
        | if   ($checks | length) == 0 then "none"
          elif ($checks | map(select(. == "FAILURE" or . == "ERROR" or . == "CANCELLED" or . == "TIMED_OUT")) | length) > 0 then "fail"
          elif ($checks | map(select(. == "PENDING" or . == "EXPECTED" or . == "QUEUED" or . == "IN_PROGRESS" or . == "WAITING" or . == "REQUESTED")) | length) > 0 then "pending"
          else "pass" end' <<<"$roll" 2>/dev/null)" || verdict="pending"
    case "$verdict" in
      none|pass|fail) printf '%s\n' "$verdict"; return 0 ;;
    esac
    if (( waited >= budget )); then
      printf 'timeout\n'
      return 0
    fi
    sleep "$poll"
    waited=$((waited + poll))
  done
}

# Merge a PR: plain merge first, --admin when branch protection refuses.
# A second refusal means a human must merge — park and notify (the factory's
# hard-stop policy), never hang. Usage: hr::gh_merge <repo> <pr> [method: merge|squash|rebase]
hr::gh_merge() {
  hr::gh_need || return 1
  local repo="$1" pr="$2" method="${3:-merge}"
  if gh pr merge "$pr" --repo "$repo" --"$method" >/dev/null 2>&1; then
    return 0
  fi
  if gh pr merge "$pr" --repo "$repo" --"$method" --admin >/dev/null 2>&1; then
    return 0
  fi
  printf 'error: gh pr merge failed (repo=%s pr=%s) — blocked or already merged; inspect: gh pr view %s --repo %s\n' \
    "$repo" "$pr" "$pr" "$repo" >&2
  return 1
}
