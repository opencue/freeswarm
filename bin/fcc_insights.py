#!/usr/bin/env python3
"""Opt-in shared memory, job measurements and recovery advice for FCC.

Nothing calls this unless you do. It never signals processes, retries jobs, runs text
from any file or stores prompts or transcripts. State: $FCC_HOME/pilot (private).
"""
import argparse
import contextlib
import fcntl
import hashlib
import json
import os
import re
import stat
import subprocess
import sys
import tempfile
import time
from pathlib import Path

MEMORY_TYPES = ("handoff", "map", "lesson")
TEXT_MAX, ENTRIES_MAX, REPOS_MAX, LEDGER_MAX, HEAL_MAX = 2000, 50, 64, 2000, 50
RECENT, STALL_S, OLD_S = 20, 900, 14 * 86400
WORD = re.compile(r"[a-z][a-z0-9-]{0,31}\Z")
IDENT = re.compile(r"[A-Za-z0-9][A-Za-z0-9_.-]{0,120}\Z")
SECRET = re.compile(
    r"-----BEGIN [A-Z ]*PRIVATE KEY|\b(sk|rk)-[A-Za-z0-9_-]{16,}|\bgh[pousr]_[A-Za-z0-9]{20,}"
    r"|\bgithub_pat_\w{20,}|\bAKIA[0-9A-Z]{16}|\bAIza[\w-]{30,}|\bxox[baprs]-[\w-]{10,}|\beyJ[\w-]{10,}\.eyJ"
    r"|(?i:\bbearer\s+[\w.~+/-]{16,}|(password|passwd|secret|token|api[_-]?key)[\"']?\s*[:=]\s*\S{6,})"
    r"|://[^/\s:]+:[^/\s@]+@")
EXITS = {2: "task-dir", 3: "check", 4: "screenshots", 75: "not-started", 124: "timeout",
         125: "stalled", 126: "denied", 130: "stopped"}
ADVICE = {
    "timeout": "split the task into smaller ones or raise -t",
    "stalled": "try another free model with -m",
    "denied": "check which tool was refused; widen -a only if the task needs it",
    "check": "read check.log and tighten the acceptance criteria before retrying",
    "screenshots": "check the page and browser before retrying",
    "not-started": "wait for memory and load, or use pilot eco mode",
    "task-dir": "verify the task directory still exists and is the intended one",
    "stopped": "it was stopped on purpose; confirm it is still wanted",
    "error": "read fcc-worker result ID, then narrow the task or name the files",
}


def fcc_home():
    return Path(os.environ.get("FCC_HOME") or Path.home() / ".fcc")


def workers_root():
    return Path(os.environ.get("FCC_WORKER_DIR") or fcc_home() / "workers")


def pilot(create=False):
    folder = fcc_home() / "pilot"
    if folder.is_symlink() or (folder / "memory").is_symlink() or (folder / "checkpoints").is_symlink():
        raise ValueError("pilot state must not be a symlink")
    if create:
        for path in (folder, folder / "memory", folder / "checkpoints"):
            path.mkdir(mode=0o700, parents=True, exist_ok=True)
            os.chmod(path, 0o700)
    return folder


def read(path, limit=1 << 22, tail=False):
    """Bytes of a regular file, never through a link; None when unavailable."""
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        with os.fdopen(fd, "rb") as stream:
            info = os.fstat(fd)
            if not stat.S_ISREG(info.st_mode):
                return None
            if tail:
                stream.seek(max(0, info.st_size - limit))
            return stream.read(limit)
    except OSError:
        return None


def load(path):
    raw = read(path)
    if raw is None and os.path.lexists(path):
        raise ValueError("unreadable insights file")
    try:
        data = json.loads(raw or b"")
    except (ValueError, RecursionError):
        return {}
    return data if isinstance(data, dict) else {}


