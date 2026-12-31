#!/usr/bin/env python3
"""Local launch budget shared by the FCC sessions of one user. Never signals workers."""
import fcntl
import os
import re
import sys
import tempfile
import time
from pathlib import Path


def pressure():
    try:
        text = Path(os.getenv("FCC_PROC_PRESSURE", "/proc/pressure/memory")).read_text()
    except OSError:
        return 0
    return max((float(v) for v in re.findall(r"^full avg10=(\d+(?:\.\d+)?)", text, re.M)), default=0)


def budget(home, action, minimum, planned=0):
    # Keep one lock across the final measurement and the reservation, even across worker roots.
    fd = os.open(home / ".ram-lock", os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd, "r+") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        now = time.monotonic()
        ledger = home / ".ram-starts"
        try:
            with os.fdopen(os.open(ledger, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)) as entries:
                starts = [t for t in map(float, entries) if 0 <= now - t < 20]
        except FileNotFoundError:
            starts = []
        text = Path(os.getenv("FCC_PROC_MEMINFO", "/proc/meminfo")).read_text()
        match = re.search(r"^MemAvailable:\s+(\d+)", text, re.M)
        if not match:
            raise ValueError("missing MemAvailable")
        free = int(match[1]) // 1024
        available = free - 1024 * (len(starts) + planned)
        psi = pressure()
        gap = 20 if available < 8192 or psi >= 2 else 5 if available < 12288 else 0
        mode = "single" if gap == 20 else "gradual" if gap else "full"
        if free < 4096:
            mode = "critical"
        elif psi >= 5:
            mode = "PSI hold"
        elif available - 1024 < max(6144, minimum):
            mode = "hold"
        elif starts and now - starts[-1] < gap:
            mode += " wait"
        elif action == "start":
            # Only cover startup lag. MemAvailable then reflects the real process.
            pending = tempfile.NamedTemporaryFile(mode="w", dir=home, delete=False)
            try:
                with pending:
                    pending.writelines(f"{t}\n" for t in [*starts, now])
                os.replace(pending.name, ledger)
            finally:
                Path(pending.name).unlink(missing_ok=True)
        summary = f"{mode} · {free / 1024:.1f}G free · {len(starts)}G booked · PSI {psi:.1f}%"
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
