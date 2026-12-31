#!/usr/bin/env python3
"""Plan jobs into waves respecting dependencies and concurrency limits."""

import os
import re
import sys
from graphlib import TopologicalSorter

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from fcc_quality import _SECRET  # noqa: E402


_SAFE_TOKEN = re.compile(r'^[a-zA-Z0-9_.-]+$')


def _is_safe_name(name):
    """Validate a job or dependency name."""
    if not isinstance(name, str) or not name:
        return False
    if not _SAFE_TOKEN.fullmatch(name) or len(name) > 48 or _SECRET.search(name):
        return False
    if name in ('..', '.', '.git'):
        return False
    if name.startswith('-'):
        return False
    return True


def _is_safe_path(path):
    """Validate a relative file path."""
    if not isinstance(path, str) or not path:
        return False
    if path.startswith('/') or path.startswith('-') or ' ' in path:
        return False
    parts = path.split('/')
    for part in parts:
        if not _SAFE_TOKEN.fullmatch(part):
            return False
        if part in ('..', '.', '.git'):
            return False
    return True


def plan(jobs, limit):
    """Return list of waves (lists of job dicts) in stable manifest order.

    Args:
        jobs: list of dicts with keys name, task, files, optional after.
        limit: max jobs per wave, must be int in 1..16.

    Returns:
        List of waves, each wave is a list of the original job dicts.

    Raises:
        ValueError: on any invalid input.
    """
    # --- validate limit ---
    if not isinstance(limit, int) or isinstance(limit, bool):
        raise ValueError("limit must be an integer")
    if limit < 1 or limit > 16:
        raise ValueError("limit must be between 1 and 16")

    # --- validate jobs list ---
    if not isinstance(jobs, list):
        raise ValueError("jobs must be a list")

    seen_names = set()
    seen_files = set()
    job_map = {}

    for idx, job in enumerate(jobs):
        if not isinstance(job, dict):
            raise ValueError(f"job at index {idx} must be a dict")

        for key in ("name", "task", "files"):
            if key not in job:
                raise ValueError(f"job at index {idx} missing required key '{key}'")

        name = job["name"]
        task = job["task"]
        files = job["files"]
        after = job.get("after", [])

        if not _is_safe_name(name):
            raise ValueError(f"unsafe job name: {name!r}")
        if name in seen_names:
            raise ValueError(f"duplicate job name: {name!r}")
        seen_names.add(name)

        if not isinstance(task, str) or not task.strip() or len(task) > 8192:
            raise ValueError(f"job {name!r} task must be a string")
        if _SECRET.search(task):
            raise ValueError("sensitive task cannot be planned")

        if not isinstance(files, list) or len(files) == 0:
            raise ValueError(f"job {name!r} files must be a non-empty list")
        for f in files:
            if not _is_safe_path(f):
                raise ValueError(f"unsafe file path: {f!r}")
            if any(f == p or f.startswith(p+"/") or p.startswith(f+"/") for p in seen_files):
                raise ValueError(f"overlapping file: {f!r}")
            seen_files.add(f)

        if not isinstance(after, list):
            raise ValueError(f"job {name!r} after must be a list")
        for dep in after:
            if not isinstance(dep, str) or not _is_safe_name(dep):
                raise ValueError(f"unsafe dependency name: {dep!r}")

        job_map[name] = job

    # --- validate dependencies exist ---
    for job in jobs:
        for dep in job.get("after", []):
            if dep not in seen_names:
                raise ValueError(f"missing dependency: {dep!r}")

    positions = {name: i for i, name in enumerate(job_map)}
    graph = TopologicalSorter({name: row.get("after", []) for name, row in job_map.items()})
    graph.prepare()  # CycleError is a ValueError.
    waves = []
    while graph.is_active():
        names = sorted(graph.get_ready(), key=positions.get)
        for i in range(0, len(names), limit):
            waves.append([job_map[name] for name in names[i:i + limit]])
        graph.done(*names)
    return waves
