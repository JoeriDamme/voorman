#!/usr/bin/env python3
"""Measure where the time of a factory task went. Called by factory-stats.sh.

Reads three sources, all written without anyone having to remember it:
  - .factory/stats/events.tsv  start and end of a task (factory-stage.sh)
  - the agents' session logs   when each agent was busy (Claude Code only)
  - the macOS power log        when the machine slept (subtracted everywhere)

Each minute of a task counts once: building goes before checking, checking
before the foreman alone, and what is left is nobody busy.
"""

from __future__ import annotations

import argparse
import csv
import json
import os
import re
import statistics
import subprocess
import sys
from datetime import datetime
from pathlib import Path

FIELDS = ["task", "start", "end", "minutes", "build", "check", "foreman",
          "idle", "asleep", "parallel", "fresh", "foreman_context_k"]
PHASE_OF_STAGE = {"design": "build", "build": "build", "document": "build",
                  "review": "check", "verify": "check", "control": "foreman"}
ROLE_RE = re.compile(r"You are ([a-z][a-z0-9_-]{0,31}) \(.{1,80}?\) on the Herdr "
                     r"software factory team, working in (.+?)\.\s")

DARK_WAKE_LIMIT = 180  # seconds

Interval = tuple[float, float]


def die(msg: str) -> None:
    print(f"error: {msg}", file=sys.stderr)
    sys.exit(1)


def stamp(text: str) -> float:
    """Epoch seconds of an ISO time; a time without a zone is local."""
    try:
        return datetime.fromisoformat(text.strip().replace("Z", "+00:00")).timestamp()
    except ValueError:
        die(f"not a time: {text!r} (use e.g. '2027-01-01 18:23')")
        raise


def local(epoch: float) -> str:
    return datetime.fromtimestamp(epoch).strftime("%Y-%m-%d %H:%M")


# ---- intervals ---------------------------------------------------------------
def union(parts: list[Interval]) -> list[Interval]:
    out: list[Interval] = []
    for a, b in sorted(p for p in parts if p[1] > p[0]):
        if out and a <= out[-1][1]:
            out[-1] = (out[-1][0], max(out[-1][1], b))
        else:
            out.append((a, b))
    return out


def minus(parts: list[Interval], holes: list[Interval]) -> list[Interval]:
    out = union(parts)
    for ha, hb in union(holes):
        out = [piece for a, b in out
               for piece in ((a, min(b, ha)), (max(a, hb), b)) if piece[1] > piece[0]]
    return out


def clip(parts: list[Interval], start: float, end: float) -> list[Interval]:
    return union([(max(a, start), min(b, end)) for a, b in parts])


def length(parts: list[Interval]) -> float:
    return sum(b - a for a, b in parts)


# ---- sources -----------------------------------------------------------------
def task_window(events: Path, task: str) -> tuple[float | None, float | None, bool]:
    """Start, end and freshness of the latest run of a task."""
    start = end = None
    fresh = False
    if events.is_file():
        for line in events.read_text(encoding="utf-8").splitlines():
            cells = line.split("\t")
            if len(cells) < 3 or cells[1] != task:
                continue
            when, event = stamp(cells[0]), cells[2]
            if event == "intake":
                # A repeated intake is the same run; after a close it is a new one.
                if start is None or end is not None:
                    start, end, fresh = when, None, False
            elif event == "fresh":
                fresh = True
            elif event == "closed":
                end = when
            elif end is not None:
                end = None  # work went on after the close
    return start, end, fresh


def sleep_intervals(log: str) -> list[Interval]:
    """Sleep from `pmset -g log`.

    macOS wakes in the dark for under a minute at a time, in which no agent
    gets anything done: that is still sleep. In a longer dark wake they work.
    """
    line_re = re.compile(r"^(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d [+-]\d{4}) (?:Sleep|Wake|DarkWake)\s+"
                         r"(Entering Sleep|DarkWake from|DarkWake to FullWake|Wake from)")
    out: list[Interval] = []
    since = dark = None
    for line in log.splitlines():
        m = line_re.match(line)
        if not m:
            continue
        when = datetime.strptime(m[1], "%Y-%m-%d %H:%M:%S %z").timestamp()
        if m[2] == "Entering Sleep":
            if since is not None and dark is not None and when - dark > DARK_WAKE_LIMIT:
                out.append((since, dark))
                since = when
            since = when if since is None else since
            dark = None
        elif m[2] == "DarkWake from":
            dark = when
        elif since is not None:
            worked = dark is not None and when - dark > DARK_WAKE_LIMIT
            out.append((since, dark if worked else when))
            since = dark = None
    return union(out)


def text_of(content: object) -> str:
    if isinstance(content, str):
        return content
    return "\n".join(b.get("text", "") for b in content or []
                     if isinstance(b, dict) and b.get("type") == "text")


def has_block(content: object, kind: str) -> bool:
    return isinstance(content, list) and any(
        isinstance(b, dict) and b.get("type") == kind for b in content)


