# Retro proposal — create-a-realistic-interactive-3 (20261222)

Run: create-a-realistic-interactive-3 · Project: /Users/joeridamme/Developer/personal/random/horse · Evidence: the project's `.factory/create-a-realistic-interactive-3/` artifacts (alignment, spec, decisions, six role reports) + the horse source itself · analyzed interactively with the human, who reviewed each direction before applying
Factory version at run: 27c04ea (closeout report header)
Status: applied (2026-12-23) — findings 1–3 applied, finding 4 deferred

Outcome: the run shipped a well-engineered procedural 3D horse — 4 units (issues #1–#4, PRs #5–#8 merged), 113 vitest tests, typecheck and build green on `main`, integration pass 45/45, reviewer APPROVE everywhere, QA catching a real overlap defect (control panel covering the horse under 640px) in round 2. The gates worked. The gap was **direction and timing on the subjective axis**: the human asked for a *realistic* horse; alignment autonomously redefined "realistic" as "believable procedural" before any pixels existed, capping the look at primitive craft (the spec itself says so, §5.2), and the 16 human-eyes checklist items that could judge the look stayed pending through closeout. The human saw the horse for the first time after everything was merged — and was not satisfied with its looks.

## Findings (severity order)

### 1. Alignment redefined the task's core quality framing without the human — high

- **Evidence**: alignment.md Q1 weighed (a) a GLTF asset — "most photoreal, but opaque binary, license/provenance risk, network dependency, unverifiable by QA" — against (b) a procedural horse in code, and chose (b) with the rationale that "Make no mistakes" favors work whose every byte lives in the repo. The spec then codified the ceiling: §5.2 "Overlapping scaled primitives with the same coat material read as one mass at this fidelity"; `src/horse/meshes.ts` (480 lines, ~60 anatomical constants) is Lathe/Extrude/tapered-primitive craft. Every downstream unit built well — on a reading of "realistic" the human never gave.
- **Proposed change**: `roles/orchestrator.md` — Align step 1: when alignment has to redefine the task's core quality framing to be executable (a quality adjective read narrower than it looks, a scope word silently narrowed), that redefinition is direction-level: notify the human now — the reading, the alternative set aside, the reversal path — and keep building on the reading. The Decision policy stays intact: notify, never block.
- **Rationale**: the autonomy contract governs execution, not the meaning of the task. An hour-zero notification costs one message; the same mismatch discovered after a 3-unit build costs the build.
- **Risk**: low — the notification is one line and the build never waits on it; a human who disagrees still has the override path. Reversal: delete the sentence.

### 2. Subjective checklists stayed pending through closeout — high

- **Evidence**: qa.md (83 kB) recorded 16 human-eyes items across three milestone rounds (E1–E6 at M2, F1–F5 at M3, G1–G5 at M4) — daylight feel, silhouette believability, tap feel — each "recorded pending, never faked". The run closed with all 16 open; the closeout notification was generic. The first human look at the horse happened after the last merge — too late to redirect the units that had already built on the reading (U3/U4).
- **Proposed change**: `roles/qa.md` — pending human-eyes items travel with the verdict: count + location flagged to the orchestrator in the round report and the chat reply. `roles/orchestrator.md` — Decompose step 3 names the first visual milestone of an eye-judged task a **look-check**; Gate step 6 gains a **Look-checkpoints** bullet (surface it when the milestone merges — what to look at, how to see it, the reversal path); GitHub-loop close-out foregrounds pending items in the notification.
- **Rationale**: those checklist items are the only verification those criteria ever get. Letting them die in a report appendix — or surfacing them only after the fact — converts a 2-minute human look into a wasted build.
- **Risk**: low — one notification line per milestone; the build proceeds on the reading unless the human objects (no new blocking). Reversal: delete the bullets.

### 3. No look-prototype before decomposition on a visual task — medium

- **Evidence**: the architect's validation prototype de-risked the *test seam* (headless rig vs `@types/three`) — real prototype discipline — but the *look* first existed at M2, after the decomposition was fixed and units were queued behind it. Nothing in the brief asked for the look to be in human eyes before the spec was carved.
- **Proposed change**: `roles/architect.md` — Prototypes item 5: for tasks whose core quality is judged by human eyes, build a quick look-prototype first (the candidate look: geometry, materials, light — enough to judge the silhouette, not a finished app), get the human's eyes on it before the decomposition, and treat their verdict as binding on the spec's quality bar.
- **Rationale**: a misread of a visual quality at hour zero costs one throwaway prototype; the same misread discovered after the full build costs the full build. Code and tests cannot carry a holistic "does it read as realistic?" verdict — eyes can.
- **Risk**: low — scratch-directory throwaway, the shape the prototype rule already has. Reversal: delete the sentences.

### 4. QA rebuilt CDP probe tooling per round — low, deferred

- **Evidence**: qa.md shows 20+ probe scripts built across rounds, including mid-round fixes of probe defects (`diag-m4a…e` series). Each milestone round reinvented screenshot + pixel-band harnesses from scratch.
- **Proposed change**: none yet. A reusable visual-probe harness in the factory repo (screenshot → pixel/geometry assertions *in the script*, never images into context — silhouette coverage, colored regions, rendered proportion bands) would save per-run work and widen what code-only agents can assert about a render. It is a real investment; defer until a second run shows the same cost.
- **Risk**: n/a (deferred). Revisit after the asset-based horse run, which will exercise the same probe shape.

## No-ops considered

- **Lifting the no-image rule for agents**: rejected as a first move — the rule was born from a real wedge incident (tetris U5: an image-read error at ~136 ms per turn wedged the loop until the process died). The look-check routes the eye-judgment through the human, who is the gold standard for subjective adjectives anyway. Revisit if vision-capable agents prove reliable in a harness.
- **More procedure craft (subdivision, texture detail) as the fix for "realistic"**: rejected — primitives will rarely satisfy "realistic"; the spec's own §5.2 says so. The product-side answer is the asset swap, filed as a follow-up task (`.factory/task.md` in the horse repo): ADR 0001 designed the `createHorse()` seam for exactly this reversal.
- **Per-round probe-harness investment now**: deferred (finding 4) — one run's cost is not yet a pattern.