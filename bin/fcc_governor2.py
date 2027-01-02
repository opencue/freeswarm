#!/usr/bin/env python3
"""Ceiling for new worker starts from free disk and swap activity. Never signals workers.

The answer is a ceiling, not a reservation: fcc_ram.py stays the only place that books a start.
It never exceeds the RAM budget the caller supplies or what fcc_capacity.choose allows, and every
missing input or metric means zero new starts.

status (default) writes nothing. check also stores the hold in --state, so that starts resume only
after the resume limits have held for --quiet-seconds. fcc_capacity reads its usual FCC_* limits.
"""
import argparse
import contextlib
import fcntl
import json
import math
import os
import re
import runpy
import stat
import sys
import tempfile
import time
from contextlib import contextmanager
from pathlib import Path

HOLD = 75  # the exit code fcc-worker uses for "held back, not started"
LIMITS = dict(min_disk_mb=5120, resume_disk_mb=8192, max_swap_mb_s=20, resume_swap_mb_s=5, quiet_seconds=60)


def number(value):
    """A finite number >= 0; everything else, including NaN and booleans, is None."""
    try:
        if type(value) in (int, float) and math.isfinite(value) and value >= 0:
            return value
    except OverflowError:
        pass
    return None


def swap_mb(vmstat):
    """MiB swapped in and out since boot, or None when a counter is missing."""
    try:
        text = Path(vmstat).read_text()
        pages = [int(re.search(rf"^{name} (\d+)$", text, re.M)[1]) for name in ("pswpin", "pswpout")]
        return sum(pages) * os.sysconf("SC_PAGE_SIZE") / 2**20
    except (OSError, ValueError, TypeError):
        return None


def disk_mb(path):
    """MiB an unprivileged user can still write on the filesystem of path, or None."""
    try:
        fs = os.statvfs(path)
        return fs.f_bavail * fs.f_frsize / 2**20
    except (OSError, ValueError, TypeError):
        return None


def rate(before, after):
    """MiB/s between two (time, swap MiB) points; None when either is missing or a counter ran back."""
    if None in (*before, *after) or after[0] <= before[0] or after[1] < before[1]:
        return None
    return (after[1] - before[1]) / (after[0] - before[0])


def step(state, disk, swap_rate, point, limits):
    """Return (reasons to hold, next state). point is the (time, swap MiB) of this measurement.

    state is None before the first check. since is where the current quiet stretch began, last is the
    previous measurement in it.
    """
    reasons = []
    if disk is None:
        reasons.append("disk unavailable")
    elif disk < limits["min_disk_mb"]:
        reasons.append("disk")
    if swap_rate is None:
        reasons.append("swap unavailable")
    elif swap_rate > limits["max_swap_mb_s"]:
        reasons.append("swap")
    if reasons:
        return reasons, dict(held=True, since=None)
    if state is None or not state["held"]:
        return [], dict(held=False, since=None)
    if disk < limits["resume_disk_mb"] or swap_rate > limits["resume_swap_mb_s"]:
        return ["recovering"], dict(held=True, since=None)
    since = state["since"]
    if since:
        # The counters also cover what happened between two checks. Each such interval counts on its own:
        # an average over the whole stretch would hide a burst.
        last = state.get("last")
        between = rate(last, point) if last else None
        if between is None or between > limits["resume_swap_mb_s"]:
            since = None
        elif point[0] - since[0] >= limits["quiet_seconds"]:
            return [], dict(held=False, since=None)
    if not since and not limits["quiet_seconds"]:
        return [], dict(held=False, since=None)
    return ["recovering"], dict(held=True, since=since or list(point), last=list(point))


def load_state(path):
    """The stored state; None when there is none yet; a hold when it cannot be trusted."""
    try:
        with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)) as file:
            state = json.load(file)
        since, last = state["since"], state.get("last")
        if type(state["held"]) is bool and all(point is None or (
                type(point) is list and len(point) == 2 and None not in map(number, point)) for point in (since, last)) and (
                # A stretch has both ends or none, and neither time nor the swap counter runs back in it.
                since is None and last is None
                or since is not None and last is not None and since[0] <= last[0] and since[1] <= last[1]):
            return dict(held=state["held"], since=since, last=last)
    except FileNotFoundError:
        return None
    except (OSError, ValueError, TypeError, KeyError, RecursionError):
        pass
    return dict(held=True, since=None)


def save_state(path, state):
    path = Path(path)
    pending = tempfile.NamedTemporaryFile(mode="w", dir=path.parent, delete=False)
    try:
        with pending:
            json.dump(state, pending)
        os.replace(pending.name, path)
    finally:
        Path(pending.name).unlink(missing_ok=True)


def distrust(path):
    """Empty a checkpoint that could not take a hold: load_state then holds, not what was there before.

    Emptying needs no free blocks, so it usually works where the write did not.
    """
    with contextlib.suppress(OSError):
        fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
        try:
            info = os.fstat(fd)
            if stat.S_ISREG(info.st_mode) and info.st_nlink == 1:
                os.ftruncate(fd, 0)
            elif stat.S_ISREG(info.st_mode):  # the file has another name too: only ours goes, its content stays
                os.unlink(path)
                os.close(os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600))
        finally:
            os.close(fd)


@contextmanager
def locked(path):
    fd = os.open(f"{path}.lock", os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd, "r+") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        yield


