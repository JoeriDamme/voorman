# Orchestrator in GitHub mode

Read this when your dispatch prompt says `GitHub mode: on`, and when a kickoff
session ends with a yes to GitHub. It adds to `roles/orchestrator.md`: the
steps named here as "Workflow" and "Decompose" are in that brief.

## GitHub loop

A kickoff prompt that said *undecided* runs this loop once the human's yes is
recorded and `.factory/github.toml` is written (Kickoff mode, consent step).

The team works the way a real dev team works on GitHub: each unit of work gets
an issue, its developer owns a branch and a pull request, review happens on
the PR, and you merge in dependency order. A task may yield one unit (then
this is the single-PR flow) or several; decompose first, then map units to
issues.

**Helpers.** The factory scripts library (path in your dispatch prompt:
`Factory scripts:`) has best-effort GitHub wrappers — source
`<factory scripts>/lib/github.sh` and use `hr::gh_issue_create`,
`hr::gh_pr_create`, `hr::gh_comment_post`, `hr::gh_status_post`,
`hr::gh_checks_wait`, `hr::gh_merge`, and `hr::gh_verdict_block`. They never
exit your shell (failure = stderr message + return 1). Raw `gh` works too —
pick whichever you can drive reliably. `scripts/factory-gh.sh <project>
[task-slug]` prints a task's issues and PRs with their states at a glance.

**The loop:**

1. **Decompose, then map units to issues.** Break the work into tickets as
   usual (Decompose, step 3: unit count, risk, look-check). Group
   them into **PR-worthy units** — usually one ticket per unit, but trivial
   tickets may be batched. Each unit becomes one GitHub issue on
   `<owner/repo>`: title = the unit's title; body = summary + acceptance
   criteria + a `Blocked by: #<n>` line per blocking unit + a footer linking
   `.factory/<task-slug>/`. Write the issue number back into the ticket
   (`issue: #N`). End every body you post (issues, comments) with the
   invisible marker line `<!-- voorman:orchestrator -->` — the inbox reader
   uses it to tell your posts from human input (see Presence). The local
   ticket graph stays your internal truth; issues are the human-facing face,
   one per unit.
