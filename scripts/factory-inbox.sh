#!/usr/bin/env bash
#
# factory-inbox.sh — on-demand presence: human activity since the last
# check, and where it should route.
#
# Reads the repo's open issues and pull requests and reports activity
# newer than the checkpoint in .factory/gh-inbox.json that is NOT
# factory-authored: every factory-posted comment/review ends with an
# invisible marker line `<!-- voorman:<role> -->`, and verdict blocks
# carry the voorman-verdict header — both are filtered out. Unmarked
# activity is the human's. Each item gets a routing proposal (task slug,
# unit, ticket assignee, triage flag) for the orchestrator.
#
# The checkpoint advances on every run (activity is consumed once); use
# --peek to report without advancing. The state file is small and is
# committed with the other .factory/ artifacts.
#
# Usage:
#   factory-inbox.sh <project-dir> [--peek]
#
#   <project-dir>   target project (as factory-up / factory-task take it)
#
# Read-only against GitHub: never posts, edits, merges, or closes
# anything. Requires the gh CLI, jq, and a reachable GitHub.
# Compatible with bash 3.2 (macOS system bash).

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/github.sh
source "$ROOT/scripts/lib/github.sh"

usage() { sed -n '2,22p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }

PROJECT=""
PEEK=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --peek)    PEEK=1 ;;
    -*)        printf 'error: unknown option: %s (see --help)\n' "$1" >&2; exit 2 ;;
    *)
      if [[ -z "$PROJECT" ]]; then PROJECT="$1"
      else printf 'error: unexpected argument: %s (see --help)\n' "$1" >&2; exit 2
      fi ;;
  esac
  shift
done

[[ -n "$PROJECT" ]] || { usage >&2; printf 'error: usage: factory-inbox.sh <project-dir> [--peek]\n' >&2; exit 2; }
[[ -d "$PROJECT" ]] || { printf 'error: not a directory: %s\n' "$PROJECT" >&2; exit 1; }

# ---- resolve GitHub mode (lib/github.sh: pure git parsing, no network) --------
GH_LINE="$(hr::gh_mode "$PROJECT")"
GH_MODE="${GH_LINE%% *}"
if [[ "$GH_MODE" != "on" ]]; then
  printf 'GitHub mode: %s\n' "$GH_LINE"
  printf 'Nothing to inbox — the factory runs local-only for this project.\n'
  exit 0
fi
REPO="${GH_LINE#* }"

command -v gh  >/dev/null 2>&1 || { printf 'error: gh CLI not on PATH — install it (brew install gh)\n' >&2; exit 1; }
command -v jq  >/dev/null 2>&1 || { printf 'error: jq not on PATH\n' >&2; exit 1; }

STATE="$PROJECT/.factory/gh-inbox.json"
mkdir -p "$PROJECT/.factory"
RUN_TS="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

# Factory-authored body? Verdict blocks or the invisible marker line.
# (A human quoting a marker in their own comment is filtered too — rare,
# accepted.)
is_factory_body() { grep -qE '<!-- voorman:|voorman-verdict' <<<"$1"; }

# Routable = carries content a human meant to be read. An empty or
# whitespace-only body carries nothing to route, and GitHub emits these as
# byproducts — a review submitted with inline comments and no summary body —
# which the marker filter alone would read as human input (the ghost that
# woke the listener during the 2048-core dogfood run). The real content of
# such a review lives in its line comments, checked on their own channel.
# (Reviews also carry `submitted_at`, not `created_at` — fetch_items falls
# back to it so review items show a real timestamp instead of "null".)
is_routable_body() { [[ -n "${1//[[:space:]]/}" ]] && ! is_factory_body "$1"; }

# One API channel as JSONL: {id, created_at, user, body} per line.
fetch_items() {
  gh api "$1" 2>/dev/null \
    | jq -c '.[] | {id: .id, created_at: (.created_at // .submitted_at // ""), user: (.user.login // "?"), body: (.body // "")}' \
    || true
}

