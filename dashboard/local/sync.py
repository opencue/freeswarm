#!/usr/bin/env python3
"""Publish changed FreeSwarm statuses and configured PRs, once per tick."""

from __future__ import annotations

import hashlib
import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path

from workers import CONFIG, controls, details, dispatch, metadata, unit

WORKERS = Path.home() / ".fcc/workers"
CACHE = Path.home() / ".local/state/swarm-board/sync.json"
CLI = Path(__file__).resolve().with_name("swarm-board")
config_file = CONFIG / "config.json"
config = json.loads(config_file.read_text()) if config_file.exists() else {}
PRS = {int(k): v for k, v in config.get("prs", {}).items()}
Row = dict[str, object]
targets: dict[str, tuple[Path, list[str]]] = {}


def pull_requests() -> list[Row]:
    fields = " ".join(f"pr{n}:pullRequest(number:{n}){{state}}" for n in PRS)
    if not PRS:
        return []
    repo_name = config["repo"]
    if not re.fullmatch(r"[\w.-]+/[\w.-]+", repo_name):
        raise ValueError("Invalid repo")
    owner, name = repo_name.split("/")
    query = '{repository(owner:"' + owner + '",name:"' + name + '"){' + fields + "}}"
    response = subprocess.run(
        ["gh", "api", "graphql", "-f", f"query={query}"],
        capture_output=True,
        check=True,
        timeout=12,
    )
    repo = json.loads(response.stdout)["data"]["repository"]
    states = {"OPEN": "review", "CLOSED": "blocked", "MERGED": "done"}
    return [
        dict(
            id=f"pr-{n}",
            run=config.get("run", repo_name),
            project=repo_name,
            repo=repo_name,
            agent=agent,
            title=title,
            status=states[repo[f"pr{n}"]["state"]],
            note=note,
            pr=n,
        )
        for n, (agent, title, note) in PRS.items()
    ]


def worker_rows(previous: dict[str, Row], since: int) -> list[Row]:
    active = {
        k: v
        for k, v in previous.items()
        if k.startswith("fcc-") and v["status"] in ("running", "queued", "paused")
    }
    rows = []
    with os.scandir(WORKERS) as entries:
        for entry in entries:
            if entry.name.startswith(".") or not entry.is_dir(follow_symlinks=False):
                continue
            key = "fcc-" + hashlib.sha256(os.fsencode(entry.name)).hexdigest()[:20]
            old = active.pop(key, None)
            path = Path(entry.path)
            if not old:
                try:
                    if (
                        (path / "exit").lstat().st_mtime < since
                        and not (CONFIG / "controls" / entry.name).exists()
                        and not previous.get(key, {}).get("controls")
                    ):
                        continue
                except FileNotFoundError:
                    pass  # Still running or queued.
            meta = metadata(path / "meta")
            session = next(
                (s[8:] for s in meta.splitlines() if s.startswith(b"session=")), b""
            )
            group = hashlib.sha256(session).hexdigest()[:8] if session else "helyi"
            code = metadata(path / "exit").strip()
            pid = metadata(path / "pid").strip()
            if code.isdigit():
                status = "done" if code == b"0" else "blocked"
                note = (
                    "Befejeződött."
                    if status == "done"
                    else "Hibával vagy megszakítással állt le."
                )
            elif (
                pid.isdigit() and len(pid) <= 8 and Path("/proc", pid.decode()).is_dir()
            ):
                queued = (path / "queued").exists() and not (path / "active").exists()
                status, note = (
                    ("queued", "Szabad helyre vár.")
                    if queued
                    else ("running", "Dolgozik.")
                )
            elif old:
                status, note = "blocked", "A folyamat eredmény nélkül leállt."
            else:
                continue
            fields = dict(
                line.split("=", 1)
                for line in meta.decode(errors="replace").splitlines()
                if "=" in line
            )
            scope = unit(path) if status in ("running", "queued") else None
            if scope:
                frozen = (
                    metadata(Path("/proc") / pid.decode() / "cgroup")
                    .decode()
                    .strip()
                    .split("::")[-1]
                )
                if (
                    frozen.startswith("/")
                    and metadata(
                        Path("/sys/fs/cgroup" + frozen) / "cgroup.freeze"
                    ).strip()
                    == b"1"
                ):
                    status, note = "paused", "Szünetel."
            ops = controls(path, status, fields.get("engine", ""))
            if ops:
                targets[key] = (path, ops)
            extra = details(path, fields, previous.get(key, {}), config)
            name = fields.get("name", "")
            title = (
                name
                if extra["project"] != "FCC" and re.fullmatch(r"[\w .-]{1,60}", name)
                else "Helyi ügynökfeladat"
            )
            rows.append(
                dict(
                    id=key,
                    run=f"FreeSwarm · {group}",
                    agent=f"FCC · {key[-6:]}",
                    title=title,
                    status=status,
                    note=note,
                    controls=ops,
                    **extra,
                )
            )
    for row in active.values():
        rows.append(
            dict(row, controls=[], status="blocked", note="A futás már nem érhető el.")
        )
    return rows


