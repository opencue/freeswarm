#!/usr/bin/env python3
"""Report observed job cost by route and task type. Reads local files only.

null means unknown and 0 means a measured zero. A total is given only when every
job in its scope has the value; "known"/"of" say how much was measured.

--jobs-root DIR  fcc-worker job folders. They do not record accepted commits.
--records FILE   JSON list (or {"records": [...]}) of objects with any of: id,
                 route, task_type, status, attempts, tokens, cost_usd,
                 accepted_commits, project, day (YYYY-MM-DD). The same id as a
                 job folder, or as an earlier record, adds to or replaces that
                 job's values.
--limits FILE    {"daily": {"tokens": N, "cost_usd": N},
                  "projects": {"PROJECT": {"tokens": N, "cost_usd": N}}}
                 Daily limits apply to --day (UTC). Project headroom counts all
                 supplied jobs of that project.
"""
import argparse
import hashlib
import json
import os
import re
import sys
from datetime import datetime, timezone
from pathlib import Path

ROUTES = ("free", "claude", "codex", "mixed")
ROLES = ("design", "backend", "docs", "test", "code")
TASKS = (*ROLES, *("mission-" + r for r in ROLES), "translation", "debug", "review", "write", "read")
STATUSES = {"done": "done", "failed": "failed", "blocked": "failed", "stopped": "stopped",
            "running": "unfinished", "queued": "unfinished", "unfinished": "unfinished"}
AMOUNTS = ("tokens", "cost_usd")
METRICS = ("attempts", *AMOUNTS, "accepted_commits")
TAIL = 65536  # bytes read from the end of a job file


def number(value, whole=True):
    """A sane non-negative number, else None (unknown)."""
    kinds = (int,) if whole else (int, float)
    return value if type(value) in kinds and 0 <= value < 10**15 else None


def day_text(value):
    try:
        if re.fullmatch(r"\d{4}-\d{2}-\d{2}", value):
            datetime.strptime(value, "%Y-%m-%d")
            return value
    except (TypeError, ValueError):
        pass
    return None


def clean(raw):
    """Keep only the known fields of one record; invalid values become unknown."""
    row = {}
    for key, allowed in (("route", ROUTES), ("task_type", TASKS)):
        if isinstance(raw.get(key), str) and raw[key]:
            row[key] = raw[key] if raw[key] in allowed else "other"
    if isinstance(raw.get("status"), str) and raw["status"] in STATUSES:
        row["status"] = STATUSES[raw["status"]]
    for key in ("attempts", "tokens", "accepted_commits"):
        row[key] = number(raw.get(key))
    row["cost_usd"] = number(raw.get("cost_usd"), whole=False)
    row["day"] = day_text(raw.get("day"))
    if isinstance(raw.get("project"), str) and raw["project"]:
        row["project"] = raw["project"]
    return {k: v for k, v in row.items() if v is not None}


def tail(path, size=TAIL):
    try:
        if path.is_symlink() or not path.is_file():
            return ""
        with path.open("rb") as stream:
            stream.seek(max(0, os.fstat(stream.fileno()).st_size - size))
            return stream.read(size).decode(errors="replace")
    except OSError:
        return ""


def final_usage(text):
    """(tokens, cost) from the last end-of-run event; never from partial stream usage."""
    for line in reversed(text.splitlines()):
        try:
            event = json.loads(line)
            if event.get("type") not in ("result", "turn.completed"):
                continue
        except (ValueError, AttributeError, RecursionError):
            continue
        try:
            usage = event["usage"]
            counts = [number(usage["input_tokens"]), number(usage["output_tokens"]),
                      number(usage.get("cache_read_input_tokens", 0)),
                      number(usage.get("cache_creation_input_tokens", 0))]
            tokens = None if None in counts else sum(counts)
        except (KeyError, TypeError, AttributeError):
            tokens = None
        return tokens, number(event.get("total_cost_usd"), whole=False)
    return None, None


def job_record(job):
    """One fcc-worker job folder as a record, or None when it is not one."""
    meta = dict(line.split("=", 1) for line in tail(job / "meta").splitlines() if "=" in line)
    if "started" not in meta:
        return None
    code = tail(job / "exit", 16).strip()
    status = ("unfinished" if not code else "done" if code == "0"
              else "stopped" if code in ("75", "126", "130") else "failed")
    log = job / "attempts.log"
    try:
        cut = log.stat().st_size > TAIL
    except OSError:
        cut = False  # no log: tail gives "" and no lane is known
    lanes = re.findall(r" lane=(\S+)", tail(log))
    # A log longer than what is read hides earlier attempts: their number and their lanes are unknown.
    route = "mixed" if len(set(lanes)) > 1 else None if cut else meta.get("actual_route")
    counted = None if cut else len(lanes) or None
    raw = dict(route=route, task_type=meta.get("task_class") or meta.get("role"), status=status,
               attempts=counted, project=meta.get("project") or meta.get("dir"))
    try:
        raw["day"] = datetime.fromtimestamp(int(meta["started"]), timezone.utc).strftime("%Y-%m-%d")
    except (ValueError, OverflowError, OSError):
        pass
    # out.json holds the last attempt only: with retries the job's total is unknown.
    if status != "unfinished" and counted == 1:
        raw["tokens"], cost = final_usage(tail(job / "out.json"))
        raw["cost_usd"] = cost
    # The CLI prices a free model's tokens as a paid one; that is no charge. Known free only when
    # the job has ended and the log shows every attempt, all in the free lane.
    if status != "unfinished" and route == "free" and set(lanes) == {"fcc"}:
        raw["cost_usd"] = 0
    return clean(raw)


