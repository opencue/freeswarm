#!/usr/bin/env python3
"""Local launch budget shared by the FCC sessions of one user. Never signals workers."""
import fcntl
import math
import os
import re
import runpy
import shutil
import sys
import tempfile
import time
from pathlib import Path


def pressure():
    """Full-stall PSI avg10, or None where the kernel does not say."""
    try:
        text = Path(os.getenv("FCC_PROC_PRESSURE", "/proc/pressure/memory")).read_text()
    except OSError:
        return None
    return max((float(v) for v in re.findall(r"^full avg10=(\d+(?:\.\d+)?)", text, re.M)), default=None)


def estimated(home):
    """MiB one start of this kind will use; 1024 while there is no usable estimate."""
    try:
        # By this file's own location: under -I, and never from the caller's directory.
        sibling = Path(__file__).resolve().with_name("fcc_resources.py")
        mib = runpy.run_path(str(sibling))["estimate"](home, os.getenv("FCC_RAM_KIND") or "free")
        return math.ceil(mib) if mib > 0 else 1024
    except Exception:
        return 1024


def disk_free():
    fake = os.getenv("FCC_PROC_DISK")  # Free MiB in a file, for tests.
    if fake:
        return int(Path(fake).read_text())
    return shutil.disk_usage(os.getenv("FCC_RAM_PATH") or ".").free // 1048576


def rows(path):
    try:
        with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)) as entries:
            return [line.split() for line in entries]
    except FileNotFoundError:
        return []


def save(path, lines):
    pending = tempfile.NamedTemporaryFile(mode="w", dir=path.parent, delete=False)
    try:
        with pending:
            pending.writelines(f"{line}\n" for line in lines)
        os.replace(pending.name, path)
    finally:
        Path(pending.name).unlink(missing_ok=True)


def falling(home, now, free):
    """MiB expected to go in the next 10 s, judged by a drop of 1 GiB or more within 30 s."""
    path = home / ".ram-samples"
    try:
        samples = [(float(t), int(mib)) for t, mib in rows(path)]
    except (OSError, ValueError):
        samples = []
    samples = [(t, mib) for t, mib in samples if 0 <= now - t <= 30]
    rate = max(((mib - free) / (now - t) for t, mib in samples
                if now - t >= 2 and mib - free >= 1024), default=0)
    if not samples or now - samples[-1][0] >= 1:
        try:
            save(path, [f"{t} {mib}" for t, mib in [*samples, (now, free)]])
        except OSError:
            pass  # A forecast only; the other limits do not depend on it.
    return math.ceil(rate * 10)


def budget(home, action, minimum, planned=0):
    need = estimated(home)  # Before the lock, so a slow estimator holds up no other session.
    disk = disk_free()
    reserve = os.getenv("FCC_GX_RESERVE_MB", "")
    floor = max(6144, minimum, int(reserve) if re.fullmatch(r"[0-9]{1,9}", reserve) else 0)
    # Keep one lock across the final measurement and the reservation, even across worker roots.
    fd = os.open(home / ".ram-lock", os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd, "r+") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        now = time.monotonic()
        # Sizes live beside the ledger, which older copies of this file read as bare timestamps.
        ledger, sizes = home / ".ram-starts", home / ".ram-starts-mib"
        booked_mib = {}
        try:
            for entry in rows(sizes):
                if len(entry) == 2 and entry[1].isdecimal() and 0 < int(entry[1]) <= 1310720:
                    booked_mib[float(entry[0])] = int(entry[1])
        except (OSError, ValueError):
            pass  # The timestamp ledger still charges 1 GiB for missing sizes.
        starts = [(t, booked_mib.get(t, 1024)) for t in (float(stamp) for stamp, in rows(ledger))
                  if 0 <= now - t < 20]
        booked = sum(mib for _, mib in starts)
        text = Path(os.getenv("FCC_PROC_MEMINFO", "/proc/meminfo")).read_text()
        match = re.search(r"^MemAvailable:\s+(\d+)", text, re.M)
        if not match:
            raise ValueError("missing MemAvailable")
        free = int(match[1]) // 1024
        available = free - booked - need * planned
        drop = falling(home, time.monotonic(), free)
        psi = pressure()
        stall = psi or 0
        gap = 20 if available < 8192 or stall >= 2 or disk < 10240 else 5 if available < 12288 else 0
        mode = "single" if gap == 20 else "gradual" if gap else "full"
        if free < 4096:
            mode = "critical"
        elif disk < 4096:
            mode = "disk hold"
        elif stall >= 5:
            mode = "PSI hold"
        elif available - need < floor:
            mode = "hold"
        elif drop and available - drop - need < floor:
            mode = "falling hold"
        elif starts and now - starts[-1][0] < gap:
            mode += " wait"
        elif action == "start":
            # Only cover startup lag. MemAvailable then reflects the real process.
            # Stamped here: time spent measuring must not shorten the booking or the gap.
            entries = [*starts, (time.monotonic(), need)]
            save(sizes, [f"{t} {mib}" for t, mib in entries])
            save(ledger, [t for t, _ in entries])
        summary = (f"{mode} · {free / 1024:.1f}G free · {round(booked / 1024, 1):g}G booked · PSI "
                   + ("unknown" if psi is None else f"{psi:.1f}%"))
        if disk < 10240:
            summary += f" · disk {disk / 1024:.1f}G free"
        if action == "status":
            return summary
        return "" if mode in ("full", "gradual", "single") else "low memory: " + summary


if __name__ == "__main__":
    try:
        result = budget(Path(sys.argv[1]), sys.argv[2], int(sys.argv[3]),
                        int(sys.argv[4]) if len(sys.argv) > 4 else 0)
    except (OSError, ValueError):
        result = "low memory: guard unavailable"
    if result:
        print(result)