def save(path, data):
    old = read(path)
    if old is not None:
        try:
            json.loads(old)
        except (ValueError, RecursionError):
            os.replace(path, f"{path}.corrupt")  # keep what could not be read
    encoded = json.dumps(data).encode()
    if len(encoded) > 1 << 22:
        raise ValueError("insights store exceeds 4 MiB")
    with tempfile.NamedTemporaryFile("wb", dir=path.parent, prefix=".tmp-", delete=False) as temp:
        temp.write(encoded)
    os.replace(temp.name, path)


@contextlib.contextmanager
def locked():
    folder = pilot(create=True)
    fd = os.open(folder / ".lock", os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd, "r+") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        yield folder


def digest(*parts):
    return hashlib.sha256("\0".join(parts).encode("utf-8", "surrogateescape")).hexdigest()[:24]


# ── Shared memory ─────────────────────────────────────────────────────────────

def git(folder, *args):
    result = subprocess.run(["git", "-C", str(folder), "-c", "core.fsmonitor=false", *args],
                            env={k: v for k, v in os.environ.items() if not k.startswith("GIT_")},
                            capture_output=True, timeout=60)
    if result.returncode:
        raise ValueError("not a git repository with a commit")
    return result.stdout


def file_hash(path):
    try:
        if path.is_symlink():
            return digest("link", os.readlink(path))
        if not path.is_file():
            return "absent"
        total = hashlib.sha256()
        with path.open("rb") as stream:
            total.update(str(os.fstat(stream.fileno()).st_mode & 0o111).encode())
            for chunk in iter(lambda: stream.read(65536), b""):
                total.update(chunk)
        return total.hexdigest()
    except OSError:
        return "unreadable"


def repo_state(folder):
    """(top, repository key, fingerprint of HEAD and every uncommitted change)."""
    top = Path(os.fsdecode(git(folder, "rev-parse", "--show-toplevel").rstrip(b"\n")))
    common = os.fsdecode(git(top, "rev-parse", "--git-common-dir").rstrip(b"\n"))
    head = git(top, "rev-parse", "--verify", "HEAD").decode().strip()
    seen = hashlib.sha256(head.encode())
    index = git(top, "ls-files", "--stage", "-z")
    if any(entry.startswith(b"160000 ") for entry in index.split(b"\0")):
        raise ValueError("exact shared notes require a checkout without submodules")
    seen.update(index)
    # Do not ask Git to compare working tree bytes: that can invoke repository clean filters.
    for name in git(top, "ls-files", "--cached", "--others", "--exclude-standard", "-z").split(b"\0"):
        if name:
            path = top / os.fsdecode(name)
            if path.parent.resolve() != path.parent:
                raise ValueError("cannot fingerprint redirected working-tree paths")
            seen.update(name + b"\0" + file_hash(path).encode())
    return top, digest(os.path.realpath(top / common)), seen.hexdigest()


def fresh(entry, top, mark):
    """Lessons outlive commits unless a named file changed; the rest is for one exact state."""
    if entry.get("type") != "lesson" and entry.get("state") != mark:
        return False
    for name, old in entry.get("files", {}).items():
        path = top / name
        if not path.is_relative_to(top) or path.resolve() != path or file_hash(path) != old:
            return False
    return True


