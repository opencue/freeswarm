#!/usr/bin/env python3
"""Aggregate what FCC cloud jobs measured. Reads the job records of fcc-cloud; writes nothing, asks no network.

Only counts and token numbers leave this program: no ids, names, prompts, paths, sessions or accounts.
What was not measured is null. Costs are always null: the records hold no prices.
"""
import argparse
import json
import os
import re
import stat
import sys
import time
from collections import Counter
from pathlib import Path

JOB_ID = re.compile(r"[0-9]{4}-[0-9]{6}-[a-z0-9][a-z0-9-]{0,30}-[0-9a-f]{4}")
# Claude's own names only: anything else may be a path or a credential and is reported as unknown.
MODEL = re.compile(r"(?:claude-)?(?:haiku|sonnet|opus|fable)(?:-[0-9]{1,8}){0,3}(?:\[1m\])?")
USAGE = re.compile(r"(?:[a-z_]+=[0-9]{1,12})(?: [a-z_]+=[0-9]{1,12})*")
# Test machines and their tests, as fcc-cloud names them; for lines whose job folder is gone.
TEST_ID = re.compile(r"[0-9]{4}-[0-9]{6}-(?:host|test-[0-9a-f]{4})-[0-9a-f]{4}")
TOKENS = ("input", "output", "cache_write", "cache_read")
STATES = ("done", "failed", "lost", "stopped", "running", "queued", "unknown")
MAX_RECORD = 8 * 1024 * 1024


def read(path):
    """Text of a regular file of at most MAX_RECORD bytes, never through a link or from a pipe.
    "" when there is no such file; None when there is one that cannot be read so."""
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        with open(fd, "rb") as handle:
            if not stat.S_ISREG(os.fstat(handle.fileno()).st_mode):
                return None
            data = handle.read(MAX_RECORD + 1)
    except FileNotFoundError:
        return ""
    except OSError:
        return None
    return data.decode(errors="replace") if len(data) <= MAX_RECORD else None


def lines(path):
    return (read(path) or "").splitlines()


def usage(text):
    """One USAGE record as a comparable tuple, or None unless it has all four token counts."""
    if not USAGE.fullmatch(text):
        return None
    found = dict(part.split("=") for part in text.split())
    if not all(key in found for key in TOKENS):
        return None
    return tuple(int(found[key]) for key in TOKENS)


def model_name(value):
    return value if MODEL.fullmatch(value or "") else "unknown"


def read_job(folder):
    """A task's record, or None for test machines and their tests."""
    record, sessions, waits = {}, set(), []
    queued = launched = None
    paired = False
    text = read(folder / "job")
    # Missing, unreadable or cut off while written: what it leaves out was not measured.
    known = bool(text) and text.endswith("\n")
    for line in (text or "").splitlines():
        key, _, value = line.partition("=")
        record[key] = value
        number = int(value) if re.fullmatch(r"[0-9]{1,12}", value) else None
        if key == "queued_at":
            queued, launched, paired = number, None, True
        elif key == "started":
            if paired:          # written together with queued_at, not a launch
                paired = False
            elif queued is None:
                queued = number
            else:
                launched = number
        elif key == "session" and value and value not in sessions:
            sessions.add(value)
            if queued is not None and launched is not None and launched >= queued:
                waits.append(launched - queued)
    if record.get("kind") not in (None, "", "job"):
        return None
    final = read(folder / "state")
    state = (final or "").strip()
    if not state and (final is None or os.path.lexists(folder / "state")):
        state = "unknown"
    elif not state and os.path.lexists(folder / "queued"):
        state = "queued"
    elif not state:     # as mission control reads it: running only within its time
        started, limit = (record.get(key, "") for key in ("started", "time"))
        running = (re.fullmatch(r"[0-9]{1,12}", started) and re.fullmatch(r"[0-9]{1,12}", limit)
                   and time.time() <= int(started) + int(limit) + 900)
        state = "running" if running else "unknown"
    # One line per report: two attempts may well have used the same numbers.
    used = Counter(usage(line[6:]) for line in lines(folder / "usage") if line.startswith("USAGE "))
    del used[None]
    reports = {}
    for line in lines(folder / "usage-sessions"):
        session, _, text = line.partition(" USAGE ")
        if session in sessions and (counts := usage(text)) is not None:
            reports[session] = counts
    return {"model": model_name(record.get("model")), "state": state if state in STATES else "unknown",
            "matched": Counter(reports.values()),
            # No session is "nothing was used" only for a job still waiting for its first one.
            "attempts": (len(sessions) or (0 if state == "queued" else None)) if known else None,
            "waits": waits, "usage": used}