def role_of(log: Path, project: str) -> str | None:
    """The role a session was started with, from its first prompt."""
    with log.open(encoding="utf-8", errors="replace") as lines:
        for line in lines:
            if '"type":"user"' not in line:
                continue
            try:
                record = json.loads(line)
            except json.JSONDecodeError:
                continue
            if record.get("type") != "user" or record.get("isMeta"):
                continue
            m = ROLE_RE.search(text_of(record.get("message", {}).get("content")))
            return m[1] if m and m[2] == project else None
    return None


def read_log(log: Path) -> dict:
    """Busy turns, command time and context size of one session."""
    turns: list[Interval] = []
    commands: list[Interval] = []
    context: dict[str, tuple[float, int]] = {}
    calls: dict[str, float] = {}
    opened = last = None
    with log.open(encoding="utf-8", errors="replace") as lines:
        for line in lines:
            # The logs reach hundreds of MB; parse only what can count.
            if not ('"type":"user"' in line or '"type":"assistant"' in line
                    or '"subtype":"turn_duration"' in line):
                continue
            try:
                record = json.loads(line)
            except json.JSONDecodeError:
                continue  # the last line of a live log can be half written
            kind = record.get("type")
            if kind not in ("user", "assistant", "system") or record.get("isSidechain") \
                    or "timestamp" not in record:
                continue
            when = stamp(record["timestamp"])
            message = record.get("message") or {}
            content = message.get("content")
            if kind == "system":
                if record.get("subtype") == "turn_duration" and opened is not None:
                    turns.append((opened, when))
                    opened = None
                continue
            if kind == "user" and not has_block(content, "tool_result"):
                if record.get("isMeta"):
                    continue
                if opened is not None:
                    turns.append((opened, last))  # interrupted: no end was written
                opened = when
            elif opened is None:
                opened = when
            last = when
            if kind == "user" and isinstance(content, list):
                for block in content:
                    if isinstance(block, dict) and block.get("type") == "tool_result" \
                            and block.get("tool_use_id") in calls:
                        commands.append((calls.pop(block["tool_use_id"]), when))
            elif kind == "assistant":
                for block in content or []:
                    if isinstance(block, dict) and block.get("type") == "tool_use" \
                            and block.get("name") == "Bash":
                        calls[block["id"]] = when
                usage = message.get("usage") or {}
                size = sum(usage.get(k) or 0 for k in (
                    "input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"))
                if size:
                    context[message.get("id", "")] = (when, size)
    if opened is not None and last is not None:
        turns.append((opened, last))
    return {"turns": turns, "commands": commands, "context": list(context.values())}


def agent_logs(project: str, start: float) -> dict[str, list[dict]]:
    base = Path(os.environ.get("CLAUDE_CONFIG_DIR") or Path.home() / ".claude")
    folder = base / "projects" / re.sub(r"[^A-Za-z0-9]", "-", project)
    agents: dict[str, list[dict]] = {}
    for log in sorted(folder.glob("*.jsonl")):
        if log.stat().st_mtime < start:
            continue
        role = role_of(log, project)
        if role:
            agents.setdefault(role, []).append(read_log(log))
    return agents


# ---- the measurement ---------------------------------------------------------
def phase_of(role: str, stages: dict[str, str]) -> str:
    if role in stages:
        return PHASE_OF_STAGE.get(stages[role], "build")
    if role == "orchestrator":
        return "foreman"
    return "check" if role.startswith(("reviewer", "qa")) else "build"


def measure(agents: dict[str, list[dict]], asleep: list[Interval], stages: dict[str, str],
            start: float, end: float) -> dict:
    asleep = clip(asleep, start, end)
    phases: dict[str, list[Interval]] = {"build": [], "check": [], "foreman": []}
    per_agent = {}
    busy_total = 0.0
    for role, logs in sorted(agents.items()):
        busy = minus(clip([t for g in logs for t in g["turns"]], start, end), asleep)
        if not busy:
            continue
        commands = minus(clip([c for g in logs for c in g["commands"]], start, end), asleep)
        sizes = [n for g in logs for when, n in g["context"] if start <= when <= end]
        phase = phase_of(role, stages)
        phases[phase] += busy
        if phase != "foreman":
            busy_total += length(busy)
        per_agent[role] = {"busy": length(busy), "commands": length(commands),
                           "context": statistics.mean(sizes) if sizes else 0}
    build = union(phases["build"])
    check = minus(phases["check"], build)
    foreman = minus(phases["foreman"], build + check)
    awake = (end - start) - length(asleep)
    working = length(build) + length(check)
    return {
        "awake": awake, "asleep": length(asleep), "build": length(build),
        "check": length(check), "foreman": length(foreman),
        "idle": awake - working - length(foreman),
        "parallel": busy_total / working if working else 0,
        "agents": per_agent,
    }


# ---- storage and output ------------------------------------------------------
def read_rows(store: Path) -> list[dict]:
    if not store.is_file():
        return []
    with store.open(encoding="utf-8", newline="") as f:
        return list(csv.DictReader(f))


