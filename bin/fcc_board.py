#!/usr/bin/env python3
"""Global local snapshot. Expose counters only, never prompts, paths or account names."""
import argparse
from collections import Counter, defaultdict
import hashlib
import heapq
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time

sys.path.insert(0, str(Path(__file__).resolve().parent))
from fcc_quality import identity

ROOT = Path(os.getenv("FCC_WORKER_DIR") or Path.home() / ".fcc/workers").resolve()
STATES = ("pending", "starting", "running", "done", "failed", "blocked", "uncertain")


def label(value):
    return re.sub(r"[^\w./:+-]", "_", value[:48]) if isinstance(value, str) and value else "?"


def latest(root, limit):
    if root.is_symlink() or not root.is_dir():
        return []

    def entries():
        with os.scandir(root) as items:
            for entry in items:
                try:
                    if not entry.name.startswith(".") and entry.is_dir(follow_symlinks=False):
                        yield entry.stat(follow_symlinks=False).st_mtime, Path(entry.path)
                except OSError:
                    continue
    return [path for _, path in heapq.nlargest(limit, entries())]


def read(path, size=8192):
    try:
        if not path.is_symlink() and path.is_file():
            with path.open("rb") as f:
                f.seek(max(0, os.fstat(f.fileno()).st_size - size))
                return f.read(size).decode(errors="replace").strip()
    except OSError:
        pass
    return ""


def metrics(job):
    # Tail only. Count acknowledged changes, not requested edits; use the last
    # usage snapshot rather than summing repeated stream events.
    calls, edits, errors, tokens = {}, 0, 0, None
    for line in read(job / "out.json", 65536).splitlines():
        try:
            event = json.loads(line)
            item = event.get("item") or {}
            if event.get("type") == "item.completed" and item.get("type") == "file_change":
                if item.get("status") == "completed":
                    edits += len(item["changes"])
                elif item.get("status") == "failed":
                    errors += 1
            msg = event.get("message") or {}
            for b in msg.get("content", []):
                if b.get("type") == "tool_use" and b.get("name") in ("Edit", "MultiEdit", "Write"):
                    calls[b["id"]] = b["input"]["file_path"]
                if b.get("type") == "tool_result" and (path := calls.pop(b.get("tool_use_id"), None)):
                    receipt = event.get("tool_use_result") or {}
                    if b.get("is_error") is True:
                        errors += 1
                    elif b.get("is_error") is False or (receipt.get("filePath") == path
                                                       and isinstance(receipt.get("structuredPatch"), list)):
                        edits += 1
            usage = event.get("usage") or event.get("turn", {}).get("usage") or msg.get("usage")
            if not isinstance(usage, dict):
                continue
            counts = [usage["input_tokens"], usage["output_tokens"], usage.get("cache_read_input_tokens", 0),
                      usage.get("cache_creation_input_tokens", 0)]
            if all(type(n) is int and 0 <= n < 10**15 for n in counts):
                tokens = sum(counts)
        except (ValueError, KeyError, TypeError, AttributeError, RecursionError):
            continue
    return edits, errors, tokens


def status(job):
    code = read(job / "exit", 16)
    if code:
        return "done" if code == "0" else "stopped" if code in ("75", "130") else "failed"
    try:
        pid = int(read(job / "pid", 16))
        if pid > 0:
            args = Path(f"/proc/{pid}/cmdline").read_bytes().rstrip(b"\0").split(b"\0")
            if args[-2:] != [b"_exec", os.fsencode(job)]:
                return "uncertain"
            return "queued" if (job / "queued").exists() else "running"
    except (ValueError, OSError, OverflowError):
        pass
    return "uncertain"


def model(info):
    try:
        provider, _ = identity(info)
    except ValueError:
        return "?"
    if provider != "free":
        return provider.title()
    return label(info.get("model") or info.get("reserved_model"))