def ceiling(requested, active, stats, ram_budget_mb, worker_mb, env):
    """Return (slots, reasons, fcc_capacity's answer) from the supplied inputs alone."""
    reasons = []
    capacity = None
    if type(requested) is not int or requested < 0:
        reasons.append("requested unavailable")
    if type(active) is not int or active < 0:
        reasons.append("active unavailable")
    # choose compares without checking: NaN or None would pass as "no load" or raise.
    # A missing metric holds too, also when its limit is switched off.
    if not isinstance(stats, dict) or any(
            number(stats.get(key)) is None for key in ("load_1m", "cpus", "available_mb")):
        reasons.append("capacity unavailable")
    if not reasons:
        try:
            choose = runpy.run_path(str(Path(__file__).resolve().with_name("fcc_capacity.py")))["choose"]
            capacity = choose(requested, stats, active, env)
            if not capacity["slots"]:
                reasons.append("capacity " + capacity["reason"])
        except Exception:  # whatever breaks in there, no answer is no start
            capacity = None
            reasons.append("capacity unavailable")
    if number(ram_budget_mb) is None or not number(worker_mb):
        reasons.append("ram budget unavailable")
    elif ram_budget_mb < worker_mb:
        reasons.append("ram budget")
    if reasons:
        return 0, reasons, capacity
    return int(min(capacity["slots"], ram_budget_mb // worker_mb)), [], capacity


def govern(action, *, requested=None, active=None, stats=None, ram_budget_mb=None, worker_mb=1024,
           disk=None, state=None, vmstat="/proc/vmstat", interval=1.0, limits=LIMITS, env=None):
    """Measure for interval seconds and return the verdict as a dict. Only action "check" writes."""
    if action not in ("status", "check"):
        raise ValueError("unknown action")
    slots, reasons, capacity = ceiling(requested, active, stats, ram_budget_mb, worker_mb,
                                       os.environ if env is None else env)
    before = time.monotonic(), swap_mb(vmstat)
    time.sleep(interval)

    def measure():
        point = time.monotonic(), swap_mb(vmstat)
        free, swapping = disk_mb(disk), rate(before, point)
        return free, swapping, *step(load_state(state) if state else None, free, swapping, point, limits)

    if action == "check" and state:
        following = None
        try:
            # Measure inside the lock, so a late caller cannot overwrite a newer hold.
            with locked(state):
                free, swapping, held, following = measure()
                try:
                    save_state(state, following)
                except OSError:
                    if following["held"]:
                        distrust(state)  # still inside the lock: a newer checkpoint is never emptied
                    raise
        except OSError:
            if following is None:
                free, swapping, held, following = measure()
            held.append("state unavailable")
    else:
        free, swapping, held, _ = measure()
        if action == "check":
            held.append("state unavailable")
    reasons = held + reasons
    return dict(action=action, slots=0 if reasons else slots, reasons=reasons,
                disk_free_mb=None if free is None else round(free, 1),
                swap_mb_s=None if swapping is None else round(swapping, 2),
                ram_budget_mb=ram_budget_mb, capacity=capacity, limits=dict(limits))


def read_stats(path):
    try:
        return json.loads(sys.stdin.read() if path == "-" else Path(path).read_text())
    except (OSError, ValueError, RecursionError):
        return None


def amount(text):
    value = number(float(text))
    if value is None:
        raise ValueError(text)
    return value


def count(text):
    value = int(text)
    if value < 0:
        raise ValueError(text)
    return value


def main(argv=None):
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter, allow_abbrev=False,
        epilog=f"Prints one JSON object. Exit: status 0; check 0 = may start up to .slots, {HOLD} = hold; "
               "2 = bad arguments. Start nothing on any other code, and never more than .slots.")
    parser.add_argument("action", nargs="?", choices=("status", "check"), default="status")
    parser.add_argument("--requested", type=count, help="starts wanted")
    parser.add_argument("--active", type=count, help="workers already running")
    parser.add_argument("--stats", metavar="FILE", help="JSON with load_1m, cpus, available_mb; - = stdin")
    parser.add_argument("--ram-budget-mb", type=amount,
                        help="RAM for new starts, net of what fcc_ram.py booked; 0 when it refuses")
    parser.add_argument("--worker-mb", type=amount, default=1024, help="RAM of one start (default %(default)s)")
    parser.add_argument("--disk", metavar="PATH", help="a path on the filesystem the workers write to")
    parser.add_argument("--state", metavar="FILE", help="where the hold is kept; check needs it")
    parser.add_argument("--vmstat", metavar="FILE", default="/proc/vmstat")
    parser.add_argument("--interval", type=amount, default=1.0,
                        help="seconds to measure swap activity, up to 60 (default %(default)s)")
    for name, default in LIMITS.items():
        parser.add_argument("--" + name.replace("_", "-"), type=amount, default=default,
                            help="default %(default)s")
    args = vars(parser.parse_args(argv))
    limits = {name: args.pop(name) for name in LIMITS}
    if limits["resume_disk_mb"] < limits["min_disk_mb"]:
        parser.error("--resume-disk-mb must not be below --min-disk-mb")
    if limits["resume_swap_mb_s"] > limits["max_swap_mb_s"]:
        parser.error("--resume-swap-mb-s must not be above --max-swap-mb-s")
    if not 0 < args["interval"] <= 60:
        parser.error("--interval must be above 0 and at most 60")
    if not args["worker_mb"]:
        parser.error("--worker-mb must be above 0")
    args["stats"] = read_stats(args["stats"]) if args["stats"] else None
    result = govern(args.pop("action"), limits=limits, **args)
    print(json.dumps(result))
    return HOLD if result["action"] == "check" and not result["slots"] else 0


if __name__ == "__main__":
    sys.exit(main())