def save_row(store: Path, row: dict) -> None:
    """One row per run: measuring a run again replaces its row."""
    rows = [r for r in read_rows(store) if (r["task"], r["start"]) != (row["task"], row["start"])]
    rows = sorted(rows + [row], key=lambda r: r["start"])
    store.parent.mkdir(parents=True, exist_ok=True)
    temporary = store.with_suffix(".tmp")
    with temporary.open("w", encoding="utf-8", newline="") as f:
        writer = csv.DictWriter(f, FIELDS, lineterminator="\n")
        writer.writeheader()
        writer.writerows(rows)
    temporary.replace(store)


def print_list(rows: list[dict]) -> None:
    if not rows:
        print("No tasks measured yet.")
        return
    print(f"{'task':<32} {'start':<16} {'min':>5} {'build':>6} {'check':>6} "
          f"{'foreman':>8} {'idle':>5} {'asleep':>7}  fresh")
    for r in rows:
        print(f"{r['task']:<32} {r['start']:<16} {r['minutes']:>5} {r['build']:>6} {r['check']:>6} "
              f"{r['foreman']:>8} {r['idle']:>5} {r['asleep']:>7}  {r['fresh']}")
    minutes = [float(r["minutes"]) for r in rows]
    checked = sum(float(r["check"]) for r in rows)
    print(f"\n{len(rows)} task(s): median {statistics.median(minutes):.0f} min, "
          f"mean {statistics.mean(minutes):.0f} min, "
          f"checking {100 * checked / max(sum(minutes), 1):.0f}% of the time")


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--project", required=True)
    parser.add_argument("--roles", default="{}", help="JSON: role id -> stage")
    parser.add_argument("--task")
    parser.add_argument("--from", dest="start")
    parser.add_argument("--to", dest="end")
    parser.add_argument("--list", action="store_true")
    parser.add_argument("--no-save", action="store_true")
    args = parser.parse_args()

    project = str(Path(args.project).resolve())
    stats = Path(project) / ".factory" / "stats"
    store = stats / "times.csv"
    if args.list:
        print_list(read_rows(store))
        return

    start, end, fresh = task_window(stats / "events.tsv", args.task)
    if args.start:
        start = stamp(args.start)
        end = None
    if args.end:
        end = stamp(args.end)
    if start is None:
        die(f"no start recorded for task '{args.task}' in {stats / 'events.tsv'} — "
            f"pass --from and --to")
    running = end is None
    end = datetime.now().timestamp() if end is None else end
    if end <= start:
        die("the end is not after the start")

    agents = agent_logs(project, start)
    asleep: list[Interval] = []
    sleep_known = sys.platform == "darwin"
    if sleep_known:
        found = subprocess.run(["pmset", "-g", "log"], capture_output=True, text=True,
                               errors="replace", check=False)
        sleep_known = found.returncode == 0
        asleep = sleep_intervals(found.stdout)
    result = measure(agents, asleep, json.loads(args.roles), start, end)
    if not result["agents"]:
        die("no session log of a factory agent covers this task — only Claude Code "
            "agents can be measured (kind = \"claude\")")

    m = {k: round(result[k] / 60) for k in ("awake", "build", "check", "foreman", "idle", "asleep")}
    share = lambda k: f"{100 * result[k] / max(result['awake'], 1):.0f}%"  # noqa: E731
    print(f"{args.task}: {m['awake']} min ({local(start)} - {local(end)}"
          f"{', still running' if running else ''})")
    print(f"  building      {m['build']:>4} min  {share('build'):>4}")
    print(f"  checking      {m['check']:>4} min  {share('check'):>4}")
    print(f"  foreman alone {m['foreman']:>4} min  {share('foreman'):>4}")
    print(f"  nobody busy   {m['idle']:>4} min  {share('idle'):>4}")
    print(f"  asleep        {m['asleep']:>4} min  (not counted)" if sleep_known
          else "  asleep: unknown on this system, so it counts as nobody busy")
    print(f"  {result['parallel']:.1f} agents at once while building or checking")
    print(f"\n  {'agent':<14} {'busy':>6} {'commands':>9} {'context':>8}")
    for role, a in result["agents"].items():
        print(f"  {role:<14} {a['busy'] / 60:>4.0f} m {100 * a['commands'] / a['busy']:>8.0f}% "
              f"{a['context'] / 1000:>6.0f} k")
    if running or args.no_save:
        print("\nNot saved: " + ("the task is not closed yet" if running else "--no-save"))
        return
    save_row(store, {
        "task": args.task, "start": local(start), "end": local(end), "minutes": m["awake"],
        "build": m["build"], "check": m["check"], "foreman": m["foreman"], "idle": m["idle"],
        "asleep": m["asleep"], "parallel": f"{result['parallel']:.1f}",
        "fresh": "yes" if fresh else "no",
        "foreman_context_k": round(result["agents"].get("orchestrator", {}).get("context", 0) / 1000),
    })
    print(f"\nSaved in {store}")


if __name__ == "__main__":
    main()
