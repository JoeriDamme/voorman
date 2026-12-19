# Retro — the factory's improvement loop

Runs are the factory's test suite; retros are the patch loop. Every run leaves
raw material behind: role reports (especially the orchestrator's *Process
notes / lessons*), tickets, the spec, and the task's git history. The retro
turns that material into brief improvements.

The loop is deliberately half-automatic: **analysis is delegated, applying
stays human-reviewed.** The briefs and scripts are this factory's source code;
they change through review like everything else.

## The loop

1. **Run.** A factory task completes in a project; its `.factory/<task-slug>/`
   artifacts and git history hold the evidence.
2. **Bundle.** `scripts/factory-retro.sh <project-dir> <task-slug>` copies the
   run's evidence into `retro/inbox/<date>-<task-slug>/` (plus a git-log
   excerpt) and dispatches the `retro` agent in the separate `factory-retro`
   workspace. `--no-agent` builds the bundle only and prints the prompt;
   `--kind` overrides the agent kind.
3. **Propose.** The retro agent follows Matt Pocock's `retro` skill — adapted:
   the environment under review is *this repo* (briefs, scripts, blueprint),
   not a product codebase — and writes
   `retro/proposals/<date>-<task-slug>.md`. Proposals only; it never edits or
   commits.
4. **Apply.** A human reviews the proposal and accepts or rejects each finding.
   Accepted changes are applied to briefs/scripts (by hand, or via an agent
   session told to "apply proposal <path>"), committed here with a
   Conventional Commits message, and the proposal's `Status:` line is updated.
5. **Repeat.** The next run gets the improved briefs (agents read briefs only
   at startup — re-provision with `factory-down` + `factory-up`); new friction
   comes back around at step 1.

## Layout

- `retro/inbox/<date>-<slug>/` — evidence bundles. Ephemeral inputs; the
  canonical copies live in the project repo. Gitignored here.
- `retro/proposals/<date>-<slug>.md` — proposals, kept after applying as the
  record of what changed and why.

## Proposal template

```markdown
# Retro proposal — <task-slug> (<date>)

Run: <task-slug> · Project: <project-dir> · Evidence: retro/inbox/<bundle>/
Factory version at run: <from the closeout report header, else unknown>
Status: proposed

## Findings (severity order)

### 1. <title> — high | medium | low

- **Evidence**: <quote or reference from the bundle>
- **Proposed change**: `<file>` — <exact edit: current text → new text, or the new section>
- **Rationale**: <why the next run improves>
- **Risk**: <what could break; how it is reversed>

## No-ops considered

- <candidate rejected, with reason — keeps briefs lean>
```

Update `Status:` to `applied <commit> (<date>)` or `rejected` when the review
is done.

## Apply policy

- **Never auto-applied.** A proposal is a proposal; the factory repo changes
  through the same review discipline it enforces on projects.
- Apply findings one at a time where they interact; after script changes run
  `scripts/factory-up.sh --dry-run` to revalidate.
- Proposals may overlap: dedupe against recent proposals before applying.
