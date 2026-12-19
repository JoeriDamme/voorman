# Retro proposal — issue-3933-help-width (20261219)

Run: issue-3933-help-width · Project: /Users/joeridamme/Developer/personal/random/click-stress · Evidence: retro/inbox/20261219-issue-3933-help-width/
Factory version at run: 881473e (all five report headers carry it — the version-stamp rule is 5/5 compliant this run)
Status: applied (2026-12-19) — findings 1 and 2 applied (see Review)

Outcome: **LANDED** — `main` fast-forwarded `656c391` → `0e83157`, both gates green in the first round, reviewer APPROVE / QA PASS, no escalations, no hard-rule stops, no agent blocked/stalled/rerouted. The findings below are process improvements for a clean run, not incident response; two of them are standing contradictions between the briefs and what runs actually do.

## Findings (severity order)

### 1. The gate's check set is narrower than the project's CI; the reviewer covered the gap on personal initiative — medium

- **Evidence**: the factory merges to `main` locally without pushing (roles/orchestrator.md hard rule: "Landing is yours: with both gates green you merge…"; this run: "Nothing pushed anywhere (local stress run, per task constraint)"), so the project's CI jobs never run on factory work — the green gate is the only thing between the diff and `main`. Yet the gate as run was pytest + ruff only:

  > **Scope note for the record**: the factory gate (pytest + ruff) does not run mypy/pyright. I ran mypy strict myself (clean). Pyright was not run; the CI `typing` job will cover both at PR time. No finding — the new code mirrors existing annotated patterns exactly. (reports/reviewer.md, finding 5)

  > mypy strict, CI typing gate (`mypy src tests/typing`, not part of the factory gate — I ran it anyway) | **Success: no issues found in 29 source files** (reports/reviewer.md, verification table)

  The orchestrator flagged the gap upward:

  > The factory gate is pytest + ruff; the reviewer additionally ran mypy strict (clean). Pyright/CI typing job was not run locally — worth running before any upstream PR. (reports/orchestrator.md, Observations for the human)

  QA ran "the project's real commands" (pytest + ruff, reports/qa.md items 1–2) and not the CI typing job. And nothing in the factory requires the reviewer's mypy run: roles/reviewer.md has no verification step at all, and neither the `code-review` nor the `pr` skill mentions CI, typing, or test runs (both read for this retro). The mypy run was judgment, not codified process — if typing had been broken here, the process as written would still have returned APPROVE.

- **Proposed change**: `roles/reviewer.md` — in "What you do", insert a new step 3 after the Two-axes item (which ends "…Run the two axes as separate passes (or sub-agents) so neither pollutes the other."), renumbering current 3→4, 4→5, 5→6:

  ```markdown
  3. **Mirror the project's CI.** The factory lands on `main` without pushing —
     the project's CI jobs never run on factory work. Read the CI config
     (e.g. `.github/workflows/`) and run what it would run (typing, lint,
     format, tests) on the pinned diff, or name what you skipped and why.
  ```

- **Rationale**: the reviewer owned the merge call and covered the CI surface by judgment; one numbered step turns that virtue into the gate's standing scope, so the next run's gate does not silently regress to pytest+ruff. QA keeps its lane — its "Run the suite. Use the project's real commands" already covers the test jobs; the reviewer, as the merge decider, owns the CI mirror.

- **Risk**: medium-low — a large CI surface could lengthen reviewer rounds; the "or name what you skipped and why" clause keeps it honest without forcing it. Projects whose CI includes non-check jobs (release, deploy) are out of the step's scope ("typing, lint, format, tests"); ambiguity resolves by the reviewer's judgment, which the brief already grants. Reversal: delete the step, renumber.

### 2. The self-describing-branch convention is impossible under parallel-worktree mechanics; the run silently ran a different one — medium