def load(path):
    with open(path, "rb") as stream:
        data = stream.read(16 * 1024 * 1024 + 1)
    if len(data) > 16 * 1024 * 1024:
        raise ValueError("input file too large")
    return json.loads(data)


def collect(roots, files):
    jobs, loose, folders = {}, [], {}
    for root in roots:
        for job in sorted(Path(root).iterdir()):
            if not job.is_symlink() and job.is_dir() and (row := job_record(job)) is not None:
                # Two folders of one name are two jobs or a copy; either guess would give wrong totals.
                if folders.setdefault(job.name, job.resolve()) != job.resolve():
                    raise ValueError("the same job id is in more than one --jobs-root")
                jobs[job.name] = row
    for path in files:
        data = load(path)
        if isinstance(data, dict):
            data = data.get("records")
        if not isinstance(data, list) or not all(isinstance(raw, dict) for raw in data):
            raise ValueError("records must be a list of objects")
        for raw in data:
            key = raw.get("id")
            if isinstance(key, str) and key:
                row, new = jobs.setdefault(key, {}), clean(raw)
                for metric in METRICS:
                    # An explicit null or invalid measurement makes the older value unknown.
                    if metric in raw and metric not in new:
                        row.pop(metric, None)
                row.update(new)
            else:
                loose.append(clean(raw))
    return [*jobs.values(), *loose]


def measure(rows, key):
    values = [row[key] for row in rows if key in row]
    total = round(sum(values), 6) if rows and len(values) == len(rows) else None
    return dict(total=total, known=len(values), of=len(rows),
                known_sum=round(sum(values), 6) if values else None)


def summarize(rows):
    statuses = [row.get("status", "unknown") for row in rows]
    done, failed = statuses.count("done"), statuses.count("failed")
    result = {key: measure(rows, key) for key in ("attempts", *AMOUNTS, "accepted_commits")}
    tokens, commits = result["tokens"]["total"], result["accepted_commits"]["total"]
    result.update(jobs=len(rows), statuses={s: statuses.count(s) for s in sorted(set(statuses))},
                  success_rate=round(done / (done + failed), 4) if done + failed else None,
                  tokens_per_accepted_commit=round(tokens / commits, 2)
                  if tokens is not None and commits else None)
    return result


def headroom(rows, limits, complete):
    """Limit minus spend; unknown unless every job that may count is measured."""
    if set(limits) - set(AMOUNTS):
        raise ValueError("a limit may contain only tokens and cost_usd")
    result = {}
    for key in AMOUNTS:
        limit = number(limits.get(key), whole=key == "tokens")
        if limit is None:
            if key in limits:
                raise ValueError("invalid limit")
            continue
        # With every job classified, a day or project without jobs has spent nothing.
        spent = (measure(rows, key)["total"] if rows else 0) if complete else None
        result[key] = dict(limit=limit, spent=spent,
                           headroom=None if spent is None else round(limit - spent, 6))
    return result


def report(rows, limits=None, day=None):
    limits = {} if limits is None else limits
    if not isinstance(limits, dict) or set(limits) - {"daily", "projects"}:
        raise ValueError("limits may contain only daily and projects")
    daily, projects = limits.get("daily"), limits.get("projects", {})
    if not isinstance(projects, dict) or not all(isinstance(v, dict) for v in projects.values()):
        raise ValueError("project limits must be objects")
    if daily is not None and (not isinstance(daily, dict) or day is None):
        raise ValueError("a daily limit must be an object and needs --day")
    groups = {}
    for row in rows:
        groups.setdefault((row.get("route", "unknown"), row.get("task_type", "unknown")), []).append(row)
    result = dict(groups=[dict(route=r, task_type=t, **summarize(groups[r, t])) for r, t in sorted(groups)],
                  total=summarize(rows), daily=None, projects=[])
    if daily is not None:
        result["daily"] = dict(day=day, **headroom(
            [r for r in rows if r.get("day") == day], daily, all("day" in r for r in rows)))
    complete = all("project" in r for r in rows)
    for name, limit in projects.items():
        label = "project-" + hashlib.sha256(name.encode(errors="replace")).hexdigest()[:8]
        result["projects"].append(dict(project=label, **headroom(
            [r for r in rows if r.get("project") == name], limit, complete)))
    return result


def main(argv=None):
    parser = argparse.ArgumentParser(prog="fcc_cost2.py", description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--jobs-root", action="append", default=[], metavar="DIR")
    parser.add_argument("--records", action="append", default=[], metavar="FILE")
    parser.add_argument("--limits", metavar="FILE")
    parser.add_argument("--day", metavar="YYYY-MM-DD")
    args = parser.parse_args(argv)
    if not args.jobs_root and not args.records:
        parser.error("give --jobs-root or --records")
    if args.day is not None and day_text(args.day) is None:
        parser.error("--day must be YYYY-MM-DD")
    try:
        result = report(collect(args.jobs_root, args.records),
                        load(args.limits) if args.limits else None, args.day)
    except OSError as error:
        # The message of an OSError carries the path, which may name a person or project.
        parser.error("cannot read input: " + (error.strerror or "I/O error"))
    except (ValueError, RecursionError) as error:
        parser.error("invalid input" if isinstance(error, (json.JSONDecodeError, UnicodeError,
                                                          RecursionError)) else str(error))
    print(json.dumps(result, indent=2, allow_nan=False))


if __name__ == "__main__":
    sys.exit(main())