def collect(root):
    jobs, skipped, unread = {}, set(), False
    for folder in sorted(root.glob("*/")):
        if JOB_ID.fullmatch(folder.name) and folder.is_symlink():
            unread = True
        elif JOB_ID.fullmatch(folder.name) and folder.is_dir():
            # A test without its record is still a test.
            if TEST_ID.fullmatch(folder.name) and not read(folder / "job"):
                continue
            job = read_job(folder)
            if job is None:
                skipped.add(folder.name)
            else:
                jobs[folder.name] = job
    # The books of the day outlive a cleaned job. A report is in one book and in the job's folder.
    booked, models = {}, {}
    for book in sorted(root.glob(".usage-*")):
        text = read(book)
        unread = unread or text is None or bool(text) and not text.endswith("\n")
        for line in (text or "").splitlines():
            model, _, rest = line.partition(" ")
            job_id, _, numbers = rest.partition(" ")
            used = usage(numbers)
            if used is None or not JOB_ID.fullmatch(job_id):
                unread = unread or bool(line.strip())  # somebody used something, nobody knows how much
                continue
            if job_id in skipped:
                continue
            if job_id not in jobs and TEST_ID.fullmatch(job_id):
                continue
            booked.setdefault(job_id, Counter())[used] += 1
            models.setdefault(job_id, model_name(model))
    for job_id, used in booked.items():
        job = jobs.setdefault(job_id, {"model": models[job_id], "state": "unknown", "attempts": None,
                                       "waits": [], "usage": Counter()})
        job["usage"] |= used    # the larger count of each report, not the sum of both sources
    return list(jobs.values()), len(skipped), unread


def total(records):
    if not records:
        return None
    sums = {key: sum(record[i] for record in records) for i, key in enumerate(TOKENS)}
    sums["total"] = sum(sums.values())
    return sums


def complete(job):
    """Has every session of this job reported? Unknown for a cleaned job."""
    if not job["attempts"] or sum(job["usage"].values()) != job["attempts"]:
        return False
    # Legacy reports have no identity. Only a sole attempt can be attributed unambiguously.
    return job["attempts"] == 1 or job["matched"] == job["usage"]