- **Evidence**: roles/developer.md (Commit discipline, current text):

  > - Commit your ticket's status update and your own report file with your
  >   work, so the branch is self-describing for review. Leave other roles'
  >   files (gate reports) uncommitted — the orchestrator commits those at
  >   task close.

  The run could not do that. The worktrees were cut from main @ `656c391`, which predates `.factory/issue-3933-help-width/` — the spec/tickets did not exist in any worktree. The dispatch pointed at main-repo paths (tickets/01: "Report written to `.factory/issue-3933-help-width/reports/dev-1.md` (main-repo path); acceptance boxes above ticked in place"), and the orchestrator recorded the convention it actually ran (reports/orchestrator.md, decision 12):

  > **Worktree placement**: pre-existing developer agents were prompted with absolute worktree paths + cwd discipline rather than relaunched inside the worktree workspaces (agent names are roster-bound); `.factory/` artifacts live only in the main repo and are committed here at closeout.

  Git confirms it (bundle git-log.md subjects + read-only `git show --stat` on the project repo, 2026-12-19): `3f7a6a2` touched CHANGES.md + two src files + tests only; `620204c` touched docs/documentation.md only; the closeout commit `3416f27` ("docs(factory): close issue-3933-help-width gate reports") added all nine `.factory/` files — spec, three tickets, five reports. Neither work branch carried a single artifact. The briefs still say the opposite: developer.md above, and README.md ("Factory conventions"): "Developers commit their ticket status and report with their work; the orchestrator commits the remaining `.factory/` artifacts (spec if still uncommitted, gate reports, closeout report) at task close." Orchestrator step 7 likewise assumes "developer tickets and reports usually landed with their commits".

  The run handled the mismatch cleanly — decision 12 documents it, the closeout commit captured everything, and the reviewer read the reports from `.factory/` regardless, so the in-diff prose was not load-bearing. But this is the second consecutive run dispatching around the developer-brief default (habit-cli: "commit everything" overriding "commit code and tests only"; here: main-repo paths overriding "commit with your work"), and the convention habit-cli's retro applied two hours earlier (79b7aff) is the one this run broke. The contradiction is invisible unless you read decision 12 and the git log, so the next parallel run will re-derive it.

- **Proposed change** (recommended — codify what this run proved works; three edits, one convention):

  1. `roles/developer.md` (Commit discipline) — replace:

     ```text
     - Commit your ticket's status update and your own report file with your
       work, so the branch is self-describing for review. Leave other roles'
       files (gate reports) uncommitted — the orchestrator commits those at
       task close.
     ```

     with:

     ```text
     - Update your ticket's status and tick its acceptance boxes in place, and
       write your report to the task's `.factory/<task-slug>/reports/` — at the
       path your dispatch prompt gives (in parallel-worktree mode that is the
       main repo, not your worktree). The orchestrator commits `.factory/`
       artifacts at task close; your branch carries the work itself.
     ```

  2. `roles/orchestrator.md` (workflow step 7) — replace:

     ```text
     Commit the `.factory/` artifacts not yet committed — developer tickets
     and reports usually landed with their commits, so this is typically the
     gate reports and your closeout report — with a Conventional Commits
     message (e.g. `docs(factory): close <task-slug> gate reports`).
     ```

     with:

     ```text
     Commit the `.factory/` artifacts — tickets, spec, developer reports,
     gate reports, and your closeout report — with a Conventional Commits
     message (e.g. `docs(factory): close <task-slug> gate reports`).
     ```

  3. `README.md` (Factory conventions) — replace:

     ```text
     - Developers commit their ticket status and report with their work; the
       orchestrator commits the remaining `.factory/` artifacts (spec if still
       uncommitted, gate reports, closeout report) at task close.
     ```

     with:

     ```text
     - `.factory/` artifacts (tickets, spec, reports) are written in place — at
       the path the dispatch prompt gives, which in parallel-worktree mode is
       the main repo — and committed by the orchestrator at task close.
     ```

  Rejected alternative (for the record): keep self-describing branches by having the orchestrator seed `.factory/<task-slug>/` into each worktree (copy + a branch commit) before dispatch, so developers can commit ticket updates and reports with their work. That preserves habit-cli finding 2's rationale (reviewer reads the trail in-diff) at the cost of per-developer setup steps and seed commits on every parallel branch; this run showed the reviewer consumes the reports from `.factory/` directly, so the in-diff property bought nothing here. If the human prefers self-describing branches, that is the edit to make instead — one sentence in orchestrator.md step 4 / Herdr-control item 8.