def memory_add(folder, kind, text, files=(), reviewed=False):
    if not reviewed:
        raise ValueError("only reviewed notes are stored: read it, then pass --reviewed")
    text = text.strip()
    if kind not in MEMORY_TYPES or not text or len(text) > TEXT_MAX:
        raise ValueError(f"need a type of {MEMORY_TYPES} and 1..{TEXT_MAX} characters")
    if SECRET.search(text) or re.search(r'"type"\s*:', text):
        raise ValueError("refused: looks like a secret or a raw transcript")
    top, key, mark = repo_state(folder)
    named = {}
    if len(files) > 20:
        raise ValueError("at most 20 file dependencies")
    for name in files:
        path = (top / name).resolve()
        if path != (top / name).absolute() or not path.is_relative_to(top.resolve()) or not path.is_file():
            raise ValueError("--file must name a file inside the repository")
        named[str(path.relative_to(top.resolve()))] = file_hash(path)
    entry = {"type": kind, "text": text, "files": named, "state": mark, "at": int(time.time())}
    with locked() as home:
        path = home / "memory" / f"{key}.json"
        rows = [r for r in load(path).get("entries", []) if (r.get("type"), r.get("text")) != (kind, text)]
        rows.append(entry)
        if len(rows) > ENTRIES_MAX:  # stale ones go first, then the oldest
            rows.sort(key=lambda r: (fresh(r, top, mark), r.get("at", 0)))
            rows = rows[-ENTRIES_MAX:]
        common = os.path.realpath(top / os.fsdecode(git(top, "rev-parse", "--git-common-dir").rstrip(b"\n")))
        save(path, {"common": common, "entries": rows})
        others = sorted((p for p in path.parent.glob("*.json") if p != path), key=lambda p: p.stat().st_mtime)
        for old in others[:max(0, len(others) + 1 - REPOS_MAX)]:
            old.unlink(missing_ok=True)


def memory_show(folder):
    top, key, mark = repo_state(folder)
    rows = load(pilot() / "memory" / f"{key}.json").get("entries", [])
    good = [r for r in rows if fresh(r, top, mark)]
    return {"entries": [{"type": r["type"], "text": r["text"], "files": sorted(r.get("files", {}))} for r in good],
            "stale_hidden": len(rows) - len(good)}


# ── Measurements ──────────────────────────────────────────────────────────────

def pairs(data):
    found = {}
    for line in (data or b"").decode("utf-8", "replace").split("\n"):
        key, sep, value = line.partition("=")
        if sep:
            found[key] = value
    return found


def meta_of(folder):
    meta = pairs(read(folder / "meta", 65536))
    policy = pairs(read(folder.parent / ".checks" / f"{folder.name}.policy", 65536))
    # Jobs can append to meta; the launch record wins for what it holds.
    meta.update({k: v for k, v in policy.items() if k in ("dir", "allow", "kind", "name", "account")})
    return meta


def alive(folder):
    """True, False, or None when the worker has not written its process id."""
    text = (read(folder / "pid", 32) or b"").strip()
    if not re.fullmatch(rb"[1-9][0-9]{0,8}", text):
        return None
    try:
        os.kill(int(text), 0)  # signal 0 only asks whether the process exists
    except ProcessLookupError:
        return False
    except OSError:
        pass
    return True


def exit_code(folder):
    text = (read(folder / "exit", 16) or b"").strip()
    return int(text) if re.fullmatch(rb"[0-9]{1,3}", text) else None


def mtime(path):
    try:
        return path.lstat().st_mtime
    except OSError:
        return None


def tokens_of(folder):
    # Earlier attempts move to other files; a partial count would look like a real total.
    if any((folder / name).exists() for name in ("fcc.json", "first.json", "critic.json")):
        return None
    data = read(folder / "out.json", 65537) or b""
    if len(data) > 65536:
        return None
    total = 0
    for line in data.splitlines():
        if b'"usage"' not in line:
            continue
        try:
            event = json.loads(line)
            usage = event.get("usage") or event.get("turn", {}).get("usage")
            counts = [usage["input_tokens"], usage["output_tokens"], usage.get("cache_read_input_tokens", 0),
                      usage.get("cache_creation_input_tokens", 0)]
        except (ValueError, KeyError, TypeError, AttributeError, RecursionError):
            return None
        if not all(type(n) is int and 0 <= n < 10**15 for n in counts):
            return None
        if event.get("type") == "result":
            return sum(counts) or None  # Provider aggregate, not another turn.
        total += sum(counts)
    return total or None


