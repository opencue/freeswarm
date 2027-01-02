#!/usr/bin/env python3
"""Advise how to recover interrupted FCC workers. Read-only: it recommends, never acts.

Usage: python3 -I bin/fcc_recovery2.py snapshot.json   ('-' reads stdin)

Snapshot (at most 256 workers, 1 MiB; times are Unix seconds):
  {"workers": [{
     "id": "w1",                     required, unique
     "status": "running",            required: queued running waiting failed
                                     interrupted lost recovery stopped done
     "access": "read",               read or write; missing counts as write
     "write_state": "none",          none or checkpointed are safe to resume;
                                     anything else is ambiguous for a writer
     "heartbeat": 1700000000,        a running worker without one is stale
     "quota_exhausted": false,
     "quota_reset_at": 1700000600,
     "cloud": "connected",           connected, disconnected or unknown
     "worktree": "/abs/path",        checked on disk unless worktree_exists is set
     "worktree_exists": true,
     "failures": 0                   failed attempts so far
  }]}

Each worker gets one action:
  none               nothing to recover
  wait               quota is used up; try again after retry_after_seconds
  checkpoint_resume  follow steps in order, after retry_after_seconds
  manual             a person must inspect it first

Exit 0 with a JSON report, 2 on invalid input.
"""
import argparse
import json
import math
import os
import sys
import time

MAX_WORKERS = 256
MAX_BYTES = 1 << 20
MAX_WAIT = 86400
STATUSES = {"queued", "running", "waiting", "failed", "interrupted", "lost",
            "recovery", "stopped", "done"}


def _number(worker, key):
    value = worker.get(key)
    if value is None:
        return None
    if isinstance(value, bool) or not isinstance(value, (int, float)) or not 0 <= value < 1e12:
        raise ValueError(f"{key} must be a non-negative number")
    return value


def _flag(worker, key):
    value = worker.get(key)
    if value is not None and not isinstance(value, bool):
        raise ValueError(f"{key} must be true or false")
    return value


def assess(worker, now, stale_after=300, max_failures=3, backoff_base=30, backoff_cap=900):
    """Return the recommendation for one worker."""
    if not isinstance(worker, dict):
        raise ValueError("each worker must be an object")
    name, status = worker.get("id"), worker.get("status")
    if not isinstance(name, str) or not name:
        raise ValueError("id must be a non-empty string")
    if not isinstance(status, str) or status not in STATUSES:
        raise ValueError("status is missing or unknown")
    access, cloud = worker.get("access"), worker.get("cloud")
    if access not in (None, "read", "write"):
        raise ValueError("access must be read or write")
    if cloud not in (None, "connected", "disconnected", "unknown"):
        raise ValueError("cloud must be connected, disconnected or unknown")
    failures = worker.get("failures", 0)
    if type(failures) is not int or failures < 0:
        raise ValueError("failures must be a non-negative integer")
    heartbeat = _number(worker, "heartbeat")
    reset = _number(worker, "quota_reset_at")
    quota = _flag(worker, "quota_exhausted")
    exists = _flag(worker, "worktree_exists")
    tree = worker.get("worktree")
    if tree is not None and (not isinstance(tree, str) or not os.path.isabs(tree) or "\0" in tree):
        raise ValueError("worktree must be an absolute path")

    result = {"id": name, "issues": [], "action": "none", "retry_after_seconds": None, "steps": []}
    if status == "done":
        return result

    issues = result["issues"]
    # A clock far ahead of ours is no more trustworthy than a silent worker.
    if status == "running" and (heartbeat is None or abs(now - heartbeat) > stale_after):
        issues.append("stale_heartbeat")
    if quota:
        issues.append("quota")
    if cloud in ("disconnected", "unknown"):
        issues.append("cloud_disconnected")
    if exists is False or (exists is None and tree is not None and not os.path.isdir(tree)):
        issues.append("missing_worktree")
    if failures >= max_failures:
        issues.append("repeated_failures")
    if status in ("failed", "interrupted", "lost", "recovery", "stopped"):
        issues.append(status)
    if not issues:
        return result

    ambiguous = access != "read" and worker.get("write_state") not in ("none", "checkpointed")
    # Only a never-started queue entry with no reported write state gets the exemption.
    if ambiguous and (status != "queued" or failures or "write_state" in worker):
        issues.append("ambiguous_write")
    if set(issues) & {"ambiguous_write", "missing_worktree", "repeated_failures", "recovery", "stopped"}:
        result.update(action="manual", steps=["inspect_worktree_and_remote", "decide_by_hand"])
        return result

    # 2**20 already exceeds any allowed cap; keeps huge counts cheap.
    delay = min(backoff_cap, backoff_base * 2 ** min(failures, 20))
    action, steps = "checkpoint_resume", []
    if status == "running" or set(issues) & {"stale_heartbeat", "cloud_disconnected", "lost"}:
        steps.append("confirm_previous_run_exited")  # never two runs of one job
    if quota:
        action = "wait"
        if reset is not None:
            delay = min(MAX_WAIT, max(delay, math.ceil(reset - now)))
        steps.append("confirm_quota_restored_on_same_account")
    result.update(action=action, retry_after_seconds=delay, steps=steps + ["checkpoint", "resume"])
    return result


def recover(snapshot, now, **limits):
    """Return the report for a whole snapshot."""
    workers = snapshot.get("workers") if isinstance(snapshot, dict) else None
    if not isinstance(workers, list):
        raise ValueError('snapshot needs a "workers" list')
    if len(workers) > MAX_WORKERS:
        raise ValueError(f"more than {MAX_WORKERS} workers")
    results = [assess(worker, now, **limits) for worker in workers]
    if len({r["id"] for r in results}) != len(results):
        raise ValueError("duplicate worker id")
    summary = {a: 0 for a in ("none", "wait", "checkpoint_resume", "manual")}
    for r in results:
        summary[r["action"]] += 1
    return {"now": now, "summary": summary, "workers": results}


def _whole(low):
    def parse(text):
        value = int(text)
        if not low <= value <= MAX_WAIT:
            raise argparse.ArgumentTypeError(f"must be between {low} and {MAX_WAIT}")
        return value
    return parse


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("snapshot", help="JSON file, or - for stdin")
    parser.add_argument("--now", type=float, help="Unix time to judge against (default: the clock)")
    parser.add_argument("--stale-after", type=_whole(1), default=300, help="seconds (default 300)")
    parser.add_argument("--max-failures", type=_whole(1), default=3, help="default 3")
    parser.add_argument("--backoff-base", type=_whole(1), default=30, help="seconds (default 30)")
    parser.add_argument("--backoff-cap", type=_whole(1), default=900, help="seconds (default 900)")
    args = vars(parser.parse_args(argv))
    path, now = args.pop("snapshot"), args.pop("now")
    now = time.time() if now is None else now
    try:
        if not 0 <= now < 1e12:
            raise ValueError("--now must be a non-negative number")
        if path == "-":
            data = sys.stdin.buffer.read(MAX_BYTES + 1)
        else:
            with open(path, "rb") as handle:
                data = handle.read(MAX_BYTES + 1)
        if len(data) > MAX_BYTES:
            raise ValueError("snapshot is larger than 1 MiB")
        report = recover(json.loads(data), now, **args)
    except (OSError, ValueError, RecursionError) as error:
        print(f"fcc_recovery2: {error}", file=sys.stderr)
        return 2
    print(json.dumps(report, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
