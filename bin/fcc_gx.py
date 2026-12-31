#!/usr/bin/env python3
"""Read-only, rate-limited bridge to the installed GitGuardex heavy queue."""
import fcntl
import json
import os
from pathlib import Path
import subprocess
import sys
import time


def reserve_mib(home):
    """Leave GX's reserve plus its active job estimates free, never lower FCC's floor."""
    try:
        fd = os.open(home / ".gx-budget", os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
        with os.fdopen(fd, "r+") as cache:
            fcntl.flock(cache, fcntl.LOCK_EX)
            saved = cache.read(96).split()
            now = int(time.monotonic())
            fallback = 0
            if len(saved) == 2 and all(s.isdecimal() for s in saved):
                if 0 <= now - int(saved[0]) < 30:
                    return int(saved[1])
                if 0 <= now - int(saved[0]) < 300:
                    fallback = int(saved[1])
            value = 0
            try:
                report = json.loads(subprocess.check_output(
                    ["gx", "mem-doctor", "--json"], cwd=home, timeout=4,
                    stdin=subprocess.DEVNULL, stderr=subprocess.DEVNULL))
                if not isinstance(report, dict) or type(report.get("enabled")) is not bool:
                    return fallback
                if report["enabled"]:
                    amounts = [report.get(k) for k in ("reserveBytes", "activeNeedBytes")]
                    if not all(type(n) is int and n >= 0 for n in amounts):
                        return fallback
                    value = (sum(amounts) + 1048575) // 1048576
            except (OSError, ValueError, subprocess.SubprocessError):
                return fallback
            cache.seek(0)
            cache.truncate()
            cache.write(f"{now} {value}\n")
            return value
    except (OSError, ValueError):
        return 0


if __name__ == "__main__":
    print(reserve_mib(Path(sys.argv[1])))