def local_row(folder):
    meta = meta_of(folder)
    kind = meta.get("kind", "")
    paid = meta.get("phase") == "claude" or bool(meta.get("account")) or meta.get("model") == "claude"
    code = exit_code(folder)
    end = mtime(folder / "exit")
    started = meta.get("started", "")
    attempts = (read(folder / "attempts.log", 65536, tail=True) or b"").count(b" lane=")
    row = {"id": folder.name, "kind": kind if WORD.match(kind) else "task", "engine": "paid" if paid else "free",
           "code": code, "at": end, "duration_s": None, "peak_mib": None, "tokens": None, "accepted": None,
           "rework": attempts > 1 or meta.get("repair", "") not in ("", "not started")}
    if code is not None:
        if end is not None and re.fullmatch("[0-9]{1,12}", started) and end >= int(started):
            row["duration_s"] = int(end - int(started))
        row["tokens"] = tokens_of(folder)
        row["accepted"] = {"pass": True, "fail": False}.get(meta.get("check_result"))
    return row, digest(folder.name, started)


def cloud_row(path):
    if path.is_dir():
        meta = pairs(read(path / "job", 65536))
        if not meta:
            return None
        state = (read(path / "state", 32) or b"").decode(errors="replace").strip()
        at = mtime(path / "state")
    else:
        meta = pairs(read(path, 65536))
        if Path(meta.get("script", "")).name != "fcc-cloud":
            return None
        state, at = meta.get("state"), mtime(path)
    code = {"done": 0, "failed": 1, "stopped": 130}.get(state)
    kind = meta.get("kind", "")
    return ({"id": path.name, "kind": kind if WORD.match(kind) else "task", "engine": "cloud", "code": code, "at": at,
             "duration_s": None, "peak_mib": None, "tokens": None, "accepted": None, "rework": False},
            digest("cloud", path.name))


def scan():
    """Ledger key -> row for every worker and cloud job on disk."""
    root, found = workers_root(), {}
    for base, make in ((root, local_row), (root / ".server", cloud_row), (root / ".cloud", cloud_row)):
        try:
            paths = sorted(base.iterdir())
        except OSError:
            continue
        for path in paths:
            if path.name.startswith(".") or path.is_symlink() or not IDENT.match(path.name):
                continue
            if make is local_row and not (path.is_dir() and (path / "meta").is_file()):
                continue
            made = make(path)
            if made:
                found[made[1]] = made[0]
    return found


def merged():
    """Kept rows, updated from disk; what was recorded by hand wins."""
    data = load(pilot() / "metrics.json")
    rows = dict(data.get("jobs", {}))
    rows.update(scan())
    for key, seen in data.get("observed", {}).items():
        if key in rows:
            rows[key] = {**rows[key], **seen}
    return rows


def collect():
    """Keep finished jobs, so they still count after fcc-worker clean."""
    with locked() as home:
        data = load(home / "metrics.json")
        jobs = data.setdefault("jobs", {})
        disk = scan()
        done = {k: r for k, r in disk.items() if r["code"] is not None}
        jobs.update(done)
        keep = sorted(jobs, key=lambda k: jobs[k].get("at") or 0)[-LEDGER_MAX:]
        data["jobs"] = {k: jobs[k] for k in keep}
        data["observed"] = {k: v for k, v in data.get("observed", {}).items() if k in data["jobs"] or k in disk}
        save(home / "metrics.json", data)
    return len(done)


