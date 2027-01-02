#!/usr/bin/env python3
"""Private cross-session activity registry from FCC job metadata and mission states.

Read-only on the worker folder: it takes no locks and never opens prompts or logs.
Repository and session identities are hashed.
"""
import argparse
import hashlib
import json
import os
import re
import stat
import sys
import tempfile
import time
from pathlib import Path

META_BYTES = 65536
STATE_BYTES = 1024 * 1024
MAX_WARNINGS = 100
ACTIVE = ("starting", "queued", "running", "checking", "unknown")
SERVER_STATES = ("queued", "running", "checking", "unknown", "done", "failed", "stopped")
MISSION_STATES = ("queued", "running", "paused", "ready", "publishing", "published", "discussing",
                  "reviewing", "done", "failed", "blocked", "recovery", "stopped")


def digest(value):
    return hashlib.sha256(value.encode("utf-8", "surrogateescape")).hexdigest()[:12] if value else None


def shown(value, limit=200):
    """Text fit for output: short, printable and nothing that looks like a credential."""
    from fcc_quality import _SECRET
    if not isinstance(value, str) or not value:
        return None
    return value if len(value) <= limit and value.isprintable() and not _SECRET.search(value) else "[redacted]"


def when(value):
    try:
        number = float(value)
    except (TypeError, ValueError, OverflowError):
        return None
    return int(number) if 0 < number < 1e11 else None


def read_own(path, limit):
    """(text, mtime) of a regular file of this user, at most limit bytes; else None."""
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        with open(fd, "rb") as handle:
            info = os.fstat(fd)
            if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_size > limit:
                return None
            return handle.read(limit).decode("utf-8", "replace"), info.st_mtime
    except OSError:
        return None


def whole(path):
    """read_own of a record; None also when its writing was cut off (every writer ends with a newline)."""
    found = read_own(path, META_BYTES)
    return found if found and found[0].endswith("\n") else None


def fields(text):
    found = {}
    for line in text.split("\n"):
        key, sep, value = line.partition("=")
        if sep:
            found.setdefault(key, []).append(value)
    return found


def last(found, key):
    return found.get(key, [""])[-1]


def own_dirs(path, unreadable=None):
    """Folders of this user directly in path, symlinks and hidden names left out. What could not be looked at
    goes into unreadable; what is gone meanwhile does not."""
    failed = [] if unreadable is None else unreadable
    try:
        if os.lstat(path).st_uid != os.getuid() or os.path.islink(path):
            return
        with os.scandir(path) as entries:
            for entry in entries:
                try:
                    if (not entry.name.startswith(".") and entry.is_dir(follow_symlinks=False)
                            and entry.stat(follow_symlinks=False).st_uid == os.getuid()):
                        yield Path(entry.path), entry.stat(follow_symlinks=False).st_mtime
                except FileNotFoundError:
                    continue
                except OSError:
                    failed.append(entry.name)
    except FileNotFoundError:
        return
    except OSError:
        failed.append(Path(path).name)


def record(kind, ident, meta, owns, status, finished):
    repo, scope = last(owns, "owns_repo"), "origin"
    if not repo:
        repo, scope = last(meta, "dir"), "dir"
    return dict(kind=kind, id=shown(ident), name=shown(last(meta, "name"), 48),
                repository=dict(scope=scope, hash=digest(repo)) if repo else None,
                session=digest(last(meta, "session")), status=status, active=status in ACTIVE,
                started=when(last(meta, "started") or last(meta, "since")), finished=when(finished),
                # Raw values, only for comparing; publish() removes them.
                _repo=repo, _claims=owns.get("owns", []), _sure=scope == "origin")


def local_jobs(root, limit, now, unreadable):
    import fcc_board as board
    open_jobs, ended = [], []
    for folder, mtime in own_dirs(root, unreadable):
        (ended if os.path.exists(folder / "exit") else open_jobs).append((mtime, folder))
    ended.sort(reverse=True)
    # Unfinished jobs are never cut: their claims can collide.
    for _, folder in open_jobs + ended[:limit]:
        found = whole(folder / "meta")
        if not found:
            # An unfinished job may hold claims nobody can see: say so instead of leaving it out.
            if folder.is_dir() and not os.path.exists(folder / "exit"):
                unreadable.append(folder.name)
            continue
        meta = fields(found[0])
        status = board.status(folder)
        exit_file = read_own(folder / "exit", 64)
        started = when(last(meta, "started"))
        if not exit_file and not os.path.lexists(folder / "pid") and started and 0 <= now - started < 60:
            status = "starting"  # the detached worker has not written its pid yet
        item = record("job", folder.name, meta, meta, status, exit_file[1] if exit_file else None)
        mission = read_own(folder / "mission", 256)
        item["mission"] = shown(mission[0].strip(), 48) if mission else None
        yield item


def server_jobs(root, limit, unreadable):
    folder = root / ".server"
    records = []
    try:
        if folder.is_symlink():
            unreadable.append(folder.name)
            return
        with os.scandir(folder) as entries:
            for entry in entries:
                if not entry.name.startswith("."):
                    records.append(entry.name)
    except FileNotFoundError:
        return
    except OSError:
        unreadable.append(folder.name)
        return
    ended = []
    for name in records:
        found = whole(folder / name)
        if not found:
            if os.path.lexists(folder / name):
                unreadable.append(name)
            continue
        meta = fields(found[0])
        status = last(meta, "state") if last(meta, "state") in SERVER_STATES else "unknown"
        claims = folder / f".{name}.owns"
        owns = whole(claims)
        if not owns and status in ACTIVE and os.path.lexists(claims):
            unreadable.append(name)
        item = record("server", name, meta, fields(owns[0]) if owns else {}, status, None)
        if item["active"]:
            yield item
        else:
            ended.append((found[1], name, item))
    for _, _, item in sorted(ended, key=lambda row: row[:2], reverse=True)[:limit]:
        yield item


