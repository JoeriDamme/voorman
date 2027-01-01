#!/usr/bin/env python3
"""Parse and validate factory.toml, emit normalised JSON for the shell scripts.

Usage:
    factory-config.py [--config PATH] [--project DIR] [--with ROLE,ROLE|all]

Roles with start = "on-demand" are left out of the output, roster and layout
alike, unless --with names them. "on_demand" lists them all.

Requires python >= 3.11 (tomllib).
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

try:
    import tomllib
except ModuleNotFoundError:  # pragma: no cover
    print(
        "error: python3 >= 3.11 with tomllib is required "
        "(macOS: brew install python@3.12 or xcode-select --install)",
        file=sys.stderr,
    )
    sys.exit(1)

ROLE_ID_RE = re.compile(r"^[a-z][a-z0-9_-]{0,31}$")

# `herdr agent start --kind` supported kinds (Herdr 0.9.x CLI reference).
SUPPORTED_KINDS = {
    "pi", "claude", "codex", "gemini", "cursor", "devin", "agy", "cline",
    "omp", "mastracode", "opencode", "copilot", "kimi", "kiro", "droid",
    "amp", "grok", "hermes", "kilo", "qodercli", "qwen", "letta", "maki",
    "muse",
}


def die(msg: str) -> None:
    print(f"error: {msg}", file=sys.stderr)
    sys.exit(1)


def main() -> None:
    repo_root = Path(__file__).resolve().parents[2]

    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--config", type=Path, default=None,
                        help="path to factory.toml (default: <repo>/factory.toml)")
    parser.add_argument("--project", default=".",
                        help="target project directory; {project} in workspace_label "
                             "is replaced with its basename")
    parser.add_argument("--with", dest="wanted", default="",
                        help="on-demand roles to include: comma-separated ids, or 'all'")
    args = parser.parse_args()

    config_path = args.config or repo_root / "factory.toml"
    if not config_path.is_file():
        die(f"config not found: {config_path}")

    try:
        data = tomllib.loads(config_path.read_text(encoding="utf-8"))
    except tomllib.TOMLDecodeError as exc:
        die(f"{config_path}: invalid TOML: {exc}")

    # --- [factory] ---------------------------------------------------------
    factory = data.get("factory", {})
    name = factory.get("name", "software-factory")
    workspace_label = factory.get("workspace_label", "{project}")
    tab_label = factory.get("tab_label", "team")

    project = Path(args.project).expanduser().resolve()
    if not project.is_dir():
        die(f"project directory does not exist: {project}")
    workspace_label = workspace_label.replace("{project}", project.name)
    if not workspace_label.strip():
        die("factory.workspace_label resolved to an empty string")

    # --- [defaults] ---------------------------------------------------------
    defaults = data.get("defaults", {})
    default_kind = defaults.get("agent_kind", "opencode")
    if default_kind not in SUPPORTED_KINDS:
        die(f"defaults.agent_kind {default_kind!r} is not a supported agent kind "
            f"(see factory.toml comments)")

    # --- [[roles]] ----------------------------------------------------------
    roles_raw = data.get("roles") or []
    if not roles_raw:
        die("no [[roles]] defined in factory.toml")

    roles: list[dict] = []
    seen_ids: set[str] = set()
    for index, raw in enumerate(roles_raw):
        role_id = raw.get("id", "")
        if not isinstance(role_id, str) or not ROLE_ID_RE.match(role_id):
            die(f"roles[{index}]: id {role_id!r} invalid — must match "
                f"[a-z][a-z0-9_-]{{0,31}}")
        if role_id in seen_ids:
            die(f"roles[{index}]: duplicate role id {role_id!r}")
        seen_ids.add(role_id)

        kind = raw.get("kind", default_kind)
        if kind not in SUPPORTED_KINDS:
            die(f"role {role_id!r}: unsupported agent kind {kind!r}")

        brief = raw.get("brief")
        if not brief:
            die(f"role {role_id!r}: missing brief")
        brief_path = (repo_root / brief).resolve()
        if not brief_path.is_file():
            die(f"role {role_id!r}: brief not found: {brief_path}")
        if not brief_path.read_text(encoding="utf-8").strip():
            die(f"role {role_id!r}: brief is empty: {brief_path}")

        start = raw.get("start", "always")
        if start not in ("always", "on-demand"):
            die(f"role {role_id!r}: start {start!r} invalid — must be 'always' or 'on-demand'")

        extra_args = raw.get("args", [])
        if not isinstance(extra_args, list) or not all(isinstance(a, str) for a in extra_args):
            die(f"role {role_id!r}: args must be a list of strings")

        skills = raw.get("skills", [])
        if not isinstance(skills, list) or not all(isinstance(s, str) for s in skills):
            die(f"role {role_id!r}: skills must be a list of strings")

        roles.append({
            "id": role_id,
            "title": raw.get("title", role_id),
            "kind": kind,
            "brief": str(brief_path),
            "stage": raw.get("stage", ""),
            "skills": skills,
            "args": extra_args,
            "start": start,
        })

    # --- [layout] -----------------------------------------------------------
    layout = data.get("layout", {})
    mode = layout.get("mode", "columns")
    if mode not in ("columns", "tabs"):
        die(f"layout.mode {mode!r} invalid — must be 'columns' or 'tabs'")
    columns = layout.get("columns")
    if columns is None and mode == "columns":
        die("layout.columns is required when layout.mode is 'columns' "
            "(or omit layout.mode entirely for the default)")
    if columns is not None:
        if not isinstance(columns, list) or not columns:
            die("layout.columns must be a non-empty list of role-id lists")

        normalised_columns: list[list[str]] = []
        placed: set[str] = set()
        for index, column in enumerate(columns):
            if not isinstance(column, list) or not column:
                die(f"layout.columns[{index}] must be a non-empty list")
            for role_id in column:
                if role_id not in seen_ids:
                    die(f"layout.columns[{index}] references unknown role {role_id!r}")
                if role_id in placed:
                    die(f"layout places role {role_id!r} more than once")
                placed.add(role_id)
            normalised_columns.append(list(column))

        unplaced = seen_ids - placed
        if unplaced:
            die(f"roles not placed in layout.columns: {sorted(unplaced)}")
    else:
        # tabs mode without columns: the roster declaration order defines the
        # tab order (first role gets the team tab).
        normalised_columns = [[r["id"]] for r in roles]

    ratios = layout.get("column_ratios", [])
    if not isinstance(ratios, list):
        die("layout.column_ratios must be a list of numbers")
    if len(ratios) > len(normalised_columns) - 1:
        die("layout.column_ratios has more entries than right-splits "
            "(len(columns) - 1)")
    for index, ratio in enumerate(ratios):
        if not isinstance(ratio, (int, float)) or not 0 < ratio < 1:
            die(f"layout.column_ratios[{index}] must be a number between 0 and 1")

    row_weights = layout.get("row_weights", {})
    if not isinstance(row_weights, dict):
        die("layout.row_weights must be a table of role-id -> number")
    for rid, weight in row_weights.items():
        if rid not in seen_ids:
            die(f"layout.row_weights references unknown role {rid!r}")
        if isinstance(weight, bool) or not isinstance(weight, (int, float)) \
                or not weight > 0:
            die(f"layout.row_weights[{rid!r}] must be a number greater than 0")

    # --- on-demand roles ----------------------------------------------------
    on_demand = [r["id"] for r in roles if r["start"] == "on-demand"]
    if normalised_columns[0][0] in on_demand:
        die(f"role {normalised_columns[0][0]!r} owns the team tab and cannot be on-demand")
    wanted = {w.strip() for w in args.wanted.split(",") if w.strip()}
    if "all" in wanted:
        wanted = set(on_demand)
    unknown = wanted - seen_ids
    if unknown:
        die(f"--with names unknown role(s): {sorted(unknown)}")
    left_out = set(on_demand) - wanted
    roles = [r for r in roles if r["id"] not in left_out]
    kept_columns = [[i for i in column if i not in left_out] for column in normalised_columns]
    # A column that became empty takes its split, and the ratio of it, along.
    ratios = [r for r, column in zip(ratios, kept_columns[1:]) if column]
    normalised_columns = [column for column in kept_columns if column]

    print(json.dumps({
        "factory": {
            "name": name,
            "workspace_label": workspace_label,
            "tab_label": tab_label,
        },
        "defaults": {"agent_kind": default_kind},
        "project": str(project),
        "roles": roles,
        "on_demand": on_demand,
        "layout": {
            "mode": mode,
            "columns": normalised_columns,
            "column_ratios": [float(r) for r in ratios],
            "row_weights": {rid: float(w) for rid, w in row_weights.items()},
        },
    }, indent=2))


if __name__ == "__main__":
    main()
