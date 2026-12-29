"""Read existing GitGuardex lanes. Never grant controls or file telemetry."""

from __future__ import annotations

import hashlib
import re
import subprocess
from collections import Counter
from pathlib import Path

BRANCH = re.compile(r"agent/([\w-]+)/([\w.-]+)")


def snapshot(root: Path, repo: str) -> tuple[list[str], Counter[str]]:
    def read(*args: str) -> str:
        return subprocess.run(
            args, cwd=root, capture_output=True, text=True, check=True, timeout=8
        ).stdout

    origin = read("git", "remote", "get-url", "origin").strip().removesuffix(".git")
    if origin not in (
        "https://github.com/" + repo,
        "git@github.com:" + repo,
        "ssh://git@github.com/" + repo,
    ):
        raise ValueError("Check configured repository")
    roots = [
        s[9:]
        for s in read("git", "worktree", "list", "--porcelain", "-z").split("\0")
        if s.startswith("worktree ")
    ]
    locks = read("gx", "locks", "status")
    if locks.strip() == "[agent-file-locks] No active locks.":
        return roots, Counter()
    header, _, entries = locks.partition("\n")
    if header != "[agent-file-locks] Active locks:" or not entries.strip():
        raise ValueError("Unknown lock format")
    counts: Counter[str] = Counter()
    for line in entries.splitlines():
        parts = line.split(" | ")
        if not line.startswith("  - ") or len(parts) != 3:
            raise ValueError("Incomplete lock entry")
        branch = parts[1].partition(" [")[0]
        if BRANCH.fullmatch(branch):
            counts[branch] += 1
    return roots, counts


def lane_rows(
    repo: str, run: str, counts: Counter[str], prs: list[dict], previous: dict
) -> list[dict]:
    linked = {}
    for p in prs:
        if not p["isCrossRepository"] and BRANCH.fullmatch(p["headRefName"]):
            linked.setdefault(p["headRefName"], p)
    result = {}
    for branch in sorted(counts.keys() | linked.keys()):
        agent, slug = branch.split("/")[1:]
        key = "gx-" + hashlib.sha256((repo + ":" + branch).encode()).hexdigest()[:20]
        pr = linked.get(branch)
        old = previous.get(key)
        if not pr and old and old.get("pr") and old["status"] in ("done", "blocked"):
            continue  # Locks can outlive a closed PR. A new open PR supersedes it.
        row = dict(
            id=key,
            run=run,
            project=repo,
            agent={"codex": "Codex", "claude": "Claude"}.get(agent, "GitGuardex"),
            title=re.sub(r"-\d{4}(?:-\d\d){4}$", "", slug)
            .replace("-", " ")[:140]
            .strip()
            or "GitGuardex",
            note=f"GitGuardex · {counts[branch]} lefoglalt fájl",
            status="running",
        )
        if pr:
            row.update(
                repo=repo,
                pr=pr["number"],
                status={"OPEN": "review", "MERGED": "done", "CLOSED": "blocked"}[
                    pr["state"]
                ],
            )
            if pr["state"] != "OPEN":
                row["note"] = "GitHub · " + (
                    "Beolvasztva" if pr["state"] == "MERGED" else "Lezárva"
                )
        result[key] = row
    for key, old in previous.items():
        if (
            key.startswith("gx-")
            and old.get("project") == repo
            and key not in result
            and old["status"] == "running"
        ):
            result[key] = dict(
                old, status="blocked", note="Nincs aktív foglalás vagy igazolt lezárás."
            )
    return list(result.values())


def in_checkout(directory: str, roots: list[str]) -> bool:
    if not directory or not roots or not Path(directory).is_absolute():
        return False
    path = Path(directory).resolve()
    return any(path.is_relative_to(root) for root in roots)