def missions(root, limit):
    def status(value):
        return value if value in MISSION_STATES else "unknown"

    found = sorted(own_dirs(root / ".missions"), key=lambda row: row[1], reverse=True)
    for folder, _ in found[:limit]:
        state = read_own(folder / "state.json", STATE_BYTES)
        if not state:
            continue
        try:
            data = json.loads(state[0])
            jobs = [dict(name=shown(name, 48), status=status(job.get("status")), started=when(job.get("started")))
                    for name, job in data["jobs"].items()]
            session, repo = data.get("session"), data.get("repo")
            yield dict(id=shown(folder.name, 48), status=status(data.get("status")), updated=when(state[1]),
                       session=digest(session) if isinstance(session, str) else None,
                       repository=dict(scope="gitdir", hash=digest(repo)) if repo and isinstance(repo, str) else None,
                       jobs=jobs)
        except (ValueError, KeyError, TypeError, AttributeError, RecursionError):
            continue


def overlap(a, b):
    a, b = a.rstrip("/").casefold(), b.rstrip("/").casefold()
    return a == b or "." in (a, b) or a.startswith(b + "/") or b.startswith(a + "/")


def collisions(jobs):
    """Pairs of active jobs whose claims overlap in the same repository."""
    active = sorted((j for j in jobs if j["active"] and j["_repo"]), key=lambda j: (j["_repo"], str(j["id"])))
    warnings = []
    for i, one in enumerate(active):
        for other in active[i + 1:]:
            if one["_repo"] != other["_repo"]:
                break
            paths = sorted({shown(max(a, b, key=len)) for a in one["_claims"] for b in other["_claims"]
                            if a and b and overlap(a, b)})
            if not paths:
                continue
            if len(warnings) == MAX_WARNINGS:
                return warnings, True
            warnings.append(dict(repository=one["repository"]["hash"], jobs=[one["id"], other["id"]],
                                 paths=paths, same_session=bool(one["session"]) and one["session"] == other["session"]))
    return warnings, False


def publish(job):
    claims = [shown(path) for path in job["_claims"] if path]
    return dict({k: v for k, v in job.items() if not k.startswith("_")}, claims=claims)


def build(root, limit=256, now=None):
    """Registry of the worker folder root. Raises ValueError unless it is this user's folder."""
    root = Path(root).resolve()
    if not root.is_dir() or root.stat().st_uid != os.getuid():
        raise ValueError("worker folder is missing or not owned by this user")
    now = time.time() if now is None else now
    os.listdir(root)  # an unlistable folder is an error, not an empty registry
    unreadable = []
    jobs = list(local_jobs(root, limit, now, unreadable)) + list(server_jobs(root, limit, unreadable))
    jobs.sort(key=lambda j: (not j["active"], -(j["started"] or 0), str(j["id"])))
    # Claims without their repository are compared by folder only: another checkout of it would be missed.
    unreadable += [str(j["id"]) for j in jobs if j["active"] and j["_claims"] and not j["_sure"]]
    warnings, truncated = collisions(jobs)
    return dict(version=1, generated=int(now), jobs=[publish(j) for j in jobs],
                missions=list(missions(root, limit)), warnings=warnings, warnings_truncated=truncated,
                # complete false: the warnings may miss a writer, namely one of these records.
                complete=not unreadable, unreadable=sorted(shown(name, 48) for name in unreadable)[:MAX_WARNINGS])


def output_path(out, root):
    """out with its folder resolved. Raises ValueError inside a subfolder of root, where the records are."""
    out, root = Path(out), Path(root).resolve()
    target = Path(os.path.realpath(out.parent), out.name)
    # Both the entry that gets replaced and what it may point to.
    for path in (target, Path(os.path.realpath(out))):
        if any(os.path.exists(p) and os.path.samefile(p, root) for p in path.parent.parents):
            raise ValueError("--out must not be inside a job or mission record folder")
    return target


def write_private(path, text):
    """Replace path atomically with a file only this user can read."""
    path = Path(path)
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    fd, temp = tempfile.mkstemp(dir=path.parent, prefix=".registry-")  # mkstemp: mode 0600
    try:
        with open(fd, "w") as out:
            out.write(text)
        os.replace(temp, path)
    finally:
        if os.path.lexists(temp):
            os.unlink(temp)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", required=True, type=Path, help="FCC worker folder, e.g. ~/.fcc/workers")
    parser.add_argument("--out", type=Path, help="write the JSON to this private (0600) file, not to stdout")
    parser.add_argument("--limit", type=int, default=256,
                        help="newest finished jobs, and newest missions, to list (default 256); unfinished jobs are all listed")
    args = parser.parse_args(argv)
    if args.limit < 0:
        parser.error("--limit must not be negative")
    try:
        text = json.dumps(build(args.root, args.limit)) + "\n"
        if args.out:
            write_private(output_path(args.out, args.root), text)
        else:
            sys.stdout.write(text)
    except (OSError, ValueError) as error:
        print(f"fcc_registry2: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    # -I leaves the script folder off the import path.
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    sys.exit(main())