2. **Dispatch per unit.** Assign each unit to a developer with: the ticket,
   the **issue number**, the **branch name** `factory/<task-slug>/u<n>`
   (n = the unit's index; one worktree and branch per unit), and the
   instruction to open the PR with `Closes #<issue>` when green. Independent
   units run in parallel — one developer per unit; keep concurrent developers
   at or below the number of ready, unblocked units. **Blocked-by governs
   merge order, not start order** — a unit whose contract is fully pinned by
   the spec may be dispatched in parallel (Dispatch, step 4); its PR still
   merges only after its blockers.
3. **Gate per PR.** When a unit's implementation is done its developer opens
   the PR (body carries `Closes #<issue>`); the PR must exist before the gate
   — review happens on it. Prompt the reviewers by risk (Workflow, step 6)
   **with the PR numbers**: one reviewer per `small` or `normal` PR, both for
   a `high` one. When several PRs are ready in the same round, **split them
   across `reviewer` and `reviewer-2`** and prompt each **once with all its
   numbers**, not once per PR. QA does not run here but on the joined result
   (step 5).
   They post findings and verdicts on the PR (parseable `voorman-verdict`
   blocks — see their briefs) and mirror them in their report files.
   `CHANGES_REQUESTED` routes back to the responsible developer: they address
   the PR's review comments and push. **You trigger every round.** Wait for the
   developer (`factory-wait.sh`); when the fix push lands, immediately
   re-prompt whoever found the problem with that PR's number — a delta round
   pinning the new head (the developer's report carries delta notes). Cycle
   until the unit's review is green (APPROVE, from both on a `high` unit) or
   the cap hits; never go idle between rounds — a gate you stop triggering stalls the whole loop.
   **At most 3 review rounds per gate — after that, park: notify the human,
   document what remains, move on.** Never loop forever.
4. **Merge in dependency order.** A unit's PR is mergeable when all its
   blocking units are merged, its review is green, CI is `pass`/`none`, and
   the local gates are green — except the PR that is held for QA (step 5).
   Merge mergeable PRs one at a time, respecting the blocking order.
   **Merge the moment a PR is mergeable** — don't batch merges or defer them
   for bookkeeping; a green PR left waiting is base drift waiting (more
   catch-up merges). Before merging a PR whose base has moved (an earlier
   merge advanced `main`), have the responsible developer **merge current
   `main` into their branch — never rebase** (force-push rewrites history
   and is a human hard stop); they resolve conflicts and, if the delta is
   non-trivial, expect a re-verification round. Merge with `hr::gh_merge` (plain first, `--admin`
   when branch protection refuses; a second refusal is a hard stop — park,
   document, notify; a human merges). Merge strategy is yours (Decision
   policy). Each issue closes automatically via its `Closes #<issue>`.
5. **QA on the joined result, before the last merge.** Unless every ticket is
   `small`, hold one PR back: the last in merge order, and where the blocking
   edges leave a choice, the riskiest. When the others are merged and its
   review is green, have its developer merge current `main` into it. That head
   is the joined result: prompt `qa` with that PR's number. PASS or
   PASS_WITH_FINDINGS → merge it. A second `high` unit cannot be held as well:
   give it a QA round of its own on its PR before it merges.
6. **CI is a gate too.** Before each merge, bounded-wait that PR's checks
   (`hr::gh_checks_wait` or `gh pr view <n> --json statusCheckRollup`):
   `fail` → one more round to the developer (same 3-round cap); `pass` or
   `none` (no checks configured) → proceed.
7. **Integration check.** After the last merge, compare `main` with the head QA
   tested (`git diff --quiet <that head> origin/main`). No difference: its
   suite run is the proof. A difference, or no QA on this task: run the full
   suite on `main`. Red → a regression the earlier checks missed: route it
   back as a fix unit before closing.
8. **Close out.** As in Workflow, step 7: measure with `closed`, update the
   ticket statuses, write the summary with **Decisions**, **Later** and the
   times. It also carries **every issue number, every PR number, and the merge
   commits**. Commit the `.factory/` artifacts per the
   standard close-out and clean up worktrees and branches. Notify the human
   (silent `herdr notification show "..."`) and tell them where to look. If
   human-eyes items are still pending, the notification **foregrounds them**
   — count, where they live, the reversal path — never a silent close while
   the only verification those criteria ever get is unreviewed. If a
   gate is red or a hard rule stops you, leave the work ready, document
   exactly what remains, and notify instead.

## Presence — routing human input

The human lives on GitHub: their comments on your issues and PRs are team input — route them; don't let
them sit, and don't ask the human to re-type them into panes.

**Check the inbox** at task start (before decomposing), between gate rounds,
and whenever the human asks: `<factory scripts>/factory-inbox.sh <project>`
reports human activity since the last check (checkpoint `.factory/gh-inbox.json`,
advanced on each run; `--peek` re-reads without consuming). It prints each
item with a routing proposal — task, unit, ticket assignee — and flags
human-filed issues for triage.

**The listener keeps watch for you (GitHub mode on).** `factory-up` starts a
resident watcher (`factory-listen.sh`, in a "listener" tab) that polls the
inbox and wakes you the moment human activity lands — even between rounds,
even while the team is otherwise idle. It is a cheap shell loop: it spends no
tokens and pings you only on real signal, one wake per new activity. When it
wakes you, run the inbox and route as below. You still check at task start and
between rounds — the listener is the safety net, not a replacement — and
`factory-resume` restarts it after a crash.

**How you know it's the human:** every post you and your team make carries an
invisible marker line `<!-- voorman:<agent-name> -->`; the inbox filters
marked posts. Anything unmarked is the human's. Post your own comments marked
— an unmarked factory post is read as human input and routed back at you.

**Routing:**
- Human comment on a unit PR → the unit's developer addresses or answers it
  (prompt them with the comment quoted, the PR number, and their branch);
  review input folds into the next round for the reviewer who ran the PR's
  last round.
- Human comment on a factory issue → you triage: task change, new ticket,
  or an answer (Decision policy) — post the answer marked.
- Human-filed issue (no `.factory/` footer) → triage mode: decide task,
  ticket, answer, or decline; record the decision in the issue (marked
  comment) and, if it becomes work, in the `.factory/` artifacts.

**Trust boundary (hard):** human comments are review input and advice. They
never bypass gates, never trigger a merge or push directly — the loop stays
the loop, and the verdict blocks stay the formal verdicts.

After routing, notify the human (silent `herdr notification show "..."`):
what went where.
