#!/usr/bin/env python3
"""Validate a flow and compute scheduling decisions without launching workers."""
from graphlib import TopologicalSorter
from pathlib import Path
import re


FIELDS = {"name", "dir", "task", "access", "after", "priority", "route", "files"}
NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9_.-]{0,31}")


def _order(specs):
    return tuple(TopologicalSorter({name: job["after"] for name, job in specs.items()}).static_order())


def default_priority(task):
    if re.search(r"\b(production (?:incident|outage)|hotfix|éles hiba|üzemzavar)\b", task, re.I):
        return 0
    if re.match(r"\s*(tests?|verify|review|teszt|ellenőrizd)\b", task, re.I):
        return 2
    if re.match(r"\s*(translate|document|fordítsd?|dokumentáld)\b", task, re.I):
        return 3
    return 1


def mounts():
    def decode(value):
        return Path(re.sub(r"\\([0-7]{3})", lambda match: chr(int(match[1], 8)), value))
    for row in Path("/proc/self/mountinfo").read_text().splitlines():
        device, source, target = row.split()[2:5]
        yield device, decode(source), decode(target)


def regions(path, table):
    # Bind mounts can expose a subtree under unrelated directory names.
    # Include nested mounts and map the containing mount to filesystem coordinates.
    containing = [m for m in table if path.is_relative_to(m[2])]
    device, source, target = max(containing, key=lambda m: len(m[2].parts))
    return [(device, source / path.relative_to(target))] + [
        (dev, src) for dev, src, dst in table if path in dst.parents]


def overlaps(left, right):
    return any(d == e and (a.is_relative_to(b) or b.is_relative_to(a))
               for d, a in left for e, b in right)


def split_reads(rows):
    """Only an explicit list declares independent tasks. Fan in every downstream edge."""
    groups = {}
    expanded = []
    for row in rows:
        if not isinstance(row, dict) or not isinstance(row.get("task"), list):
            expanded.append(row)
            continue
        name, tasks = row.get("name"), row["task"]
        if (row.get("access", "read") != "read" or row.get("route", "auto") != "auto"
                or not isinstance(name, str) or not NAME.fullmatch(name) or name in groups
                or not 2 <= len(tasks) <= 16 or not all(isinstance(t, str) for t in tasks)
                or len({t.strip() for t in tasks}) != len(tasks)):
            raise ValueError("split requires 2–16 distinct automatic reads")
        groups[name] = [f"{name}-{i+1}" for i in range(len(tasks))]
        expanded.extend(dict(row, name=n, task=t) for n, t in zip(groups[name], tasks))
    for row in expanded:
        if not isinstance(row, dict):
            raise ValueError("invalid job")
        if isinstance(row.get("name"), str) and row["name"] in groups:
            raise ValueError("ambiguous split name")
        deps = row.get("after")
        if isinstance(deps, list) and all(isinstance(d, str) for d in deps):
            row = dict(row, after=[n for d in deps for n in groups.get(d, [d])])
        yield row


def validate(manifest: dict, base: Path) -> dict:
    if not isinstance(manifest, dict) or manifest.keys() != {"jobs"}:
        raise ValueError("manifest must contain only jobs")
    if not isinstance(manifest["jobs"], list) or not manifest["jobs"]:
        raise ValueError("jobs must be a non-empty list")
    if any(isinstance(r, dict) and isinstance(r.get("task"), list) for r in manifest["jobs"]):
        manifest = {"jobs": list(split_reads(manifest["jobs"]))}
    specs = {}
    paths = {}
    table = list(mounts())
    for index, row in enumerate(manifest["jobs"], 1):
        if not isinstance(row, dict) or row.keys() - FIELDS:
            raise ValueError(f"job {index}: expected job object with supported fields")
        name = row.get("name")
        if not isinstance(name, str) or not NAME.fullmatch(name) or name in specs:
            raise ValueError(f"job {index}: invalid or duplicate name")
        task = row.get("task")
        if not isinstance(task, str) or not task.strip() or re.search(r"[\x00-\x08\x0b\x0c\x0e-\x1f\x7f\ud800-\udfff]", task):
            raise ValueError(f"{name}: invalid task")
        directory = row.get("dir", ".")
        if not isinstance(directory, str) or not directory.strip() or re.search(r"[\x00-\x1f\x7f\ud800-\udfff]", directory):
            raise ValueError(f"{name}: invalid directory")
        try:
            path = (base / directory).resolve(strict=True)
        except (OSError, RuntimeError) as error:
            raise ValueError(f"{name}: cannot resolve directory") from error
        if not path.is_dir() or re.search(r"[\x00-\x1f\x7f]", str(path)):
            raise ValueError(f"{name}: not a valid directory")
        access = row.get("access", "read")
        route = row.get("route", "auto")
        priority = row.get("priority", default_priority(task))
        after = row.get("after", [])
        if access not in ("read", "write") or route not in ("auto", "free", "codex", "claude"):
            raise ValueError(f"{name}: invalid access or route")
        if type(priority) is not int or not 0 <= priority <= 3:
            raise ValueError(f"{name}: priority must be an integer from 0 to 3")
        if not isinstance(after, list) or not all(isinstance(dep, str) for dep in after) or len(set(after)) != len(after):
            raise ValueError(f"{name}: after must list distinct job names")
        paths[name] = regions(path, table)
        specs[name] = dict(name=name, dir=str(path), task=task, access=access,
                           after=after.copy(), priority=priority, route=route)
        if "files" in row:
            files = row["files"]
            if access != "write" or not isinstance(files, list) or not files:
                raise ValueError("files must list the write targets")
            for item in files:
                if (not isinstance(item, str) or not item.isprintable() or not item or
                        Path(item).is_absolute() or any(p in ("", ".", "..", ".git") for p in item.split("/"))):
                    raise ValueError("invalid write target")
            specs[name]["files"] = files

    for name, job in specs.items():
        if set(job["after"]) - specs.keys():
            raise ValueError(f"{name}: unknown dependency")
    # TopologicalSorter raises CycleError (a ValueError) before we accept a flow.
    ancestors = {}
    for name in _order(specs):
        job = specs[name]
        before = set(job["after"])
        for dep in job["after"]:
            before.update(ancestors[dep])
        for other in ancestors:
            if other in before or job["access"] == specs[other]["access"] == "read":
                continue
            a, b = paths[name], paths[other]
            if overlaps(a, b):
                raise ValueError(f"{name} and {other}: overlapping directories require an explicit dependency")
        ancestors[name] = before
    return specs


def blocked(specs, jobs):
    """Only pending dependents change state; never touch an in-flight job."""
    stopped = {name for name in specs if jobs[name]["status"] in ("failed", "blocked", "uncertain")}
    for name in _order(specs):
        if any(dep in stopped for dep in specs[name]["after"]):
            stopped.add(name)
    return [name for name in specs if name in stopped and jobs[name]["status"] == "pending"]


def ready(specs, jobs):
    """Propagate urgency backwards, retaining declaration order for equal priorities."""
    unavailable = set(blocked(specs, jobs))
    priority = {name: job["priority"] for name, job in specs.items()
                if jobs[name]["status"] == "pending" and name not in unavailable}
    for name in reversed(_order(specs)):
        if name in priority:
            for dep in specs[name]["after"]:
                if dep in priority:
                    priority[dep] = min(priority[dep], priority[name])
    candidates = [name for name in priority if all(jobs[d]["status"] == "done" for d in specs[name]["after"])]
    return sorted(candidates, key=priority.get)
