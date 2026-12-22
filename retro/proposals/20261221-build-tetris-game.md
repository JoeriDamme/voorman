# Retro proposal — build-tetris-game (20261221)

Run: build-tetris-game · Project: /Users/joeridamme/Developer/personal/random/tetrisv2 · Evidence: the project's `.factory/build-tetris-game/` artifacts + the Herdr server log (no `retro/inbox` bundle — the analysis was done interactively with the human, who reviewed each direction before applying)
Factory version at run: 5210964 (closeout report header)
Status: applied (2026-12-22) — all five findings applied

Outcome: the run shipped a complete, tested browser Tetris (7/7 issues closed, PRs #8–#14 merged, 142/142 tests, 63/63 manual QA checks) in **3h12m wall clock** (factory-up 16:57 → closeout 20:09 CET). The findings below are speed levers: where the wall clock went, and what the next run should do differently. Code-production speed was never the bottleneck (dev-2 delivered U5 "in under two minutes" after the wedge recovery); gate rounds, unit count, and QA's per-seam rounds were.

## Findings (severity order)

### 1. Gate rounds dominate wall clock; nothing makes the developer prove checks before the PR — high

- **Evidence**: git-log timestamps beside the closeout gate column: U2, U4 and U6 each needed a second round after CHANGES_REQUESTED (closeout table: "green (2 …)"), and each delta ride costs ~15–25 min (reviewer + QA + routing + verification + wait polling). The human also pushed two fixes directly (U2 `f0590b4`, U6 `3dc4c86`) instead of waiting for agent deltas — wall-clock wait, not agent time. The developer brief said only "Green locally before you report done" — no evidence artifact for the gate to check.
- **Proposed change**: `roles/developer.md` — item 6 becomes a pre-PR checklist (suite, typecheck, lint, build — all green before the PR, re-run after every fix push) with one evidence line (`Checks: tests 142/142 · typecheck ✓ · lint ✓ · build ✓`) in the PR body and report; a new GitHub-mode bullet puts that line in the PR body; `roles/reviewer.md` — GitHub-mode item 1 reads the evidence line first: missing or red is a finding, bounce early.
- **Rationale**: a gate round caused by a check the developer could have run themselves is pure waste; the evidence line makes "did you run your checks?" answerable without a deep review. Every avoided delta ride saves ~15–25 min.
- **Risk**: low — the checklist restates what the developer brief already required; the evidence line adds one PR-body line. Reversal: delete the bullet + item-6 sentence.

### 2. Seven units for a 4.4 kB game — decomposition has no size heuristic — high

- **Evidence**: the task yielded 7 units (issues #1–#7, PRs #8–#14) for a game whose production bundle is 11.2 kB / 4.4 kB gzipped. Each unit = its own issue + PR + gate cycles. Phase table from the closeout: U4∥U6 alone took 79 min; the unit count multiplied the gate overhead even where parallelism helped.
- **Proposed change**: `roles/orchestrator.md` — Decompose step 3 gains a **unit count** call: units are behavior seams, not files or tickets; fold scaffolding/mechanical work into the first behavior unit unless it genuinely blocks parallel work; batch trivial tickets; a simple self-contained task lands in 2–4 units; parallelism is a reason to split, not a goal. Cross-referenced from the GitHub loop step 1.
- **Rationale**: gate overhead is per-unit; halving the units roughly halves the issue/PR/gate cycles. The tetris shape (scaffold + core data + engine + presentation + input + shell + docs) compresses naturally to scaffold/core/shell/hardening.
- **Risk**: medium — fewer units means less parallelism; the heuristic keeps parallelism as an explicit reason to split, so genuinely parallel work still splits. Reversal: delete the call.

### 3. QA re-verifies per implementation seam what reviewer + CI already proved — medium

- **Evidence**: of the 7 QA rounds, only U7 (63/63 manual + live CDP playback) and U2 (the F2 core-purity advice that held for all later units) produced unique value; U1 (scaffold — no behavior) and U5 (DOM path already deferred to U7 by the spec) were suite re-runs the reviewer's diff pass + per-PR CI already covered. ~30–45 min of the wall clock.
- **Proposed change**: `roles/orchestrator.md` — tickets carry a `qa: full | suite` risk tag (Decompose step 3 + Ticket file format); per-unit QA prompts only for `full`; milestone QA verifies behavior slices on merged state (step 6 + GitHub loop steps 3/4/6). `roles/qa.md` — two kinds of work (unit rounds, milestone rounds), milestone item, GitHub-mode adjustments. `roles/architect.md` — specs mark behavior-carrying vs mechanical seams.
- **Rationale**: the reviewer guards the diff (per unit, cheap, early); QA guards the behavior (per slice, deeper). Implementation seams are not behavior boundaries — "input → engine → render works as one" is what QA should verify, at milestone boundaries.
- **Risk**: medium — late discovery: a bug in a `suite` unit surfaces at the next milestone instead of its own round. Mitigations in the brief: risk-based tagging keeps fundamentals `full` (the tetris F2 class stays caught), reviewer + dev-TDD + per-PR CI are the early line, milestone rounds run between merges. Reversal: drop the tag, restore per-unit QA.

### 4. No fast lane for low-risk tasks — medium

- **Evidence**: the tetris task ran the full standard machinery (two reviewers, per-unit QA, two delta rides) for a self-contained browser game in a fresh repo with a green suite.
- **Proposed change**: `roles/orchestrator.md` — Decompose step 3 gains a **lane** call: fast lane when ≤ 2 units, no open design questions, green suite, no new cross-cutting subsystem; one developer, gates = reviewer + CI + pre-PR checks, no per-unit QA, final integration pass; escalation back to standard on design findings or red integration.
- **Rationale**: for genuinely simple tasks the standard machinery is mostly overhead; the fast lane keeps every guarantee that matters (review, CI, integrated verification) and drops only the per-unit QA rides.
- **Risk**: medium — a misjudged fast lane ships less-verified work; the criteria are conjunctive and the escalation path is explicit. Reversal: delete the call.

### 5. An image read wedged dev-2 mid-unit (U5); no rule against binary reads — low

- **Evidence**: server log 18:32Z: `agent.prompt` error + 2× `agent.get` errors on dev-2; the process (pgid 30340) was replaced 19:33 local (PID 82351). dev-2.md/orchestrator.md document the U5 incident: an image-read error at ~136 ms per turn wedged the loop until the process died; uncommitted work was recovered from the worktree. ~10–15 min of pure loss; recovery worked, the reports were honest.
- **Proposed change**: `roles/developer.md` — hard rule: never read image/binary files straight into context; inspect via CLI tools or have a human describe; a read that errors goes to the orchestrator, never a retry loop.
- **Rationale**: the wedge class is preventable at the source; the rule is one line and costs nothing when no images are involved.
- **Risk**: low — an agent that genuinely needs to see an image loses that ability; CLI inspection + human description cover the realistic cases. Reversal: delete the rule.

## No-ops considered

- **Settle delay (~1 s) after pane placement in `factory-up.sh`**: the 15:57:55Z start burst (23 pane-busy rejections among 31 `agent.start` calls) converged via CLI retries — all 8 agents live within ~1.5 s, zero script retries fired. Log noise only; deferred until it could mask a real failure.
- **Per-project agent names**: out of scope — the one-factory-one-project guards (5210964) already cover the collision class that motivated it.
- **Fast lane as a `factory.toml` flag**: rejected — the lane is a per-task judgement (Decompose step 3), not a blueprint property; a flag would force the choice at provisioning time, before the task is known.