def record(job, peak=None, tokens=None, accepted=None, duration=None, kind=None, engine=None):
    """Add what FCC could not see. An unknown job needs kind and engine."""
    if not IDENT.match(job):
        raise ValueError("invalid job id")
    seen = {}
    for field, value, top in (("peak_mib", peak, 1 << 20), ("tokens", tokens, 10**15),
                              ("duration_s", duration, 10**8)):
        if value is not None:
            if not 0 < value < top:
                raise ValueError(f"{field} must be a positive number")
            seen[field] = value
    if accepted is not None:
        seen["accepted"] = accepted
    if kind is not None and not WORD.match(kind):
        raise ValueError("invalid kind")
    if engine not in (None, "free", "cloud"):
        raise ValueError("engine is free or cloud")
    if not seen:
        raise ValueError("nothing to record")
    collect()
    with locked() as home:
        data = load(home / "metrics.json")
        disk = scan()
        known = {**data["jobs"], **disk}
        keys = [k for k, r in known.items() if r["id"] == job]
        if keys:
            key = max(keys, key=lambda k: (k in disk, known[k].get("at") or 0))
            data["jobs"].setdefault(key, known[key])
        elif kind and engine:
            key = digest("manual", job)
            data["jobs"][key] = {"id": job, "kind": kind, "engine": engine, "code": None, "at": time.time(),
                                 "duration_s": None, "peak_mib": None, "tokens": None, "accepted": None,
                                 "rework": False}
        else:
            raise ValueError("unknown job: pass --kind and --engine")
        seen.update({k: v for k, v in (("kind", kind), ("engine", engine)) if v})
        data.setdefault("observed", {}).setdefault(key, {}).update(seen)
        save(home / "metrics.json", data)


def groups():
    found = {}
    for row in sorted(merged().values(), key=lambda r: r.get("at") or 0):
        if any(row.get(f) is not None for f in ("code", "accepted", "peak_mib", "tokens", "duration_s")):
            found.setdefault((row["kind"], row["engine"]), []).append(row)
    return found


def report(*, samples=None):
    """Numbers per kind and engine. None means unknown, never zero."""
    result = []
    for (kind, engine), rows in sorted((groups() if samples is None else samples).items()):
        ran = [r for r in rows if r.get("code") not in (None, 75, 130)]
        known = {f: [r[f] for r in rows if r.get(f) is not None]
                 for f in ("duration_s", "peak_mib", "tokens", "accepted")}
        duration, peaks, tokens, accepted = known.values()
        result.append({
            "kind": kind, "engine": engine, "jobs": len(rows),
            "succeeded": sum(r["code"] == 0 for r in ran), "failed": sum(r["code"] != 0 for r in ran),
            "not_run_or_stopped": sum(r.get("code") in (75, 130) for r in rows),
            "reworked": sum(bool(r.get("rework")) for r in rows),
            "accepted": sum(accepted) if accepted else None,
            "rejected": len(accepted) - sum(accepted) if accepted else None,
            "duration_s": round(sum(duration) / len(duration)) if duration else None, "duration_n": len(duration),
            "peak_mib": max(peaks) if peaks else None, "peak_n": len(peaks),
            "tokens": sum(tokens) if tokens else None, "tokens_n": len(tokens),
        })
    return result


def estimate(kind, engine, *, samples=None):
    """Highest of the recent observed peaks plus a quarter, in MiB; None when never observed."""
    rows = (groups() if samples is None else samples).get((kind, engine), [])
    peaks = [r["peak_mib"] for r in rows if r.get("peak_mib")][-RECENT:]
    return (max(peaks) * 5 + 3) // 4 if peaks else None


def score(kind, engine, *, samples=None):
    """0..1 over recent jobs: clean success 1, success after rework 0.5; None under three jobs."""
    values = []
    for row in (groups() if samples is None else samples).get((kind, engine), []):
        if row.get("code") in (75, 130) or (row.get("code") is None and row.get("accepted") is None):
            continue
        good = row.get("accepted") is not False and row.get("code") in (0, None)
        values.append((0.5 if row.get("rework") else 1.0) if good else 0.0)
    values = values[-RECENT:]
    return sum(values) / len(values) if len(values) >= 3 else None


# ── Recovery ──────────────────────────────────────────────────────────────────

def local_jobs():
    try:
        paths = sorted(workers_root().iterdir())
    except OSError:
        return []
    return [p for p in paths if not p.name.startswith(".") and not p.is_symlink() and IDENT.match(p.name)
            and p.is_dir() and (p / "meta").is_file()]