def flows(root):
    for folder in latest(root / ".flows", 32):
        try:
            state = folder / "state.json"
            if state.is_symlink() or not state.is_file():
                continue
            limit = 16 * 1024 * 1024
            if state.stat().st_size > limit:
                yield dict(id=label(folder.name), mode="?", counts={}, progress_pct=None,
                           eta_seconds=None, error="checkpoint too large")
                continue
            data = json.loads(read(state, limit))
            counts = Counter(j.get("status") for j in data["jobs"].values() if j.get("status") in STATES)
            done = counts["done"]
            total = sum(counts.values())
            started = data.get("started")
            eta = None
            recent = done - data.get("initial_done", 0)
            if recent > 0 and counts["running"] and isinstance(started, (float, int)) and 0 < started < time.time():
                eta = round((time.time() - started) * (counts["pending"] + counts["running"]) / recent)
            rescues = Counter(j.get("status") for j in data["jobs"].values()
                              if j.get("rescue") is True and j.get("status") in STATES)
            yield dict(id=label(folder.name), mode=label(data["mode"]), counts=dict(counts), rescued=rescues["done"],
                       rescue_counts=dict(rescues),
                       progress_pct=100 * done // max(total, 1), eta_seconds=eta)
        except (OSError, ValueError, KeyError, TypeError, AttributeError, RecursionError):
            continue


def capacity():
    stats = {"load_1m": round(os.getloadavg()[0], 2), "cpus": os.cpu_count(), "quota": {}}
    try:
        mem = dict(re.findall(r"^(MemAvailable|MemTotal):\s+(\d+)", read(Path("/proc/meminfo")), re.M))
        stats.update(available_mb=int(mem["MemAvailable"]) // 1024, total_mb=int(mem["MemTotal"]) // 1024)
    except (KeyError, ValueError):
        pass
    try:
        cmd = [sys.executable, "-I", Path(__file__).resolve().with_name("fcc-accounts"), "quota", "--forecast"]
        quota = json.loads(subprocess.check_output(cmd, timeout=2, stderr=subprocess.DEVNULL))
        stats["quota"] = {k: quota[k] for k in ("codex", "claude") if type(quota.get(k)) is int and 0 <= quota[k] <= 100}
        stats["eta_seconds"] = {k: v for k, v in quota.get("eta_seconds", {}).items()
                                if k in stats["quota"] and type(v) is int and v > 0}
    except (ValueError, OSError, subprocess.SubprocessError, AttributeError):
        pass
    return stats


def snapshot(root):
    groups, results, total = defaultdict(Counter), defaultdict(Counter), Counter()
    lanes = defaultdict(Counter)
    for job in latest(root, 256):
        meta = dict(line.split("=", 1) for line in read(job / "meta").splitlines() if "=" in line)
        if not meta:
            continue
        session = hashlib.sha256(meta.get("session", "").encode()).hexdigest()[:8]
        directory = meta.get("dir", "")
        project = label(Path(directory).name)
        session += "-" + hashlib.sha256(directory.encode()).hexdigest()[:8]
        state = status(job)
        if state in ("running", "queued"):
            try:
                provider, _ = identity(meta)
            except ValueError:
                provider = "unknown"
            lanes[provider][state] += 1
        groups[project, session][state] += 1
        total[state] += 1
        if state not in ("done", "failed") or not (job / "start.mark").is_file():
            continue
        try:
            duration = (job / "exit").stat().st_mtime - (job / "start.mark").stat().st_mtime
        except OSError:
            continue
        retries = max(0, read(job / "attempts.log").count(" lane=") - 1)
        row = results[label(meta.get("task_class")), model(meta) if not retries else "mixed/retry"]
        edits, errors, tokens = metrics(job)
        row.update(jobs=1, successes=int(state == "done"), seconds=max(0, duration), edits=edits,
                   edit_errors=max(errors, int(meta.get("reason") in ("missing-edit", "write-failed", "nowrites"))),
                   retries=retries, measured=int(tokens is not None), tokens=tokens or 0,
                   passed=int(meta.get("check_result") == "pass"), failed=int(meta.get("check_result") in ("fail", "error")))
    rankings = []
    for (task, name), row in results.items():
        row["success_pct"] = round(100 * row["successes"] / row["jobs"], 1)
        row["mean_seconds"] = round(row.pop("seconds") / row["jobs"], 1)
        rankings.append(dict(task_class=task, model=name, **row))
    rankings.sort(key=lambda r: (r["task_class"], -r["success_pct"], r["mean_seconds"]))
    return dict(capacity=capacity(), total=total, lanes=lanes, flows=list(flows(root)), rankings=rankings,
                groups=[dict(project=p, session=s, counts=c) for (p, s), c in groups.items()])


def render(data):
    def counts(values):
        return " ".join(f"{key}:{value}" for key, value in values.items())
    cap = data["capacity"]
    quota = " ".join(f"{k} {cap['quota'][k]}%" if k in cap["quota"] else f"{k} —" for k in ("codex", "claude"))
    print(f"FCC · latest 256 | {counts(data['total'])}")
    for lane, values in data["lanes"].items():
        print(f"  {lane}: {counts(values)}")
    for lane, seconds in cap.get("eta_seconds", {}).items():
        print(f"  {lane} best cached account: estimated exhaustion ~{(seconds+59)//60} min at current rate")
    print(f"load {cap['load_1m']}/{cap['cpus']} CPUs | RAM free {cap.get('available_mb','—')}/{cap.get('total_mb','—')} MiB | cached left: {quota}")
    for flow in data["flows"]:
        if "error" in flow:
            print(f"flow {flow['id']} · {flow['error']}")
            continue
        eta = f" ETA ~{flow['eta_seconds']}s" if flow['eta_seconds'] is not None else ""
        active = {k: v for k, v in flow["rescue_counts"].items() if k != "done"}
        detail = f" rescue[{counts(active)}]" if active else ""
        print(f"flow {flow['id']} ({flow['mode']}) {flow['progress_pct']}% {counts(flow['counts'])}{eta} rescued:{flow['rescued']}{detail}")
    for group in data["groups"]:
        print(f"{group['project']} #{group['session']}  {counts(group['counts'])}")
    print("class / model | success | avg | edits/errors | retries | tokens* | checks pass/fail")
    for r in data["rankings"]:
        tokens = str(r["tokens"]) + ("+" if r["measured"] < r["jobs"] else "") if r["measured"] else "—"
        print(f"{r['task_class']} / {r['model']} | {r['success_pct']}% of {r['jobs']} | {r['mean_seconds']}s | "
              f"{r['edits']}/{r['edit_errors']} | {r['retries']} | {tokens} | {r['passed']}/{r['failed']}")
    print("* edits and tokens from last 64 KiB of final attempt; + partial")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--json", action="store_true")
    parser.add_argument("--watch", action="store_true")
    args = parser.parse_args()
    try:
        while True:
            report = snapshot(ROOT)
            if args.json:
                print(json.dumps(report), flush=True)
            else:
                if args.watch and sys.stdout.isatty():
                    print("\033[2J\033[H", end="")
                render(report)
            if not args.watch:
                break
            time.sleep(5)
    except KeyboardInterrupt:
        pass
