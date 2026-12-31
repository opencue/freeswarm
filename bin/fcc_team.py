#!/usr/bin/env python3
"""Mission roles, approved file allocation and outcome accounting."""
import re
from collections import defaultdict

from fcc_waves import plan


def classify(path):
    path = path.lower()
    parts = set(path.split("/"))
    if parts & {"tests", "test", "__tests__"} or re.search(r"(^|[./_])(spec|test)[._]", path):
        return "test"
    if path.endswith((".md", ".rst", ".adoc")) or "docs" in parts:
        return "docs"
    if path.endswith((".tsx", ".jsx", ".vue", ".css", ".scss", ".html")) or parts & {"design", "ui"}:
        return "design"
    if path.endswith((".py", ".go", ".java", ".rs", ".rb", ".php")) or parts & {"backend", "api", "server"}:
        return "backend"
    return "code"


def direct(goal, paths):
    groups = defaultdict(list)
    for path in paths:
        if not re.search(r"[./]", path) or path.endswith("."):
            raise ValueError("OWNS paths need an extension or directory and no trailing dot")
        groups[classify(path)].append(path)
    base = sorted(set(groups) - {"test", "docs"})
    jobs = [dict(name=role, task=goal, files=groups[role], after=base if role not in base else [])
            for role in sorted(groups)]
    if not plan(jobs, 4):
        raise ValueError("specify approved files")
    return {"jobs": jobs}


def scores(jobs):
    groups = defaultdict(list)
    for name, item in jobs.items():
        if item.get("status") in ("done", "blocked"):
            groups[item.get("role", "other")].append(item)
    result = {}
    for role, rows in groups.items():
        def total(key):
            if all(row.get(key) is not None for row in rows):
                return sum(row[key] for row in rows)
        result[role] = dict(count=len(rows),
                            success=round(100*sum(r["status"] == "done" for r in rows)/len(rows), 2),
                            repairs=total("repairs"), seconds=total("seconds"), tokens=total("tokens"),
                            cost_usd=total("cost_usd"))
    return result