def health(now=None, stall=STALL_S):
    now = now or time.time()
    stalled, orphaned, streaks = [], [], {}
    for folder in sorted(local_jobs(), key=lambda p: mtime(p / "exit") or 0):
        meta, code, running = meta_of(folder), exit_code(folder), alive(folder)
        if code is None:
            if (folder / "queued").exists() and not (folder / "active").exists():
                continue
            started = meta.get("started", "")
            age = now - int(started) if re.fullmatch("[0-9]{1,12}", started) else None
            if running is False or (running is None and age is not None and age > 60):
                orphaned.append(folder.name)
            elif running:
                times = [mtime(folder / n) for n in ("meta", "out.json", "stderr.log", "attempts.log", "check.log")]
                if now - max((t for t in times if t), default=now) > stall:
                    stalled.append(folder.name)
            continue
        if code in (75, 130):
            continue
        task = (meta.get("dir", ""), meta.get("name", folder.name))
        if code == 0:
            streaks.pop(task, None)
        else:
            streaks.setdefault(task, []).append((folder.name, EXITS.get(code, "error")))
    loops = [{"jobs": [j for j, _ in rows[-5:]], "failures": len(rows), "reason": rows[-1][1],
              "suggest": ADVICE[rows[-1][1]] + "; do not simply retry again"}
             for rows in streaks.values() if len(rows) >= 3]
    return {"stalled": stalled, "orphaned": orphaned, "failure_loops": loops,
            "note": "advice only: nothing was stopped or retried"}


def checkpoint(job):
    """Private note of where a job stands. Holds no prompt, output or command from the job."""
    folder = workers_root() / job
    if not IDENT.match(job) or folder.is_symlink() or not (folder / "meta").is_file():
        raise ValueError("no such local worker")
    meta, code, running = meta_of(folder), exit_code(folder), alive(folder)
    # Only tools known not to write; anything else (shell, MCP, unknown) may have.
    raw = read(folder.parent / ".checks" / f"{job}.policy", 65537) or b""
    policy = pairs(raw) if len(raw) <= 65536 else {}
    read_only = set(policy.get("allow", "").split(",")) <= {"Read", "Glob", "Grep", "WebFetch", "WebSearch"}
    safe = read_only and code not in (None, 0, 130) and running is not True
    reason = "unfinished" if code is None else "ok" if code == 0 else EXITS.get(code, "error")
    note = {"id": job, "at": int(time.time()), "reason": reason, "running": running, "resume_safe": safe,
            "dir": meta.get("dir"), "repo_state": None, "changed_files": None,
            "next": ("read-only job: fcc-worker retry " + job) if safe else
                    "do not replay: inspect fcc-worker result and the working tree; writes may be partial",
            "advice": ADVICE.get(reason)}
    # A worker-provided path is not a trusted checkout. Fingerprint only an explicitly
    # selected repository via the memory commands; never run Git from this record.
    with locked() as home:
        save(home / "checkpoints" / f"{digest(job)}.json", note)
    return note


def heal(apply=False, now=None):
    """Remove only this tool's own stale files, at most HEAL_MAX; a dry run unless apply."""
    now = now or time.time()
    if not pilot().is_dir():
        return {"applied": apply, "stale": []}
    with (locked() if apply else contextlib.nullcontext(pilot())) as home:
        stale = [p for d in (home, home / "memory", home / "checkpoints") for p in d.glob(".tmp-*")
                 if now - (mtime(p) or now) > 3600]
        for path in (home / "checkpoints").glob("*.json"):
            job = load(path).get("id", "")
            folder = workers_root() / job if IDENT.match(job) else None
            if now - (mtime(path) or now) > OLD_S or (folder and exit_code(folder) == 0):
                stale.append(path)
        for path in (home / "memory").glob("*.json"):
            top = load(path).get("common")
            if isinstance(top, str) and not Path(top).exists() and now - (mtime(path) or now) > OLD_S:
                stale.append(path)
        stale = stale[:HEAL_MAX]
        if apply:
            for path in stale:
                path.unlink(missing_ok=True)
    return {"applied": apply, "stale": [str(p.relative_to(home)) for p in stale]}