# Accumulated checkpoint updates, lines of "<key> <channel> <id>".
SEEN_UPDATES=""
record_seen() { SEEN_UPDATES="${SEEN_UPDATES:+$SEEN_UPDATES$'\n'}$1 $2 $3"; }

seen_get() { # $1=key ("issue:N"/"pr:N"), $2=channel (c|rc|rv) -> id, 0 if unknown
  jq -r --arg k "$1" --arg ch "$2" '.seen[$k][$ch] // 0' "$STATE" 2>/dev/null || printf '0'
}

# Routing proposal for a PR: branch -> task/unit, Closes # -> ticket -> assigned.
pr_route_hint() { # $1 = headRefName, $2 = pr number, $3 = pr body
  local branch="$1" num="$2" body="$3" slug unit issue ticket assigned
  [[ "$branch" == factory/* ]] || { printf 'non-factory branch (%s) — unexpected PR, ask the human\n' "$branch"; return; }
  slug="$(printf '%s' "$branch" | cut -d/ -f2)"
  unit="$(printf '%s' "$branch" | grep -oE '/u[0-9]+$' | tr -d '/' || true)"
  printf 'task: %s' "$slug"
  [[ -n "$unit" ]] && printf ' unit: %s' "$unit"
  issue="$(printf '%s' "$body" | grep -oE 'Closes #[0-9]+' | head -1 | grep -oE '[0-9]+' || true)"
  if [[ -n "$issue" ]]; then
    printf ' issue: #%s' "$issue"
    ticket="$(grep -lE "^issue: #$issue\$" "$PROJECT/.factory/$slug/tickets/"*.md 2>/dev/null | head -1 || true)"
    if [[ -n "$ticket" ]]; then
      assigned="$(grep -E '^assigned:' "$ticket" | awk '{print $2}')"
      printf ' ticket: %s' "$(basename "$ticket" .md)"
      if [[ -n "$assigned" ]]; then printf ' assigned: %s' "$assigned"
      else printf ' assigned: (empty — orchestrator routes)'; fi
    fi
  fi
  printf '\n'
}

# ---- open entities ------------------------------------------------------------
ISSUES_JSON="$(gh issue list --repo "$REPO" --state open --limit 100 \
  --json number,title,body 2>/dev/null)" \
  || { printf 'error: could not list issues for %s — check gh auth (gh auth status)\n' "$REPO" >&2; exit 1; }
PRS_JSON="$(gh pr list --repo "$REPO" --state open --limit 100 \
  --json number,title,headRefName,body 2>/dev/null)" \
  || { printf 'error: could not list pull requests for %s — check gh auth (gh auth status)\n' "$REPO" >&2; exit 1; }

N_ISS="$(jq 'length' <<<"$ISSUES_JSON")"
N_PRS="$(jq 'length' <<<"$PRS_JSON")"

# ---- baseline run: no state yet -> record, report nothing ----------------------
if [[ ! -s "$STATE" ]]; then
  for num in $(jq -r '.[].number' <<<"$ISSUES_JSON"); do
    max_id="$(fetch_items "repos/$REPO/issues/$num/comments" | jq -r '.id' | sort -n | tail -1)"
    record_seen "issue:$num" c "${max_id:-0}"
  done
  while IFS=$'\t' read -r num body; do
    [[ -n "$num" ]] || continue
    c_id="$(fetch_items "repos/$REPO/issues/$num/comments" | jq -r '.id' | sort -n | tail -1)"
    rc_id="$(fetch_items "repos/$REPO/pulls/$num/comments" | jq -r '.id' | sort -n | tail -1)"
    rv_id="$(fetch_items "repos/$REPO/pulls/$num/reviews" | jq -r '.id' | sort -n | tail -1)"
    record_seen "pr:$num" c "${c_id:-0}"
    record_seen "pr:$num" rc "${rc_id:-0}"
    record_seen "pr:$num" rv "${rv_id:-0}"
  done < <(jq -r '.[] | [ .number, (.body // "") ] | @tsv' <<<"$PRS_JSON")
  if [[ "$PEEK" -eq 0 ]]; then
    UPDATES_JSON="[]"
    while IFS=' ' read -r key ch id; do
      [[ -n "$key" ]] || continue
      UPDATES_JSON="$(jq --arg k "$key" --arg c "$ch" --argjson i "$id" \
        '. + [[$k, $c, $i]]' <<<"$UPDATES_JSON")"
    done <<<"$SEEN_UPDATES"
    if jq -n --arg since "$RUN_TS" --argjson upd "$UPDATES_JSON" \
      '{ since: $since, seen: (reduce $upd[] as [$k, $c, $i] ({}; .[$k][$c] = $i)) }' > "$STATE.new"; then
      mv "$STATE.new" "$STATE"
    else
      rm -f "$STATE.new"
      printf 'error: could not write inbox state (%s)\n' "$STATE" >&2
      exit 1
    fi
  fi
  printf 'GitHub mode: on (%s)\n' "$REPO"
  printf 'Inbox baseline established — watching %s open issues, %s open PRs.\n' "$N_ISS" "$N_PRS"
  printf 'Human activity from now on will be reported (this first run recorded state only).\n'
  [[ "$PEEK" -eq 1 ]] && printf '(--peek: baseline NOT saved — run without --peek to establish it.)\n'
  exit 0
fi

PRIOR_SINCE="$(jq -r '.since // "unknown"' "$STATE")"
printf 'GitHub mode: on (%s)\n' "$REPO"
printf 'Inbox: human activity since %s\n\n' "$PRIOR_SINCE"

# ---- scan: issues, then PRs ----------------------------------------------------
REPORT=""
excerpt() { # indent a body excerpt: <=500 bytes, <=8 lines
  printf '%s' "$1" | head -c 500 | head -8 | sed 's/^/    /'
}

while IFS=$'\t' read -r num title body; do
  [[ -n "$num" ]] || continue
  key="issue:$num"
  known="$(jq --arg k "$key" '.seen | has($k)' "$STATE" 2>/dev/null || printf 'false')"
  seen_c="$(seen_get "$key" c)"
  ent=""
  found_items=0
  if [[ "$known" != "true" ]]; then
    if grep -q '\.factory/' <<<"$body"; then
      ent="NEW factory issue #$num — $title (normal development)"
    else
      ent="NEW HUMAN-FILED issue #$num — $title
  TRIAGE: decide task / ticket / answer / decline; record the decision in
  the issue as a marked comment."
    fi
  fi
  max_c=0
  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    id="$(jq -r '.id' <<<"$line")"
    created="$(jq -r '.created_at' <<<"$line")"
    user="$(jq -r '.user' <<<"$line")"
    cbody="$(jq -r '.body' <<<"$line")"
    if (( id > max_c )); then max_c=$id; fi
    if (( id > seen_c )) && is_routable_body "$cbody"; then
      [[ "$found_items" -eq 1 ]] || {
        [[ "$known" == "true" ]] && ent="issue #$num — $title"
        found_items=1
      }
      item="  [comment $id by $user at $created]
$(excerpt "$cbody")"
      ent="${ent:+$ent$'\n'}$item"
    fi
  done <<<"$(fetch_items "repos/$REPO/issues/$num/comments")"
  record_seen "$key" c "$max_c"
  if [[ -n "$ent" ]]; then
    if [[ "$found_items" -eq 1 ]] && grep -q '\.factory/' <<<"$body"; then
      ent="$ent
  route: orchestrator triages (Decision policy); post the answer marked."
    fi
    REPORT="${REPORT:+$REPORT$'\n'}$ent"
  fi
done < <(jq -r '.[] | [ .number, .title, (.body // "") ] | @tsv' <<<"$ISSUES_JSON")

while IFS=$'\t' read -r num branch body title; do
  [[ -n "$num" ]] || continue
  key="pr:$num"
  known="$(jq --arg k "$key" '.seen | has($k)' "$STATE" 2>/dev/null || printf 'false')"
  hint="$(pr_route_hint "$branch" "$num" "$body")"
  ent=""
  found_items=0
  if [[ "$known" != "true" ]]; then
    if [[ "$branch" == factory/* ]]; then
      ent="NEW factory PR #$num — $title
  $hint"
    else
      ent="NEW PR #$num on branch $branch — $title
  non-factory branch — ask the human what this is."
    fi
  fi
  for ch_spec in "c:repos/$REPO/issues/$num/comments" \
                 "rc:repos/$REPO/pulls/$num/comments" \
                 "rv:repos/$REPO/pulls/$num/reviews"; do
    ch="${ch_spec%%:*}"
    path="${ch_spec#*:}"
    seen_ch="$(seen_get "$key" "$ch")"
    max_id=0
    while IFS= read -r line; do
      [[ -n "$line" ]] || continue
      id="$(jq -r '.id' <<<"$line")"
      created="$(jq -r '.created_at' <<<"$line")"
      user="$(jq -r '.user' <<<"$line")"
      rbody="$(jq -r '.body' <<<"$line")"
      if (( id > max_id )); then max_id=$id; fi
      if (( id > seen_ch )) && is_routable_body "$rbody"; then
        kind="comment"
        [[ "$ch" == "rc" ]] && kind="line comment"
        [[ "$ch" == "rv" ]] && kind="review"
        [[ "$found_items" -eq 1 ]] || {
          [[ "$known" == "true" ]] && ent="PR #$num ($branch)
  $hint"
          found_items=1
        }
        item="  [$kind $id by $user at $created]
$(excerpt "$rbody")"
        ent="${ent:+$ent$'\n'}$item"
      fi
    done < <(fetch_items "$path")
    record_seen "$key" "$ch" "$max_id"
  done
  if [[ -n "$ent" ]]; then
    if [[ "$found_items" -eq 1 ]]; then
      ent="$ent
  route: the owner dev addresses/answers; review input folds into the
  reviewer of PR #$num's last round. Mark the factory's replies."
    fi
    REPORT="${REPORT:+$REPORT$'\n'}$ent"
  fi
done < <(jq -r '.[] | [ .number, .headRefName, (.body // ""), .title ] | @tsv' <<<"$PRS_JSON")

# ---- verdict -------------------------------------------------------------------
if [[ -z "$REPORT" ]]; then
  printf 'Inbox empty — no human activity since %s.\n' "$PRIOR_SINCE"
else
  printf '%s\n' "$REPORT"
fi

# ---- checkpoint ----------------------------------------------------------------
if [[ "$PEEK" -eq 0 ]]; then
  UPDATES_JSON="[]"
  while IFS=' ' read -r key ch id; do
    [[ -n "$key" ]] || continue
    UPDATES_JSON="$(jq --arg k "$key" --arg c "$ch" --argjson i "$id" \
      '. + [[$k, $c, $i]]' <<<"$UPDATES_JSON")"
  done <<<"$SEEN_UPDATES"
  if jq --arg since "$RUN_TS" --argjson upd "$UPDATES_JSON" '
    (.seen // {}) as $old
    | .seen = (reduce $upd[] as [$k, $c, $i]
        ($old; .[$k][$c] = ([ (.[$k][$c] // 0), $i ] | max)))
    | .since = $since' "$STATE" > "$STATE.new"; then
    mv "$STATE.new" "$STATE"
    printf '\nCheckpoint advanced (%s). --peek re-reads without consuming.\n' "$RUN_TS"
  else
    rm -f "$STATE.new"
    printf '\nerror: checkpoint NOT advanced — state save failed\n' >&2
    exit 1
  fi
else
  printf '\n(--peek: checkpoint NOT advanced.)\n'
fi
