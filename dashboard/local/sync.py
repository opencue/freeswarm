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

from workers import CONFIG, controls, details, dispatch, metadata, server_rows, worker_status
from lanes import snapshot, lane_rows, in_checkout

WORKERS = Path.home() / ".fcc/workers"
CACHE = Path.home() / ".local/state/swarm-board/sync.json"
CLI = Path(__file__).resolve().with_name("swarm-board")
config_file = CONFIG / "config.json"
config = json.loads(config_file.read_text()) if config_file.exists() else {}
PRS = {int(k): v for k, v in config.get("prs", {}).items()}
Row = dict[str, object]
targets: dict[str, tuple[Path, list[str]]] = {}


def pull_requests(previous: dict[str, Row]) -> tuple[list[Row], list[str]]:
    fields = " ".join(
        f"pr{n}:pullRequest(number:{n}){{state headRefName}}" for n in PRS
    )
    lanes = config.get("lanes")
    if not PRS and not lanes:
        return [], []
    repo_name = config["repo"]
    if not re.fullmatch(r"[\w.-]+/[\w.-]+", repo_name):
        raise ValueError("Invalid repo")
    owner, name = repo_name.split("/")
    roots = []
    if lanes:
        try:
            roots, counts = snapshot(Path(lanes["root"]), repo_name)
        except (OSError, subprocess.SubprocessError, KeyError, TypeError, ValueError):
            print(
                "GitGuardex unavailable; syncing configured PRs only", file=sys.stderr
            )
            lanes = None
            if not PRS:
                return [], []
    if lanes:
        tracked = {
            r["pr"]
            for k, r in previous.items()
            if k.startswith("gx-")
            and r.get("repo") == repo_name
            and r.get("pr")
            and r["status"] == "review"
        }
        info = "{number headRefName isCrossRepository state}"
        fields += (
            " open:pullRequests(first:100,states:OPEN,orderBy:{field:UPDATED_AT,direction:DESC}){nodes"
            + info
            + "}"
        )
        fields += "".join(
            f" tracked{n}:pullRequest(number:{n})" + info for n in tracked
        )
    query = '{repository(owner:"' + owner + '",name:"' + name + '"){' + fields + "}}"
    response = subprocess.run(
        ["gh", "api", "graphql", "-f", f"query={query}"],
        capture_output=True,
        check=True,
        timeout=12,
    )
    repo = json.loads(response.stdout)["data"]["repository"]
    states = {"OPEN": "review", "CLOSED": "blocked", "MERGED": "done"}
    rows = [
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
    if lanes:
        for n in PRS:
            counts.pop(repo[f"pr{n}"]["headRefName"], None)
        pulls = repo["open"]["nodes"] + [
            repo[f"tracked{n}"] for n in sorted(tracked, reverse=True)
        ]
        rows.extend(
            lane_rows(
                repo_name,
                lanes["run"],
                counts,
                [p for p in pulls if p and p["number"] not in PRS],
                {key: r for key, r in previous.items() if r.get("pr") not in PRS},
            )
        )
    return rows, roots


def worker_rows(previous: dict[str, Row], since: int, roots: list[str]) -> list[Row]:
    active = {
        k: v
        for k, v in previous.items()
        if k.startswith("fcc-") and not k.startswith("fcc-cloud-") and v["status"] in ("running", "queued", "paused")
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
            current = worker_status(path, bool(old))
            if not current:
                continue
            status, note = current
            fields = dict(
                line.split("=", 1)
                for line in meta.decode(errors="replace").splitlines()
                if "=" in line
            )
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
            run = f"FreeSwarm · {group}"
            if config.get("lanes") and in_checkout(fields.get("dir", ""), roots):
                run = config["lanes"]["run"]
                extra["project"] = config["repo"]
            rows.append(
                dict(
                    id=key,
                    run=run,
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
    scope = [config.get("repo"), config.get("lanes")]
    if state.get("scope") != scope:
        state.update(scope=scope, roots=[], github=0)
        state["pending"] = {
            k: v
            for k, v in state.get("pending", {}).items()
            if not k.startswith(("pr-", "gx-"))
        }
    state["pending"] = {
        k: v
        for k, v in state.get("pending", {}).items()
        if not k.startswith(("pr-", "gx-"))
        or (k.startswith("pr-") and v.get("pr") in PRS)
        or (k.startswith("gx-") and v.get("pr") not in PRS)
    }
    rows = list(state["pending"].values())
    if now >= state.get("github", 0) or (
        config_file.exists() and config_file.stat().st_mtime > state.get("since", 0)
    ):
        try:
            prs, roots = pull_requests(previous | state.get("pending", {}))
            state["roots"] = roots
            refreshed = {r["id"] for r in prs}
            rows = [r for r in rows if r["id"] not in refreshed] + prs
            state["github"] = now + (
                90
                if config.get("lanes")
                else 86400
                if all(r["status"] == "done" for r in prs)
                else 180
            )
        except (OSError, subprocess.SubprocessError, KeyError, TypeError, ValueError):
            print("GitHub nem elérhető, a korábbi állapot megmarad.", file=sys.stderr)
            state["github"] = now + 90
    targets.clear()
    try:
        rows.extend(
            worker_rows(
                previous | state.get("pending", {}), since, state.get("roots", [])
            )
        )
        rows.extend(
            server_rows(
                WORKERS,
                previous | state.get("pending", {}),
                config,
                state.get("roots", []),
                in_checkout,
                now,
            )
        )
    except OSError:
        targets.clear()
        print("A helyi FreeSwarm-állapot nem elérhető.", file=sys.stderr)
        rows = [row for row in rows if row["id"].startswith(("pr-", "gx-"))]
        rows.extend(
            row
            for key, row in (previous | state.get("pending", {})).items()
            if key.startswith("fcc-")
        )
        now = since
    rows = list({row["id"]: row for row in rows}.values())
    changed = [row for row in rows if previous.get(row["id"]) != row]
    # One atomic publish per tick. Alternate fresh batches and individual retries.
    pending = {row["id"]: row for row in changed}
    rejected = [key for key in state.get("rejected", []) if key in pending]
    queued = set(rejected)
    fresh = [row for row in changed if row["id"] not in queued]
    retry = bool(rejected) and (not fresh or state.get("retry"))
    batch = [pending[rejected.pop(0)]] if retry else fresh[:40]
    try:
        confirmed = publish(batch) if batch else []
    except (OSError, RuntimeError, subprocess.SubprocessError):
        # A lost response may follow a committed write. Force reconciliation
        # even if a later scan reverts to the last acknowledged value.
        print("Publication unconfirmed; scheduling reconciliation", file=sys.stderr)
        for row in batch:
            previous.pop(row["id"], None)
        confirmed = []
    if not confirmed:
        rejected.extend(row["id"] for row in batch)
    for row in confirmed:
        previous[row["id"]] = pending.pop(row["id"])
    keep = {row["id"] for row in rows}
    saved = {
        k: row
        for k, row in previous.items()
        if k.startswith(("pr-", "gx-")) or k in keep
    }
    state.update(
        rows=saved, since=now, pending=pending, rejected=rejected, retry=not retry
    )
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