# ── CLI ───────────────────────────────────────────────────────────────────────

EXAMPLES = """examples:
  fcc_insights.py memory add lesson --reviewed --file tests/x.py "run tests/x.py alone"
  fcc_insights.py memory show
  fcc_insights.py report
  fcc_insights.py record 0101-120000-fix-ab12 --peak-mib 800 --accepted yes
  fcc_insights.py health
  fcc_insights.py checkpoint 0101-120000-fix-ab12
  fcc_insights.py heal --apply"""


def parser():
    top = argparse.ArgumentParser(prog="fcc_insights.py", description=__doc__, epilog=EXAMPLES,
                                  formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = top.add_subparsers(dest="command", required=True)
    memory = sub.add_parser("memory", help="reviewed notes for this repository")
    acts = memory.add_subparsers(dest="action", required=True)
    add = acts.add_parser("add", allow_abbrev=False, help="store a note (handoff, map: this exact state only; lesson: kept)")
    add.add_argument("type", choices=MEMORY_TYPES)
    add.add_argument("text")
    add.add_argument("--file", action="append", default=[], help="file the note is about (repeatable)")
    add.add_argument("--reviewed", action="store_true", help="you have read the text and it may be shared")
    show = acts.add_parser("show", help="notes that are still current")
    for each in (add, show):
        each.add_argument("-d", "--dir", default=".")
    sub.add_parser("report", help="keep finished jobs' numbers and print totals by kind and engine")
    for name in ("estimate", "score"):
        one = sub.add_parser(name, help=f"{name} for the scheduler (null = unknown)")
        one.add_argument("kind")
        one.add_argument("engine", choices=("free", "cloud"))
    rec = sub.add_parser("record", help="add observations FCC cannot see")
    rec.add_argument("id")
    rec.add_argument("--peak-mib", type=int)
    rec.add_argument("--tokens", type=int)
    rec.add_argument("--duration", type=int, help="seconds")
    rec.add_argument("--accepted", choices=("yes", "no"))
    rec.add_argument("--kind")
    rec.add_argument("--engine", choices=("free", "cloud"))
    watch = sub.add_parser("health", help="stalled, orphaned and repeatedly failing jobs")
    watch.add_argument("--stall", type=int, default=STALL_S, help="quiet seconds (default %(default)s)")
    save_point = sub.add_parser("checkpoint", help="save a handoff for a local worker")
    save_point.add_argument("id")
    mend = sub.add_parser("heal", allow_abbrev=False, help="list, or with --apply remove, this tool's stale files")
    mend.add_argument("--apply", action="store_true")
    return top


def main(argv=None):
    args = parser().parse_args(argv)
    try:
        if args.command == "memory" and args.action == "add":
            memory_add(args.dir, args.type, args.text, args.file, args.reviewed)
            out = {"stored": args.type}
        elif args.command == "memory":
            out = memory_show(args.dir)
        elif args.command == "report":
            collect()
            out = report()
        elif args.command in ("estimate", "score"):
            out = {"estimate": estimate, "score": score}[args.command](args.kind, args.engine)
        elif args.command == "record":
            record(args.id, args.peak_mib, args.tokens, {"yes": True, "no": False}.get(args.accepted),
                   args.duration, args.kind, args.engine)
            out = {"recorded": args.id}
        elif args.command == "health":
            out = health(stall=args.stall)
        elif args.command == "checkpoint":
            out = checkpoint(args.id)
        else:
            out = heal(args.apply)
    except (ValueError, OSError, subprocess.SubprocessError) as error:
        print(f"fcc insights: {error}", file=sys.stderr)
        return 1
    print(json.dumps(out, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