- **Rationale**: codifies the flow the run actually used and that landed cleanly: one artifact location (no duplication across parallel branches), a complete trail at closeout (this run's closeout commit carried spec + tickets + all five reports), and the ticked acceptance boxes — the trail the previous retro cared most about — stay developer-owned. It removes a standing brief-vs-practice contradiction that has now forced two silent overrides in a row.

- **Risk**: medium — this deliberately walks back part of habit-cli finding 2 (applied 79b7aff): branches are no longer self-describing in isolation, and the trail lives only on `main` after closeout, so an abandoned parallel run leaves artifacts uncommitted in the main repo (visible via `git status`, recoverable). Sequential (no-worktree) runs lose nothing: the closeout commit behaves identically. Reversal: the three edits.

## Review — human decisions (2026-12-19)

- **Finding 1: APPLIED** (a52846e). CI-mirror step inserted into reviewer.md
  and renumbered. The reviewer's mypy-strict judgment call this run becomes
  standing gate scope; the "name what you skipped and why" clause keeps it
  honest.
- **Finding 2: APPLIED — option A (codify what the run proved)**, this
  commit. The walk-back of 79b7aff's self-describing-branch text is
  accepted: two consecutive runs dispatched around the developer default,
  and this run showed the reviewer consumes reports from `.factory/` on
  disk (it quoted the docs report's claim), so the in-diff property bought
  nothing. The seeding alternative stays documented in the finding as the
  human's escape hatch. The checkbox trail — the part of 79b7aff that
  earned its keep — is preserved: developers tick boxes in place.
- Review notes: (a) the run exercised the stable-branch rule cleanly —
  "the branch held at the pinned SHA for the whole round"; round ownership
  and the reroute milestone were never needed (no wedge, no mid-round
  edits). (b) The D10/D12 environment adaptations (worktree `PYTHONPATH=src`
  convention, prompt-based worktree placement) are project-local mechanics,
  recorded in the run reports; no brief change. (c) Template deviation: no
  "No-ops considered" section this spin — noted, not a rejection reason.

### 3. The frozen spec carried unmeasured arithmetic; dev-1 caught the miscount — low

- **Evidence**: the orchestrator self-authored the spec (workflow step 2 permits it) and froze derived numbers into the Testing Decisions without measuring them. The default-output claims were measured ("Verified against main @ 656c391: default output matches the issue's click output byte-for-byte; help column starts at 34…", spec.md Further Notes); the grown-column numbers were not:

  > **Deviation from the spec's grown-column number — pinned 37, not 42.** The spec's test list says `help_col_max=40` → "help column at 42"; its Further Notes describe the very-long term as "38 chars", which is a miscount: `--this-is-a-very-long-option TEXT` is 33 chars (28 + 1 + 4). `write_dl` grows the column to `min(longest_term, col_max) + spacing` — it does not pad to `col_max` — so with `col_max=40` the column is `33 + 2 = 35` wide and the absolute help column is `2 + 35 = 37`. The test pins the empirical 37. (reports/dev-1.md, decision 2)

  The reviewer independently confirmed ("Arithmetic independently verified… dev-1 is correct; no action", reports/reviewer.md, watch-item b) and the orchestrator recorded it as decision 11: "Spec miscount corrected by dev-1, accepted… spec amended in flight." The bundle's spec.md now carries the in-flight correction note — the contract was fixed downstream, by the developer.

  Cost assessment: one deviation-adjudication exchange. The system worked as designed — the developer pinned the empirically verified output, documented the deviation, the reviewer adjudicated. This finding targets the error source, not the catch.

- **Proposed change**: `roles/orchestrator.md` (workflow step 2) — replace:

  ```text
  2. **Spec (if non-trivial).** Ask `architect` for a spec, or write a short one
     yourself with `to-spec` once alignment is done.
  ```

  with:

  ```text
  2. **Spec (if non-trivial).** Ask `architect` for a spec, or write a short one
     yourself with `to-spec` once alignment is done. Numbers you did not
     measure are hypotheses: verify them against the baseline before
     freezing, or mark them for verification at implementation time — a
     frozen contract carries no unmeasured arithmetic.
  ```

  One edit covers both spec paths: the orchestrator owns the freeze whether it self-authored or the architect did. (The same sentence could go in roles/architect.md item 2, but that would duplicate the meaning — single source of truth says one place, the freeze owner.)

- **Rationale**: the grilling loop produced ten well-reasoned decisions; the only spec defect was a derived number nobody ran against the code. "Measure or mark" turns dev-1's catch from luck into process, and keeps the frozen contract honest about what is contract vs. what is hypothesis.

- **Risk**: low — one sentence of guidance; worst case, spec authors mark more numbers "verify at implementation", which is strictly safer than freezing them. Reversal: delete the two sentences.

### 4. Orchestrator brief item 8 is stale on two counts against what the run proved — low

- **Evidence**: roles/orchestrator.md (Controlling Herdr, item 8, current text):

  > 8. For parallel development, give each developer their own Git worktree:
  >    `herdr worktree create --branch factory/<task-slug> --no-focus`, then start or
  >    prompt the developer inside that workspace. Clean up with `worktree remove`
  >    only after the human confirms the work landed.

  Stale part (a) — "start or prompt the developer inside that workspace": the run discovered the start branch is roster-impossible (reports/orchestrator.md, decision 12): "pre-existing developer agents were prompted with absolute worktree paths + cwd discipline rather than relaunched inside the worktree workspaces (agent names are roster-bound)". The working pattern — prompt the existing agent with the absolute path + cwd discipline — is what roles/developer.md item 5 already anticipates ("If the orchestrator gives you a worktree… work only inside it"); the orchestrator brief should say what actually works.

  Stale part (b) — "only after the human confirms the work landed" contradicts the same brief's hard rule: "Landing is yours: with both gates green you merge, clean up worktrees, and delete merged branches." The run resolved it correctly — cleanup after a safe-merge check, no human in the loop (reports/orchestrator.md, Landing): "Cleanup after safe-merge check (`git branch --merged main`): worktrees wH / wJ removed via `herdr worktree remove`; branches `factory/issue-3933-help-width` and `factory/issue-3933-docs` deleted with `git branch -d` (safe delete; both fully merged)." But the wording invites the next orchestrator to either wait for a human (against the Decision policy) or clean up before verifying (against the safe-merge discipline).

- **Proposed change**: `roles/orchestrator.md` (Controlling Herdr, item 8) — replace:

  ```text
  8. For parallel development, give each developer their own Git worktree:
     `herdr worktree create --branch factory/<task-slug> --no-focus`, then start or
     prompt the developer inside that workspace. Clean up with `worktree remove`
     only after the human confirms the work landed.
  ```

  with:

  ```text
  8. For parallel development, give each developer their own Git worktree:
     `herdr worktree create --branch factory/<task-slug> --no-focus`, then
     prompt the existing developer agent with the absolute worktree path and
     cwd discipline — agent names are roster-bound to the team workspace, so
     there is no second instance to start there. Clean up with `worktree
     remove` once the work is verified landed (safe-merge check); landing is
     yours (Hard rules).
  ```

- **Rationale**: two wording fixes that align the brief with the run's demonstrated mechanics and with the brief's own hard rules; the next orchestrator gets the working pattern instead of re-deriving it.

- **Risk**: low — wording only. If Herdr ever allows per-workspace agent instances, the roster-bound clause goes stale; revisit then. Reversal: the two sentences.

### 5. A docs-role convention claim went unverified; the reviewer caught it — low

- **Evidence**: reports/docs.md, decision 5:

  > **Example conventions**: single-quoted strings, one blank line between top-level defs, `invoke(cli, [...])` positional-args form — all matching existing examples in this file.

  The reviewer disproved it with a count (reports/reviewer.md, finding 1):

  > `invoke(cli, ['greet', '--help'])` uses the positional-args form, but 13 of the 14 `invoke()` calls in this file use the keyword form `invoke(x, args=[...])` (the one positional precedent is line 385). The docs report's claim that the form "match[es] existing examples in this file" is inaccurate.

  The review layer worked — this became nit #1 and was folded into landing via TICKET-3. Note the docs agent verified behaviour properly (it ran the snippet, and its wording claims were "Verified against rendered output, not assumed"); the gap was specifically a claim about the file's existing conventions, which the brief's verification rules do not mention: "Verify every command and code snippet you write by running it" (What you do, item 2) and "Never document behaviour you haven't verified (run it, or cite the report that proves it)" (Hard rules). Cost: one nit; marginal, since TICKET-3 was already opening for nits #2–#3.

- **Proposed change**: `roles/docs.md` (Hard rules) — replace:

  ```text
  - Never document behaviour you haven't verified (run it, or cite the report
    that proves it).
  ```

  with:

  ```text
  - Never document behaviour you haven't verified (run it, or cite the report
    that proves it). The same bar covers convention claims: before writing
    "matches existing examples", grep the file and cite what you counted.
  ```

- **Rationale**: the existing rule's verification bar (run it / cite proof) extends naturally to conformance claims; the agent asserted "all matching" where 13 of 14 pointed the other way — a grep would have shown it. One sentence closes the gap at the source without touching the reviewer, which did its job.

- **Risk**: low — one sentence; worst case, slightly longer docs reports. Reversal: delete the second sentence.

### 6. The blueprint's `stage` field is used by the scripts but documented nowhere — low

- **Evidence** (repo state — no bundle quote; standing drift): factory.toml's `[[roles]]` comment block documents `id`, `title`, `brief`, `kind`, `args`, `skills` — but every role in the file also sets `stage =` (e.g. `stage = "build"`), and the parser passes it through (`scripts/lib/factory-config.py`: `"stage": raw.get("stage", "")`) into the sidebar token (`scripts/factory-up.sh`: `hr::report_tokens "$pane" "$id" "$stage"`). The README's Herdr-mapping table even advertises it ("Sidebar tokens | `role` / `stage` reported via `pane report-metadata`"), yet neither the factory.toml comment nor the README's Configuration section lists `stage` as a field. No observed cost this run (tokens worked); the risk is a blueprint editor adding a role strictly per the documented fields and getting an empty stage token.

- **Proposed change**: two one-line edits.

  1. `factory.toml` — in the `[[roles]]` comment block, after the `brief` line, add:

     ```text
     # stage  : pipeline stage label for the sidebar token (free text;
     #          existing values: control, design, build, review, verify, document)
     ```

  2. `README.md` (Configuration) — in the `[[roles]]` bullet, add `stage` to the field list: "…optional `args` passed to the agent executable, `skills` (…), and `stage` (sidebar-token label)".

- **Rationale**: documents a field the scripts consume; keeps the blueprint self-describing for the next editor.

- **Risk**: negligible. Reversal: the two lines.

## No-ops considered

- **Version stamps in report headers.** 5/5 compliance this run: all five reports carry "Factory: 881473e" (orchestrator, dev-1, docs, reviewer, qa). The habit-cli retro's revisit condition ("if a future run under the current rule misses the stamp") did not fire. No change — the rule stays as is.
- **Dispatch the architect for every non-trivial spec.** The orchestrator self-authored again (step 2 permits it) with a full grilling record (Q1–Q10) that reviewer and QA consumed without friction. The habit-cli retro explicitly rejected this candidate; this run's only spec defect is addressed by finding 3's measure-or-mark rule, not by adding a hand-off. No change.
- **Round-ownership + stable-branch rules.** Worked exactly as designed: the round pinned `4854921` and held; the reviewer re-checked branch stability at round end; QA ran pre/post SHA checks; the prose-only amendment (TICKET-3, `0e83157`) was dispatched after the round closed and delta-verified (full suite + ruff) before landing. No change.
- **Environment-fact discovery before parallel dispatch** (the venv `click.pth` pointing at the main repo's `src/`; the `PYTHONPATH=src` worktree convention). The orchestrator discovered it during alignment (spec Q10 / Further Notes) and codified it into the spec both developers consumed. Dispatch guidance already says "Prompt each developer with: the ticket file path, the spec path, and any constraints", and the facts are project-specific — a brief rule would be sediment. No change.
- **Task-text environment claims** (task text said Python 3.15.3 in `.venv`; actual 3.12.8). The orchestrator verified, proceeded on the binding constraint (`requires-python >= 3.11`), and recorded the observation for the human. Correct behaviour; no factory change.
- **QA degenerate-value probes vs. the frozen Q6** (`help_col_spacing=0`, negative `col_max`). Project-specific observations, correctly recorded as observations against the frozen decision ("no new validation"). No factory change.
- **Docs validation against dev-1's uncommitted WIP.** Explicitly allowed by TICKET-2's constraint ("you may run the snippet against it read-only via `PYTHONPATH=<dev-1-worktree>/src`"), and the reviewer re-validated the docs example against the integrated tree. Worked; no change.
- **Reviewer observation #4** (`write_dl` annotation widening → strict-mypy override warning for third-party subclasses). Correctly classified as an observation under the 9.0.0 major-version umbrella, project-specific. No factory change.
- **Empty `config/` directory at the repo root.** Still empty; git does not track empty directories; the habit-cli no-op stands. No action.
