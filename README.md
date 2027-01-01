# voorman

**Voorman** (Dutch for *foreman*) turns [Herdr](https://herdr.dev) into a
software factory: a standing team of coding agents, each with a
development-team role, provisioned from a single blueprint and coordinated by
a foreman agent.

```
                        ┌──────────────────────────────┐
   you ── task ───────► │  orchestrator (foreman agent) │  knows Herdr via the
                        │  decompose → delegate →       │  official herdr skill
                        │  wait → gate → report         │
                        └──────┬───────────────────────┘
        herdr agent prompt/wait│read/send-keys
        ┌──────────┬───────────┼───────────┬─────────┬──────────┐
   architect    dev-1       dev-2      reviewer  reviewer-2   qa       docs
```

The foreman does not write code. It turns tasks into a ticket graph, delegates
to specialists in sibling panes, gates their work (review + QA), and reports
back. Engineering discipline comes from
[Matt Pocock's skills](https://github.com/mattpocock/skills); Herdr control
comes from [Herdr's agent skill](https://herdr.dev/tui/docs/agent-skill/).

## New to Herdr?

Voorman runs inside [Herdr](https://herdr.dev), a mouse-first terminal
workspace manager for coding agents. If you've never used it, install and
start it once:

```bash
curl -fsSL https://herdr.dev/install.sh | sh   # or: brew install herdr
cd ~/code/my-project && herdr                  # TUI opens, workspace created
```

Four facts cover the rest:

- **Mouse-first**: click panes and tabs, right-click for menus — no
  keybindings required.
- A **pane** is a terminal inside the TUI — that's where you type `cd` and
  commands; the quick start below resolves your project from the pane you
  invoke actions from.
- Panes keep running when you close the terminal: detach with `prefix+q`
  (`ctrl+b`, then `q`), reattach with `herdr`. `prefix+?` lists every live
  binding.
- Herdr **detects coding agents** in panes and shows their state in the
  sidebar — the team's progress is visible at a glance (see
  [Sidebar and toasts](#sidebar-and-toasts)).

The integrations Herdr's onboarding offers along the way are optional —
opencode's, for instance, wants the agent to have run once first. The
factory works on screen detection alone.

Herdr running? Continue below — the
[docs](https://herdr.dev/tui/docs/) go deeper on everything above.

## Quick start

**As a Herdr plugin** — from `cd` to dispatched in one command:

```bash
herdr plugin install JoeriDamme/voorman   # once per machine
```

In a Herdr pane (the terminal inside the TUI), `cd` into your project,
write the task, and start everything:

```bash
mkdir -p .factory
echo "Add rate limiting to the API" > .factory/task.md
herdr plugin action invoke voorman.team.factory-start
```

`factory-start` checks the setup, installs missing skills, provisions the
team, and dispatches the task. No task yet? Run `factory-start` anyway —
the team comes up and a **kickoff session** opens: the foreman reconnoiters
the project and grills you into a concrete first task, then dispatches on
your yes. Prefer to write tasks yourself? Drop `.factory/task.md` into the
repo and invoke `factory-task` (or press `prefix+t`).

The foreman takes it from there: decompose, delegate, gate, report. Watch the
sidebar for the phase and milestone toasts, or ask for the table:
`herdr plugin action invoke voorman.team.factory-status`.

- **First time on this machine?** `factory-start` already fixes what it
  can (skills); [Prerequisites](#prerequisites) lists the rest. Inspect
  first with `herdr plugin action invoke voorman.team.factory-doctor`
  (check, with fix hints per gap) or `…voorman.team.factory-setup` (fix).
- **Prefer keystrokes?** Merge `config/keys-snippet.toml` into your Herdr
  config once (see [Herdr plugin](#herdr-plugin)): `prefix+u` provisions,
  `prefix+t` dispatches, `prefix+g` opens a kickoff session, `prefix+i`
  reports status.

## How it maps to Herdr

| Herdr concept | Factory use |
| --- | --- |
| Workspace | One per target project (`factory-up.sh <project-dir>`) |
| Tab `team` | The orchestrator alone — the pane you watch (default `layout.mode = "tabs"`) |
| Tabs | One per role (`architect`, `dev-1`, …): the tab bar is the roster overview; columns mode lays the roster out in panes instead |
| Panes | One per role — a full tab in tabs mode, columns from `factory.toml` in columns mode |
| Agents | Named per role (`orchestrator`, `dev-1`, …) — addressable by name. Herdr names are unique per server, so one factory runs at a time (factory-up refuses a second one loudly) |
| Sidebar tokens | `$role`/`$stage` per pane, `$task`/`$phase` per workspace — layout in `config/sidebar-snippet.toml` |
| Worktrees | Created by the foreman for parallel developers (phase 3+) |

## Prerequisites

The harness layer is yours to install: **Herdr** (≥ 0.9, with a running
server) and at least one coding agent CLI (default kind `opencode` — see
[Harness support](#harness-support)) — each via its official docs
([herdr.dev](https://herdr.dev), [opencode.ai](https://opencode.ai)).
Voorman adds a small layer on top:

- **jq**, **python3 ≥ 3.11** (TOML parsing), **bash ≥ 3.2** (macOS system
  bash works).
- **Node.js ≥ 22.20** — only to *install* the skills below (the skills
  CLI requires it; distro defaults like Debian bookworm's Node 18 are
  too old). Already-installed skills never need Node.
- Skills (see below).

Uncertain? `scripts/factory-doctor.sh` (or the `factory-doctor` plugin
action) checks every prerequisite above and prints a fix hint per gap;
`factory-setup` (or `scripts/factory-setup.sh`) installs what it can fix
by itself.

## Harness support

`defaults.agent_kind` in `factory.toml` picks the harness for every role
(Herdr supports 24: pi, claude, codex, gemini, cursor, devin, agy, cline,
omp, mastracode, opencode, copilot, kimi, kiro, droid, amp, grok, hermes,
kilo, qodercli, qwen, letta, maki, muse), with per-role `kind` overrides
and `args` for executable-specific flags. The factory layer is
harness-agnostic by design: briefs are plain markdown, the herdr skill
ships with the Herdr binary, and verification is artifact-first — reports
and git history are truth, pane renders are hints, which absorbs
harness-specific state-detection quirks.

**Verified end-to-end: opencode** — the reference harness (several full
task runs plus a fresh-container validation, 2026-12-19). Other kinds are
supported by design but not verified; harness-specific surprises are
retro material. Skill discovery resolves per kind: most harnesses read
the universal `~/.agents/skills/` directory, claude reads
`~/.claude/skills/` and hermes `~/.hermes/skills/` — `factory-setup`
installs into the right one for your configured kind (kinds unknown to
the skills CLI fall back to the universal directory).

## Skill setup

Two skill sources power the team. The one-time global install is a single
command — `factory-setup` installs exactly what is missing (it needs
Node.js ≥ 22.20 on the install path, and prints fix hints for anything it
cannot do itself):

```bash
herdr plugin action invoke voorman.team.factory-setup   # or: scripts/factory-setup.sh
```

Prefer the manual route? A **global** install (the cross-agent
`~/.agents/skills/` directory) is recommended, so every agent kind sees
the skills in every project; a per-project copy works too (editable,
versioned with the project):

```bash
# Global: one copy, visible to every agent in every project
npx skills add mattpocock/skills -g
npx skills add herdrdev/herdr --skill herdr -g

# Or per project (run inside the target project):
npx skills add mattpocock/skills
```

Role → skill mapping (declared per role in `factory.toml`):

| Role | Skills |
| --- | --- |
| orchestrator | to-tickets, wayfinder, implement-spec, handoff, grilling |
| architect | grill-with-docs, to-spec, codebase-design, domain-modeling, improve-codebase-architecture, prototype |
| dev-1 / dev-2 | tdd, diagnosing-bugs, implement |
| reviewer / reviewer-2 | code-review, pr |
| qa | tdd, diagnosing-bugs, wizard |
| docs | writing-for-agents, grill-with-docs |

Role briefs tell agents to **read the SKILL.md and follow it themselves** —
user-invoked slash commands are not required; the agent executes the process.

## Quick start from the repo

For developing Voorman itself, or when you prefer plain scripts over the
plugin surface:

```bash
# 1. Provision the factory in a project (fresh workspace = canonical layout):
scripts/factory-up.sh ~/code/my-project

# 2. Give it work — one command, no attach ritual:
scripts/factory-task.sh ~/code/my-project "Add rate limiting to the API"
#    Long/multiline tasks: --task-file task.md; follow along with --watch.
#    (Manual alternative: herdr agent attach orchestrator, then paste.)

# 3. Check on the team:
scripts/factory-status.sh

# 4. Tear down when done (confirms first):
scripts/factory-down.sh my-project
```

`factory-up.sh` is idempotent and never skips a role: re-running reuses live
agents **within the project's workspace** (a bare name lookup can resolve to
another factory's team — Herdr names are per server — so reuse and every
dispatch resolve through the workspace), and every missing role gets a pane.
Agent starts run in parallel (one background job per role), so the roster
comes up in roughly the time of a single start. In tabs mode each role also
owns a tab; in columns mode free shell panes of the team tab are filled
first, and when the tab can't host the roster and nothing live would be lost
(and the tab is provably the factory's — `team` label or roster-labeled
panes), it is rebuilt with the canonical layout; otherwise new panes are
split in (hybrid layout — tear down and re-up for pristine).

Options: `--dry-run` (print the plan, change nothing, works offline),
`--no-briefs` (start agents without their first prompt), `--label L`
(override workspace label), `--with R,R` (also start on-demand roles),
`--fresh` (replace the live agents by new ones).

## Herdr plugin

This repo doubles as a Herdr plugin (`herdr-plugin.toml`): the factory
scripts exposed as plugin actions — installable, keybindable, and
runnable without cloning or remembering script paths.

**Development (local link):**

```bash
herdr plugin link "$(pwd)"                                  # register this checkout
herdr plugin action list --plugin voorman.team
herdr plugin action invoke voorman.team.factory-status
herdr plugin log list --plugin voorman.team       # action output lands here
```

**Install from GitHub** (the repo is public and carries the `herdr-plugin`
topic, so it is listed on the [marketplace](https://herdr.dev/plugins/)):

```bash
herdr plugin install JoeriDamme/voorman
```

**Actions** (output and exit codes go to the plugin log):

| Action | Wraps | Extra input (config dir) |
|---|---|---|
| `factory-start` | doctor + `factory-setup.sh` + `factory-up.sh` + `factory-task.sh` (or `factory-kickoff.sh` when no task is found) | task text: `.factory/task.md` in the project (preferred) or `task.md` in the config dir; `kickoff = off` disables the auto session |
| `factory-up` | `factory-up.sh <project>` | — |
| `factory-down` | `factory-down.sh <label> --group --yes` | — |
| `factory-task` | `factory-task.sh <project> --task-file …` | task text: `.factory/task.md` in the project (preferred) or `task.md` in the config dir; optional `task-slug` |
| `factory-kickoff` | doctor + `factory-setup.sh` + `factory-up.sh` + `factory-kickoff.sh` | — |
| `factory-status` | `factory-status.sh [label]` | — (works without a project) |
| `factory-resume` | `factory-resume.sh <project>` | — (resume after a restart; the script takes `--dry-run`) |
| `factory-retro` | `factory-retro.sh <project> <slug>` | optional `retro-slug` (default: newest `.factory/` dir) |
| `factory-doctor` | `factory-doctor.sh` | — (checks deps, server, skills, blueprint, factory state) |
| `factory-setup` | `factory-setup.sh` | — (installs missing skills; hints for the rest) |

**Project resolution.** Actions take no CLI arguments. The target project
comes from, in order: (1) the `project` file in the plugin config dir
(`herdr plugin config-dir voorman.team`), (2) the invoking
pane's cwd (`focused_pane_cwd`) — so *cd into the project, press the
binding* works with zero configuration. The config file wins when both
exist; which source was used is echoed into the log.

One caveat on (2): a pane's cwd is only as fresh as its shell
integration — a bare shell that never reports `cd` keeps announcing its
startup directory. When that resolves to your home directory, actions
refuse it with a warning instead of provisioning `$HOME`; pin the project
with (1) in that case.

**Keybindings.** Plugins can't force bindings: merge
`config/keys-snippet.toml` into your Herdr config
(`~/.config/herdr/config.toml`) and adjust the chords if they collide.

## Sidebar and toasts

The factory reports live state as Herdr metadata tokens, so the sidebar can
show the team without asking: `$role`/`$stage` per pane (reported at
provisioning), `$task`/`$phase` per workspace (`factory-task.sh` reports the
slug + `intake` at dispatch; `factory-kickoff.sh` reports `kickoff` and
clears the task token; the foreman moves the phase at each milestone
via `scripts/factory-stage.sh <project> <phase>` — `build`, `gate`, `closed`).
The same moments start and stop the clock (see "Measuring and speed").

To render them, merge `config/sidebar-snippet.toml` into your Herdr config
and run `herdr server reload-config` — sidebar layouts are client-local
config. Unreported tokens disappear from their rows, so the layouts stay
clean outside factory work. The snippet also enables in-app toasts for the
foreman's milestone notifications (Herdr default: off) and carries an
optional `tab_bar_right` attention indicator:
`scripts/factory-attention.sh` prints `factory: N blocked` only while a
roster agent waits for input, and nothing otherwise (empty output hides the
entry).

## Configuration: `factory.toml`

- `[factory]` — name, `workspace_label` (`{project}` = target dir basename),
  `tab_label`.
- `[defaults] agent_kind` — default coding agent for all roles.
- `[[roles]]` — `id` (Herdr agent name, `[a-z][a-z0-9_-]{0,31}`), `title`,
  `brief` (markdown file sent as first prompt), optional `kind` override,
  optional `args` passed to the agent executable, optional
  `start = "on-demand"` (not started until `factory-up.sh --with <id>`),
  `skills` (documentation of which Matt Pocock skills the role uses).
- `[layout] mode` — `"tabs"` (default) or `"columns"`. Tabs: the `team` tab
  hosts the orchestrator alone and every other role gets a tab labeled with
  its role id — the tab bar is the roster overview and you watch one calm
  control room. Columns: the classic grid, below.
- `[layout] columns` — column order left→right; the first role of the first
  column gets the root pane (in tabs mode: the team tab, and the column order
  defines the tab order — the key may be omitted in tabs mode, then the
  roster declaration order is the tab order). Roles within a column stack
  downward. Optional `column_ratios` sizes the right-splits (columns mode).
  Optional `row_weights` (role-id → number, default 1) sizes the downward
  splits so final heights are proportional to the weights — without it the
  stack halves at every step (last role: 1/8 of the column) and a cramped
  pane reads as wedged.

Role behavior lives in `roles/*.md` — edit briefs to change how a role works;
no script changes needed.

## Factory conventions

- `.factory/<task-slug>/tickets/TICKET-<n>.md` — the task graph (status,
  assigned, blocking edges). Local-file tracker; no external service needed.
- `.factory/<task-slug>/reports/<role>.md` — per-work-unit reports; chat
  replies carry one-line pointers to these files.
- `.factory/kickoff-<date>.md` — kickoff-session records (questions,
  answers, outcome) for tasks born in conversation rather than dispatched;
  one file per day, sessions append.
- Parallel development happens in Git worktrees the foreman creates
  (`herdr worktree create`), one per developer.
- Commits follow [Conventional Commits](https://www.conventionalcommits.org/):
  imperative subject ≤72 chars, body explains WHY then WHAT, ticket refs in a
  `Refs:` footer. The full rules live in the role briefs.
- `.factory/` artifacts (tickets, spec, reports) are written in place — at
  the path the dispatch prompt gives, which in parallel-worktree mode is
  the main repo — and committed by the orchestrator at task close.
- Before committing brief or script changes, run `scripts/check.sh`
  (syntax + blueprint validation; shellcheck when installed).
- **Autonomy:** the factory runs unattended as often as attended. Agents never
  block on a human question — they decide with their best judgement, document
  the decision (question, options, rationale, reversal path) in spec/tickets/
  reports marked `autonomous`, and continue. Only hard stops (irreversible
  actions, credentials, money, external side effects) pause — and those are
  parked and documented, never hung on.
- **Look-checks for visual quality:** autonomy governs execution, not what a
  task *means*. When alignment has to redefine a task's core quality framing
  to be executable ("realistic" read as believable procedural), the foreman
  notifies the human at alignment time and keeps building on that reading.
  Visual tasks get an architect **look-prototype** before decomposition, the
  first visual milestone is a **look-check** the foreman surfaces, and
  pending human-eyes items travel with QA's verdict and the close-out
  notification — never left to die in a report appendix.
- **How much is checked follows risk.** The foreman tags each ticket:

  | `risk:` | What | Review | QA |
  | --- | --- | --- | --- |
  | `small` | a text, a look, scaffolding, docs | one reviewer | none |
  | `normal` | behavior someone observes | one reviewer | yes |
  | `high` | can lose data, credentials, security, updates | both reviewers | yes |

  QA runs once per task, at the end, on the joined result, and prepares while
  the developers still build. A reviewer gets 8 minutes, QA 10; what they did
  not reach is in the report under "Not checked". Only a finding with real
  consequences (a `BLOCKER`) holds a task, the rest goes on a "Later" list.
  After a fix only the fix is checked again. Never skipped: the full suite,
  linters and type checks on the final head, and at least one review.
- **Project rules win:** put other sizes or limits in `.factory/rules.md`. The
  foreman reads it first, and follows it where it differs.
- **Landing:** with the task's gates green and a green suite, the orchestrator
  merges to `main` itself (fast-forward by default), smoke-tests, and cleans up
  worktrees/branches. In GitHub mode the landing is the PR merge instead — see
  next section. You can override any decision with a follow-up task.
- **Notifications are silent** (no sound): milestones and closeout arrive as
  quiet notifications you read when you're back.

## GitHub mode

By default the factory lands work locally and never touches a remote. GitHub
mode flips that: the team behaves like a real dev team on GitHub. The
orchestrator decomposes the task into **units of work**, creates an **issue**
per unit, and each developer owns a branch and opens a **pull request** for
their unit; the reviewer posts review comments and a verdict on the PR, the
developer fixes and pushes until it's approved, and the orchestrator **merges
in dependency order** once review is green and CI passes. The last PR is held
back: with everything else merged into it, its head is the joined result, and
QA tests that once before it lands. Each issue closes itself on merge. A
task that yields one unit simply runs the single-issue flow. You can watch the
whole thing happen on GitHub — and join in: a human comment on a PR is review
input like any other. `scripts/factory-gh.sh <project> [task-slug]` prints a
task's issues and PRs with their states at a glance.

**Enable it per project** (it is opt-in, and the default is off). A kickoff
session asks for consent: when a GitHub `origin` is detected but no decision
is recorded, the prompt tells the foreman *undecided* and it asks you in the
grill — GitHub loop (issues + PRs), or local-only? Your answer is recorded in
the session record and written to `.factory/github.toml`, so no later session
asks again:

```toml
# <project>/.factory/github.toml
mode = on
```

Writing the file by hand before the first session works the same — the grill
question is the opt-in, not a second switch.

GitHub mode then runs only when the project is a git repo with a GitHub
`origin` remote and the `gh` CLI is installed and authenticated
(`gh auth login`). Missing any of those, the factory says so and runs the
local path — a downgrade is never an error. A project rules file that
forbids pushing (`.factory/rules.md`) overrides the switch: the factory
refuses to run GitHub mode on a project whose own rules say don't push.
Enabling the mode is the project's standing authorisation for issues,
branches, PRs, review comments, and the merge **on its own repo** — nothing
beyond that scope becomes automatic.

**How it works:**

- The dispatch prompt states the effective mode (`GitHub mode: on owner/repo`);
  the team follows it without re-guessing. A kickoff prompt may instead say
  `undecided` (GitHub origin detected, no decision recorded) — the grill asks,
  once per project. `scripts/lib/github.sh` carries
  the helpers (issue/PR create, verdict post/parse, bounded CI wait,
  merge-with-admin-fallback); the role briefs carry the loop.
- Review verdicts are parseable blocks posted as PR comments — the
  machine-readable summary; report files stay the narrative:

  ```text
  voorman-verdict v1
  verdict: APPROVE            # reviewer: APPROVE | CHANGES_REQUESTED
  role: reviewer              # qa: PASS | PASS_WITH_FINDINGS | FAIL
  task: <task-slug>
  pr: <number>
  summary: <one line>
  ```

  Each verdict is also posted as a PR-page check (`voorman/review`,
  `voorman/qa`).
- The review loop is bounded: at most 3 rounds per gate, then the factory
  parks and notifies you. CI is a gate too — a bounded wait before merge;
  red CI sends one more round to the developer.
- **Decomposition:** a task splits into PR-worthy units (units are behavior
  seams, not files — a simple task lands in 2–4 units; trivial tickets are
  batched); each unit gets an issue, a `factory/<task-slug>/u<n>`
  branch, and its own PR, tagged `risk: small`, `normal` or `high` (see
  "How much is checked"). The orchestrator merges one PR at a time in
  blocking order; a PR whose base moved is caught up by **merging `main` in —
  never rebasing** (force-push is a human hard stop). After the last merge
  the suite must be proven on `main` itself. The local ticket graph
  stays the internal truth; issues are the human-facing projection (created
  once, auto-closed on merge — no ongoing status sync).
- **Presence (on-demand):** your comments on issues and PRs are team input.
  `scripts/factory-inbox.sh <project>` reports what you've said since the
  last check and where it routes (owner dev, ticket, triage for human-filed
  issues); the orchestrator checks at task start, between rounds, and at
  kickoff. Factory posts carry an invisible `<!-- voorman:role -->` marker
  so the inbox can tell them from human input. A human comment is review
  input — it never bypasses gates. Restart resilience (`factory-resume.sh`,
  next section) covers the reboot gap.
- **Presence (standing, G3b):** `factory-up` starts a resident watcher
  (`scripts/factory-listen.sh`, in a "listener" tab) that polls the inbox and
  wakes the orchestrator the moment human activity lands — between rounds,
  even while idle. It is a cheap shell loop (no tokens spent) and wakes once
  per new activity; `factory-resume` restarts it after a crash and
  `factory-up --no-listener` opts out. `gh event listen` can't carry comments
  (pull-request-only, no comment events), so the watcher polls — honestly.
- All agents share your `gh` identity — a PR review from your own account
  can't carry GitHub's formal "Approved" badge, so the verdict block is the
  formal verdict. Merge retries with `--admin` when branch protection
  refuses; a second refusal parks and notifies you (a hard stop: a human
  merges).

## Measuring and speed

**Every task is measured.** At `closed`, `factory-stage.sh` runs
`scripts/factory-stats.sh`, which reads the agents' own session logs and
splits the task into building, checking, foreman alone and nobody busy. Time
the Mac slept is left out. Nobody has to fill anything in:

```bash
scripts/factory-stats.sh ~/code/my-project --list        # all tasks, median, share of checking
scripts/factory-stats.sh ~/code/my-project my-task       # one task, per agent
scripts/factory-stats.sh ~/code/my-project old-task --from "2027-01-01 18:23" --to "2027-01-01 19:05"
```

Results are in `.factory/stats/times.csv`. Only Claude Code agents can be
measured, and sleep is known on macOS only.

**The Mac stays awake while the team works** (`scripts/factory-awake.sh`,
started with the task and stopped at `closed`), on battery too. Once no agent
has worked for 15 minutes it may sleep again. Keep the lid open: a closed lid
always sleeps.

**Two things to try, both off by default.** Measure a few tasks first, then
change one at a time and compare with `--list`:

- *A fresh team per task:* `scripts/factory-task.sh <project> --fresh "..."`
  replaces the agents by new ones, which do not carry the history of earlier
  tasks. They have to read the project again, which also takes time. With the
  plugin: write `on` to the config file `fresh`. After a restart,
  `factory-resume` always starts with new agents.
- *A smaller team:* set `start = "on-demand"` on a role in `factory.toml`
  (`architect` and `docs` are candidates). It starts only when a task needs it:
  `scripts/factory-up.sh <project> --with architect`. `qa-2`, a second QA for
  large rounds, already works this way.

## Restart resilience

The team lives in Herdr panes; a Herdr restart, sleep, or crash kills it
mid-task — silently, with the work half-landed. The *work* survives a
restart by design: `.factory/` artifacts are committed, GitHub carries
issues/PRs/verdicts, and the inbox checkpoint only advances on read. What
doesn't survive is the team — and with it the reflex to continue.

`scripts/factory-resume.sh <project>` closes that gap. It detects in-flight
tickets with no live team (orchestrator gone, or workspace closed), reports
what it found, and re-provisions: `factory-up` brings the roster back and a
Resume-mode prompt puts the foreman at the wheel with the in-flight state.
The brief's contract is **reconstruct, reconcile, continue** — never
re-decompose, never re-ask the direction. The ticket graph is a hint,
artifacts are truth (a ticket marked `working` may have merged while the
team was down), and the inbox replays whatever the human posted during the
downtime. `--dry-run` prints the plan without touching anything, and
`factory-doctor <project>` warns on the same gap ("in-flight work, no live
team") so it's visible before you ask for it.

This is also the prerequisite for standing presence: a listener that wakes
the team on every human comment is only honest if a reboot can't quietly
kill it. G3b's listener sits on top of it — `factory-resume` re-runs
`factory-up`, which restarts the watcher (see the Presence bullet above).

## Self-improvement

Every run leaves raw material behind — role reports with process notes,
tickets, the spec, git history. `scripts/factory-retro.sh <project-dir>
<task-slug>` bundles that evidence and dispatches a retro agent that proposes
brief/script changes in `retro/proposals/`. Proposals are applied through
human review — the briefs are source code, and they change like everything
else. See `retro/README.md` for the loop.

## Troubleshooting

- **"no reachable Herdr server"** — start one: `herdr` (TUI) or `herdr server`
  (headless), then re-run.
- **Agent start failed / `agent_not_ready`** — the pane's shell wasn't at its
  prompt, or the agent CLI isn't on the server's PATH. Check `herdr agent
  explain <pane>`.
- **"Agent name collision — another factory is live on this server"** —
  Herdr agent names are unique per server, so two factories cannot run at
  once. The message names the colliding workspace; tear it down first
  (`scripts/factory-down.sh <its-label> --yes`), then re-run.
- **Work from another project leaked into this team's panes** — a misrouted
  signal (e.g. a resume message typed into the wrong orchestrator pane after
  a restart). The factory guards this in three layers: every script resolves
  agents within the project's workspace (a name-only lookup can never reach
  another team), `factory-up` refuses to reuse or collide with another
  factory's live team, and the orchestrator's brief carries the *one factory,
  one project* rule — a signal about another repo is reported and notified,
  never acted on. If an old run already leaked: stop the team
  (`factory-down.sh <label>`) and resume the right project
  (`factory-resume.sh <that-project>`).
- **An agent shows `idle` but is waiting for you** — Herdr's blocked detection
  is strict; unfamiliar approval dialogs can look idle. Inspect the pane
  (`herdr agent attach <name>`) before assuming it's done.
- **Agent panes render blank or stale after the Mac slept** — macOS sleep
  stalls opencode's TUI event stream; after wake, views reset while the
  sessions stay healthy (upstream: opencode #65150 / #60839). During a
  task the factory keeps the Mac awake, except with the lid closed. Verify
  agents through their report files and git history — not pane renders. The orchestrator
  brief already treats a stale pane as a display failure, not an agent
  failure.
- **A role is missing after re-up** — should not happen: `factory-up` fills
  free panes, rebuilds the team tab, or splits new panes until the full
  roster has a pane, and fails loudly if a split itself fails. If you see
  one anyway, it's a bug — send the output to `factory-retro.sh`.
- **Skills not picked up** — verify they're installed where your agent
  looks: the global directory for your blueprint's agent kind
  (`factory-doctor` prints it — universal `~/.agents/skills/` for most
  kinds, `~/.claude/skills/` for claude, `~/.hermes/skills/` for hermes)
  or the *target project* (`.agents/skills/`, `.claude/skills/`) — not in
  this factory repo. After changing `agent_kind`, re-run `factory-setup`.
- **GitHub mode won't turn on** — `factory-up` prints the effective mode and
  why it is off (missing `.factory/github.toml`, no GitHub `origin` remote,
  `gh` not installed/authenticated, or a rules file forbidding pushes). Fix
  the cause, or leave it off — local landing is the default and never an
  error path.
- **The orchestrator parked instead of merging a PR** — branch protection
  refused even the `--admin` retry, or a gate stayed red past its round cap.
  That is a deliberate hard stop: the notification and the task's reports say
  what remains; merge it yourself or dispatch a follow-up. See GitHub mode.

## Roadmap

- [x] Phase 0–2 — blueprint, role briefs, provisioning/teardown/status scripts
- [x] Run feedback (fib-cli, 2026-12-19) — commit discipline in briefs,
      chunked bounded waits + escalation for the orchestrator
- [x] Run feedback (conv-cli, 2026-12-19) — autonomous decisions with a
      documented override path, self-merge on green gates, silent
      notifications, pane-wedge handling
- [x] Phase 3 — `factory-task.sh`: preflight, slug derivation, structured
      dispatch to the foreman, optional bounded-chunk `--watch` (verified
      end-to-end on a smoke run, 2026-12-19)
- [x] Phase 4 — Herdr plugin packaging: `herdr-plugin.toml` with five
      actions, config-or-pane-cwd project resolution, keybinding snippet
      (`config/`); verified end-to-end via `plugin link` + invoke
- [x] Phase 5 — sidebar visibility: `$role`/`$stage` + `$task`/`$phase`
      tokens, milestone phase hook (`factory-stage.sh`, dispatch +
      orchestrator brief), toast + attention snippet
      (`config/sidebar-snippet.toml`, `factory-attention.sh`)
- [x] Phase 6 — self-improvement: factory-retro.sh bundles run evidence; a
      retro agent proposes brief changes; a human reviews and applies (retro/)
- [x] Fresh-container verification (2026-12-19): the README path walked
      end-to-end on stock Debian — fixed the plugin-context shape bug, the
      jq ≤ 1.6 keyword trap, and the stale-pane-cwd $HOME hazard; added
      factory-setup and the Node ≥ 22.20 prerequisite
- [x] Phase 7 — kickoff sessions: a taskless `factory-start` opens a grilling
      session instead of a dead end (foreman: recon → observations +
      shortlist → one question at a time → confirmed `task.md` → dispatch on
      yes); `factory-kickoff` action + `prefix+g`, `kickoff` phase token,
      `.factory/kickoff-<date>.md` session record (live smoke-tested
      2026-12-20)
- [x] Phase 8 — placement guarantee: `factory-up` never skips a role — free
      panes fill first, degraded team tabs are rebuilt (tab replacement,
      canonical layout, guarded by label + liveness), the rest split-to-fill;
      `factory-doctor` grew a factory-state lens (incomplete teams, worktree
      remnants) (live smoke-tested 2026-12-20)
- [x] Phase 9 — GitHub mode (G1): the team works like a real dev team on
      GitHub — orchestrator creates the task's issue, work lands through a PR,
      review happens on the PR (parseable `voorman-verdict` blocks + PR-page
      checks), bounded review/CI rounds, orchestrator merges on approval
      (admin-fallback, park on refusal). Opt-in per project
      (`.factory/github.toml`), auto-downgrades to local-only when a GitHub
      remote or `gh` auth is missing, refuses against push-forbidding rules;
      `scripts/lib/github.sh` carries detection + helpers
- [x] Phase 10 — GitHub mode (G2): decomposition — a task splits into
      PR-worthy units, each with an issue, a `factory/<task-slug>/u<n>`
      branch, and its own PR; the reviewer gates per PR, the orchestrator
      merges in dependency order (a moved base is caught up by merging
      `main` — never rebasing), and QA runs an integration pass on `main`
      after the last merge; `scripts/factory-gh.sh` + the `factory-gh` action
      show a task's issues, PRs, and verdicts at a glance
- [x] GitHub mode speed pass — review depth scales with the diff and the
      round (scoped delta rounds), QA owns the full suite while the reviewer
      scopes checks to the diff, same-task PRs gate as one batch,
      contract-pinned blocked units dispatch in parallel (merge order still
      enforced), the orchestrator wakes on settle instead of polling, and
      green PRs merge immediately (measured on the G2 live run: the gate was
      the bottleneck, ~30 of ~66 min). Re-measured post-pass on the same
      3-unit task shape: ~33 min dispatch → closeout (was ~66), first merge
      +21 min, the blocked unit's PR open by +12 min instead of +46, and the
      two reviewers gating different PRs in parallel
- [x] GitHub mode (G3a) — on-demand presence: `scripts/factory-inbox.sh`
      reports human activity on issues/PRs since the last check with routing
      proposals (owner dev, ticket assignee, triage flag for human-filed
      issues); factory posts carry an invisible `<!-- voorman:role -->`
      marker; checkpoint `.factory/gh-inbox.json`; the orchestrator checks
      at task start, between rounds, and at kickoff. Standing presence
      shipped as G3b (the watcher bullet in the GitHub mode section)
- [x] Restart resilience — `scripts/factory-resume.sh`: detects in-flight
      tickets with no live team, re-provisions, and dispatches a Resume-mode
      prompt (reconstruct → reconcile the graph against artifacts → continue
      the loop; never re-decompose, never re-ask); `factory-doctor
      <project>` warns on the gap; the `factory-resume` plugin action wraps
      it
- [x] GitHub mode (G3b) — standing presence: `scripts/factory-listen.sh` is a
      shell watcher that polls the inbox and wakes the orchestrator on human
      activity — one wake per fingerprint, no tokens spent; `gh event listen`
      can't detect comments (pull-request-only), so it polls, honestly.
      Launched by `factory-up` (a "listener" tab), restarted by
      `factory-resume`, `--no-listener` opts out
- [x] Layout resilience (2048-core dogfood retro) — a downward pane split
      halves the previous pane's space, so a plain stack grinds the last role
      to ~1/8 of the column and a mid-run test split can wedge it to a couple
      of rows (Herdr's state detection reads terminal output, so a starved
      pane looks dead). `[layout.row_weights]` sizes the downward splits so
      final heights are proportional to the weights; the orchestrator brief
      checks pane geometry before declaring a wedge (resize/zoom, not
      stand-in); role briefs route long test output to a dedicated tests tab
      (closed after) instead of splitting the team tab; `factory-doctor`
      warns on cramped role panes and unlabeled team-tab scars
- [x] Multi-project safety, speed pass, tabs layout (tetris/snipv2 dogfood) —
      workspace-scoped agent resolution everywhere (name-only lookups could
      route work across factories), a name-collision guard (Herdr names are
      per server — one factory at a time, loudly), and the orchestrator's
      *one factory, one project* rule: a misrouted signal about another repo
      is reported and notified, never acted on (the snipv2 resume signal had
      landed in tetris's orchestrator and been adopted). Agent starts run in
      parallel and factory-start logs per-phase seconds; `layout.mode =
      "tabs"` — the team tab hosts the orchestrator alone, one labeled tab
      per role, columns kept as an option. (check.sh + dry-runs verified
      2026-12-21; tabs layout + parallel starts live-validated on the
      build-tetris-game run)
- [x] Gate-cycle speed pass (build-tetris-game retro) — the run shipped a
      complete game in 3h12m, most of it gate rounds: developers run a
      pre-PR checklist and post one evidence line in the PR body (the
      reviewer reads it first), decomposition keeps units to what the seams
      justify (2–4 for simple tasks) with `qa: full|suite` risk tags, QA
      verifies behavior milestones on the merged state instead of re-running
      per-unit rounds, low-risk tasks can run a fast lane (≤ 2 units,
      reviewer + CI + integration pass, no per-unit QA), and a hard rule
      bans reading binary/image files into context (the U5 wedge)
- [x] Quality-direction pass (horse dogfood retro, 2026-12-23) — the run
      shipped a well-engineered horse whose *looks* missed the mark:
      alignment autonomously redefined "realistic" as believable procedural
      before any pixels existed, and 16 human-eyes checklist items stayed
      pending through closeout. Levers: direction-level redefinitions notify
      the human at alignment time (the build continues on the reading),
      architects build look-prototypes for visual tasks before decomposing,
      the first visual milestone is a look-check the orchestrator surfaces,
      QA's pending human-eyes items travel with the verdict, and close-out
      notifications foreground them
- [x] Speed pass (25 measured datadam tasks, 2027-01-01) — a third of the
      time was checking, and the Mac fell asleep during work. Every task is
      measured (`factory-stats.sh`), the Mac stays awake while the team works
      (`factory-awake.sh`), waiting has one script (`factory-wait.sh`), risk
      decides how much is checked (this replaces `qa: full|suite`, milestone
      QA and the fast lane), and the GitHub loop left the foreman's brief.
      Off until measured: `--fresh` and `start = "on-demand"`
