#!/usr/bin/env python3
"""Private per-session priority queue, no shell commands from queue data."""
import fcntl
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time


def queue(root, session):
    folder = root/".queue"/hashlib.sha256(session.encode()).hexdigest()
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    return folder


def enqueue(folder, name, manifest, priority, identity):
    data = dict(name=name, manifest=manifest, priority=priority, created=time.time_ns(),
                cwd=str(Path.cwd()), identity=identity)
    with tempfile.NamedTemporaryFile(mode="w", dir=folder) as temp:
        json.dump(data, temp)
        temp.flush()
        os.link(temp.name, folder/(name+".json"))


def entries(folder):
    rows = (json.loads(path.read_text()) for path in folder.glob("*.json") if not path.is_symlink())
    return sorted(rows, key=lambda row: (-row["priority"], row["created"]))


def drain(folder, launcher, capacity):
    with (folder/"lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise SystemExit(75) from None
        for row in entries(folder):
            if not capacity()["slots"]:
                raise SystemExit(75)
            path = folder/(row["name"]+".json")
            if path.parent != folder or not path.is_file():
                raise ValueError("invalid queue entry")
            # Verify inside the target checkout, before creating any workers.
            with tempfile.NamedTemporaryFile(mode="w", dir=folder) as temp:
                json.dump(row["manifest"], temp)
                temp.flush()
                result = subprocess.run([launcher, "mission", "start", row["name"], temp.name,
                                         "--jobs", "auto", "--repair"], cwd=row["cwd"],
                                        env=dict(os.environ, FCC_QUEUED_IDENTITY=json.dumps(row["identity"])),
                                        pass_fds=(lock.fileno(),))
            if result.returncode == 75:
                raise SystemExit(75)
            if result.returncode:
                raise ValueError("queue stopped; inspect mission before removing "+row["name"])
            path.unlink()
