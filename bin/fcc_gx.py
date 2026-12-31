#!/usr/bin/env python3
"""Read-only, rate-limited bridge to the installed GitGuardex heavy queue."""
import fcntl
import json
import os
import stat
from pathlib import Path
import subprocess
import sys
import time


def reserve_mib(home):
    """Leave GX's reserve plus its active job estimates free, never lower FCC's floor."""
    try:
        fd = os.open(home / ".gx-budget", os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
        with os.fdopen(fd, "r+b") as cache:
            info = os.fstat(fd)
            if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
                return 0
            fcntl.flock(cache, fcntl.LOCK_EX)
            saved = cache.read(96).split()
            now = int(time.monotonic())
            fallback = last_good = 0
            if len(saved) in (2, 3) and all(s.isdigit() for s in saved):
                last_good = int(saved[2] if len(saved) == 3 else saved[0])
                if 0 <= now - last_good < 300:
                    fallback = int(saved[1])
                if 0 <= now - int(saved[0]) < 30:
                    return fallback
            value = 0
            try:
                report = json.loads(subprocess.check_output(
                    ["gx", "mem-doctor", "--json"], cwd=home, timeout=4,
                    stdin=subprocess.DEVNULL, stderr=subprocess.DEVNULL))
                if not isinstance(report, dict) or type(report.get("enabled")) is not bool:
                    raise ValueError("invalid GX report")
                if report["enabled"]:
                    amounts = [report.get(k) for k in ("reserveBytes", "activeNeedBytes")]
                    if not all(type(n) is int and n >= 0 for n in amounts):
                        raise ValueError("invalid GX amounts")
                    value = (sum(amounts) + 1048575) // 1048576
                last_good = now
            except (OSError, ValueError, subprocess.SubprocessError):
                value = fallback
            cache.seek(0)
            cache.truncate()
            cache.write(f"{now} {value} {last_good}\n".encode())
            return value
    except (OSError, ValueError):
        return 0


if __name__ == "__main__":
    print(reserve_mib(Path(sys.argv[1])))
