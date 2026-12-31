#!/usr/bin/env python3
"""Predict file-change conflicts for job manifests.

Pure helper returning sorted unique (job_name, relative_file, reason) tuples.
Reasons: 'base' (exact/parent-child overlap with changed base diff),
'writer' (overlap with busy writer claims), 'case' (case-only collision
between distinct job paths). No filesystem access.
"""

from __future__ import annotations

__all__ = ["predict"]


def _norm(path: str) -> str:
    parts = []
    for part in path.replace("\\", "/").split("/"):
        if part in ("", "."):
            continue
        if part == "..":
            if parts:
                parts.pop()
            continue
        parts.append(part)
    return "/".join(parts)


def _overlaps(a: str, b: str) -> bool:
    """Exact or parent-child overlap; no prefix false positives (src vs src2)."""
    if not a or not b or a == b:
        return True
    return b.startswith(a + "/") or a.startswith(b + "/")


def predict(jobs, changed, busy):
    changed = {_norm(c) for c in changed}
    busy = {_norm(b) for b in busy}
    hits = set()

    for job in jobs:
        name = job["name"]
        for raw in job.get("files", []):
            file = _norm(raw)
            if any(_overlaps(file.casefold(), c.casefold()) for c in changed):
                hits.add((name, file, "base"))
            if any(_overlaps(file.casefold(), b.casefold()) for b in busy):
                hits.add((name, file, "writer"))

    entries = [(job["name"], _norm(f)) for job in jobs for f in job.get("files", [])]
    for i in range(len(entries)):
        for j in range(i + 1, len(entries)):
            name_i, path_i = entries[i]
            name_j, path_j = entries[j]
            if path_i != path_j and _overlaps(path_i.casefold(), path_j.casefold()):
                hits.add((name_i, path_i, "case"))
                hits.add((name_j, path_j, "case"))

    return sorted(hits)
