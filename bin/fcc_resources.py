#!/usr/bin/env python3
"""Opt-in memory learning for FCC jobs: integer peaks per kind only. Never signals processes."""
import fcntl
import os
import sys
import tempfile
import time
from pathlib import Path

KINDS = ("claude", "codex", "free")
INITIAL = 1024
FLOOR = 256
LIMIT = 1024 * 1024  # MiB; anything larger is corrupt data
RECENT = 20
TRUSTED = 5  # observations needed before the estimate may drop below INITIAL


def number(text):
    try:
        value = int(text)
    except ValueError:
        return 0
    return value if 0 < value <= LIMIT else 0


def pid_of(text):
    try:
        return int(text)  # pid_max reaches 4194304, above the MiB limit
    except ValueError:
        return 0


def stat(proc, pid):
    """(process group, resident pages), or None when gone or malformed."""
    try:
        # The command name may hold spaces and parentheses; fields start after the last one.
        fields = (proc / str(pid) / "stat").read_bytes().rsplit(b")", 1)[1].split()
        return int(fields[2]), max(int(fields[21]), 0)
    except (OSError, ValueError, IndexError):
        return None


def rss_mib(pid, snapshot=None):
    """Summed RSS of the process group of pid, rounded up to MiB; 0 when unknown."""
    if pid <= 1:
        return 0
    proc = Path(os.getenv("FCC_PROC", "/proc"))
    own = stat(proc, pid)
    group = own[0] if own else pid  # an exited leader can leave its group behind
    if group <= 1:
        return 0
    if snapshot is None:
        snapshot = {}
    if not snapshot:
        try:
            names = os.listdir(proc)
        except OSError:
            return 0
        for name in names:
            entry = stat(proc, name) if name.isdigit() else None
            if entry:
                pgid, pages = entry
                snapshot[pgid] = snapshot.get(pgid, 0) + pages
    size = snapshot.get(group, 0) * os.sysconf("SC_PAGE_SIZE")
    return -(-size // (1024 * 1024))


def peaks(home, kind):
    if kind not in KINDS:
        raise ValueError("unknown kind")
    try:
        fd = os.open(Path(home) / f".ram-peaks-{kind}", os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        with os.fdopen(fd, "rb") as data:
            # A peak too large to admit a successor cannot age out by count alone.
            if not 0 <= time.time() - os.fstat(fd).st_mtime < 3600:
                return []
            lines = (data.read(65536) or b"").split()
    except OSError:
        return []
    return [v for v in map(number, lines) if v][-RECENT:]


def estimate(home, kind):
    """Highest recent peak plus a quarter; never below INITIAL until enough jobs were seen."""
    seen = peaks(home, kind)
    if not seen:
        return INITIAL
    high = max(seen)
    return max(high + (high + 3) // 4, FLOOR if len(seen) >= TRUSTED else INITIAL)


def record(home, kind, peak):
    if kind not in KINDS:
        raise ValueError("unknown kind")
    peak = number(peak)
    if not peak:
        return
    home = Path(home)
    fd = os.open(home / ".ram-peaks-lock", os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd, "r+") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        seen = [*peaks(home, kind), peak][-RECENT:]
        pending = tempfile.NamedTemporaryFile(mode="w", dir=home, delete=False)  # mode 0600
        try:
            with pending:
                pending.writelines(f"{v}\n" for v in seen)
            os.replace(pending.name, home / f".ram-peaks-{kind}")
        finally:
            Path(pending.name).unlink(missing_ok=True)


def main(args):
    if len(args) == 5 and args[0] == "sample" and args[2] in KINDS:
        print(max(rss_mib(pid_of(args[3])), number(args[4])))
    elif len(args) == 4 and args[0] == "record" and args[2] in KINDS:
        try:
            record(args[1], args[2], args[3])
        except OSError:
            return 1
    else:
        print("usage: fcc_resources.py sample HOME KIND PID PREVIOUS_MAX | record HOME KIND PEAK",
              file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