def publish(rows: list[Row]) -> list[Row]:
    result = subprocess.run(
        [CLI, "publish"],
        input=json.dumps(rows).encode(),
        capture_output=True,
        timeout=20,
    )
    if not result.returncode:
        return rows
    if b"HTTP 400" not in result.stderr:
        raise RuntimeError("Board write failed; retrying on next tick")
    print("Rejected task metadata; will retry individually", file=sys.stderr)
    return []


def main() -> None:
    os.umask(0o077)
    CACHE.parent.mkdir(parents=True, exist_ok=True)
    state = json.loads(CACHE.read_text()) if CACHE.exists() else {}
    previous = state.get("rows", {})
    now = int(time.time())
    since = max(state.get("since", now - 60), now - 1800)
    rows = []
    if now >= state.get("github", 0) or (
        config_file.exists() and config_file.stat().st_mtime > state.get("since", 0)
    ):
        try:
            rows = pull_requests()
            state["github"] = now + (
                86400 if all(r["status"] == "done" for r in rows) else 180
            )
        except (OSError, subprocess.SubprocessError, KeyError, TypeError, ValueError):
            print("GitHub nem elérhető, a korábbi állapot megmarad.", file=sys.stderr)
            state["github"] = now + 90
    targets.clear()
    try:
        rows.extend(worker_rows(previous, since))
    except OSError:
        targets.clear()
        print("A helyi FreeSwarm-állapot nem elérhető.", file=sys.stderr)
        rows.extend(row for key, row in previous.items() if key.startswith("fcc-"))
    changed = [row for row in rows if previous.get(row["id"]) != row]
    # Retry one quarantined row per tick, FIFO, even under constant fresh traffic.
    pending = {row["id"]: row for row in changed}
    rejected = [key for key in state.get("rejected", []) if key in pending]
    retry = [pending[key] for key in rejected[:1]]
    queued = set(rejected)
    fresh = [row for row in changed if row["id"] not in queued]
    fresh.sort(key=lambda row: row["id"] not in targets)
    batch = fresh[:40]
    confirmed = publish(batch) if batch else []
    recovered = publish(retry) if retry else []
    previous.update({row["id"]: row for row in confirmed + recovered})
    state["rejected"] = rejected[1:]
    if retry and not recovered:
        state["rejected"].append(retry[0]["id"])
    if batch and not confirmed:
        state["rejected"].extend(row["id"] for row in batch)
    if state["rejected"] or len(fresh) > 40:
        state.update(rows=previous, since=since, github=0)
    else:
        saved = {k: row for k, row in previous.items() if k.startswith("pr-")}
        saved.update({row["id"]: row for row in rows})
        state.update(rows=saved, since=now)
    tmp = CACHE.with_suffix(".tmp")
    tmp.write_text(json.dumps(state))
    tmp.replace(CACHE)
    # Never consume work against the previous generation or stale capabilities.
    dispatch(
        {
            r["id"]: targets[r["id"]]
            for r in rows
            if r["id"] in targets and previous.get(r["id"]) == r
        }
    )


if __name__ == "__main__":
    main()