def aggregate(jobs):
    states = {state: sum(job["state"] == state for job in jobs) for state in STATES}
    finished = states["done"] + states["failed"] + states["lost"]   # stopped is the caller's choice, not an outcome
    attempts = [job["attempts"] for job in jobs if job["attempts"] is not None]
    waits = sorted(wait for job in jobs for wait in job["waits"])
    used = [record for job in jobs for record in job["usage"].elements()]
    good = [job for job in jobs if job["state"] == "done" and complete(job)]
    per_success = total([record for job in good for record in job["usage"].elements()])
    return {
        "jobs": len(jobs),
        "states": states,
        "attempts": sum(attempts) if attempts else None,
        "attempts_unknown_jobs": len(jobs) - len(attempts),
        "success_rate": round(states["done"] / finished, 4) if finished else None,
        "queue_latency_seconds": {
            "samples": len(waits),
            "mean": round(sum(waits) / len(waits), 1),
            "median": (waits[(len(waits) - 1) // 2] + waits[len(waits) // 2]) / 2,
            "max": waits[-1],
        } if waits else None,
        "tokens": total(used),
        "cached_units": total(used)["cache_read"] if used else None,
        "usage_complete_jobs": sum(complete(job) for job in jobs),
        "tokens_per_successful_task": {
            "measured_tasks": len(good),
            **{key: round(value / len(good), 1) for key, value in per_success.items()},
        } if good else None,
        "cost": None,
    }


def budget(limit, used, whole):
    """`used` is only a lower bound while some session has not reported."""
    over = None if used is None else True if used > limit else False if whole else None
    return {"limit": limit, "used": used, "usage_complete": whole,
            "remaining": limit - used if used is not None and whole else None, "exceeded": over}


def summarize(root, max_tokens=None, max_cached=None):
    jobs, skipped, unread = collect(Path(root))
    report = aggregate(jobs)
    report["test_records_skipped"] = skipped
    report["by_model"] = {model: aggregate([job for job in jobs if job["model"] == model])
                          for model in sorted({job["model"] for job in jobs})}
    # A job that never started a session has nothing to report.
    whole = bool(jobs) and not unread and all(job["attempts"] == 0 or complete(job) for job in jobs)
    budgets = {}
    if max_tokens is not None:
        budgets["tokens"] = budget(max_tokens, report["tokens"] and report["tokens"]["total"], whole)
    if max_cached is not None:
        budgets["cached_units"] = budget(max_cached, report["cached_units"], whole)
    report["budgets"] = budgets or None
    return report


def shown(value):
    return "unknown" if value is None else str(value)


def human(report):
    out = []
    for label, part in [("all", report), *report["by_model"].items()]:
        states = ", ".join(f"{name} {count}" for name, count in part["states"].items() if count) or "none"
        wait = part["queue_latency_seconds"]
        per = part["tokens_per_successful_task"]
        rate = part["success_rate"]
        out += [f"{label}: {part['jobs']} jobs ({states})",
                f"  attempts {shown(part['attempts'])} (unknown for {part['attempts_unknown_jobs']} jobs), success "
                + ("unknown" if rate is None else f"{rate:.0%}"),
                "  queue latency " + ("unknown" if not wait else
                                      f"median {wait['median']:g} s, max {wait['max']} s ({wait['samples']} starts)"),
                f"  tokens {shown(part['tokens'] and part['tokens']['total'])}, cached units {shown(part['cached_units'])}, "
                f"complete usage for {part['usage_complete_jobs']} of {part['jobs']} jobs",
                "  tokens per successful task " + ("unknown" if not per else
                                                   f"{per['total']:g} ({per['measured_tasks']} measured)"),
                "  cost unknown"]
    for name, item in (report["budgets"] or {}).items():
        over = {True: "exceeded", False: "within", None: "unknown"}[item["exceeded"]]
        out.append(f"budget {name}: {shown(item['used'])} of {item['limit']}, {over}"
                   + ("" if item["usage_complete"] else " (usage incomplete)"))
    return "\n".join(out)


def count(text):
    if not re.fullmatch(r"[0-9]{1,15}", text):
        raise argparse.ArgumentTypeError("expected a nonnegative whole number")
    return int(text)


def main(argv=None):
    parser = argparse.ArgumentParser(description="Summarize measured FCC cloud usage. Read only, no network.")
    home = os.environ.get("FCC_HOME") or os.path.join(os.path.expanduser("~"), ".fcc")
    default = os.path.join(os.environ.get("FCC_WORKER_DIR") or os.path.join(home, "workers"), ".cloud")
    parser.add_argument("--root", default=default, help="cloud job records (default: as fcc-cloud finds them)")
    parser.add_argument("--json", action="store_true", help="print the aggregate as JSON")
    parser.add_argument("--max-tokens", type=count, help="your budget for all tokens, cached ones included")
    parser.add_argument("--max-cached-units", type=count, help="your budget for tokens read from the cache")
    args = parser.parse_args(argv)
    report = summarize(args.root, args.max_tokens, args.max_cached_units)
    print(json.dumps(report, indent=2, sort_keys=True) if args.json else human(report))
    return 0


if __name__ == "__main__":
    sys.exit(main())
