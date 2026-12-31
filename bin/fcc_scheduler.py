#!/usr/bin/env python3
"""Opt-in scheduler for explicitly submitted standalone tasks, started through codex-free-swarm.

A task is a reviewed manifest with one row: KIND | name | /abs/dir | access | TASK or @/abs/brief.
KIND free runs with --lean. KIND cloud[:model] is paid and needs --cloud on that submit. The row's
engine is never changed, and a launch that may have happened is never repeated.
"""
import argparse
import contextlib
import fcntl
import hashlib
import json
import math
import os
from pathlib import Path
import re
import runpy
import secrets
import stat
import subprocess
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
# mode: free jobs at once, cloud launches at once, extra MiB kept free
MODES = {"eco": (1, 1, 2048), "balanced": (3, 3, 0), "turbo": (6, 6, 0),
         "cloud-first": (1, 6, 0), "night": (2, 2, 0), "emergency": (0, 1, 0)}
ACTIVE = ("launching", "running")
PENDING = ("queued",) + ACTIVE + ("ambiguous", "launched")
TERMINAL = ("done", "failed", "stale")
LIMIT, KEEP, HISTORY = 65536, 100, 240


class Refused(Exception):
    pass


class ProbeTimeout(Refused):
    pass


def base():
    return Path(os.path.abspath(os.environ.get("FCC_HOME") or Path.home()/".fcc"))


def session():
    value = next((os.environ[k] for k in ("CODEX_THREAD_ID", "FCC_SESSION_ID", "CLAUDE_CODE_SESSION_ID")
                  if os.environ.get(k)), "")
    return value if value.isprintable() else ""


def private(path):
    path.mkdir(mode=0o700, parents=True, exist_ok=True)
    info = os.lstat(path)
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid():
        raise Refused("unsafe state directory")
    os.chmod(path, 0o700)
    return path


def read_file(path):
    """Bytes of a small regular file; no symlinks, devices or pipes."""
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        with os.fdopen(fd, "rb") as source:
            if not stat.S_ISREG(os.fstat(source.fileno()).st_mode):
                raise Refused("not a regular file")
            data = source.read(LIMIT + 1) or b""
    except OSError as error:
        raise Refused("cannot read file: " + (error.strerror or "error")) from None
    if len(data) > LIMIT:
        raise Refused("file too large")
    return data


def sync_dir(folder):
    fd = os.open(folder, os.O_DIRECTORY | os.O_RDONLY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def write_private(path, data):
    fd, name = tempfile.mkstemp(dir=path.parent)
    try:
        with os.fdopen(fd, "wb") as out:
            out.write(data)
            out.flush()
            os.fsync(out.fileno())
        os.replace(name, path)
        sync_dir(path.parent)
    finally:
        Path(name).unlink(missing_ok=True)


def load():
    state = dict(mode="balanced", paused=False, next=1, jobs=[], history=[], served={})
    path = base()/"pilot"/"state.json"
    if os.path.lexists(path):
        # Damaged state stops everything: an empty queue in its place could launch twice.
        with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), "rb") as source:
            if not stat.S_ISREG(os.fstat(source.fileno()).st_mode):
                raise Refused("unsafe scheduler state")
            saved = json.load(source)
        if not isinstance(saved, dict) or not state.keys() <= saved.keys():
            raise Refused("incomplete scheduler state")
        if type(saved["next"]) is not int or saved["next"] < 1:
            raise Refused("invalid next job id")
        if (saved["mode"] not in MODES or type(saved["paused"]) is not bool
                or not isinstance(saved["jobs"], list) or not isinstance(saved["served"], dict)
                or not isinstance(saved["history"], list) or type(saved.get("failures", 0)) is not int):
            raise Refused("invalid scheduler state")
        previous = 0
        for job in saved["jobs"]:
            if (not isinstance(job, dict) or job.get("state") not in PENDING + TERMINAL
                    or job.get("engine") not in ("free", "cloud") or not isinstance(job.get("id"), str)
                    or type(job.get("priority")) is not int or not isinstance(job.get("sha"), dict)):
                raise Refused("invalid job state")
            if not re.fullmatch(r"[1-9][0-9]*", job["id"]) or not previous < int(job["id"]) < saved["next"]:
                raise Refused("invalid job id")
            previous = int(job["id"])
            if not isinstance(job.get("key"), str) or not re.fullmatch(r"[a-f0-9]{64}", job["key"]):
                raise Refused("invalid launch key")
            marker = path.parent/"jobs"/job["id"]/"attempted"
            if os.path.lexists(marker):
                if read_file(marker) != job["key"].encode():
                    raise Refused("launch key disagrees with worker evidence")
                if job["state"] == "queued":
                    job["state"] = "ambiguous"
            elif job["state"] == "launched":
                raise Refused("missing cloud launch marker")
        state.update(saved)
    # A rollback can also omit entire jobs. Do not issue a new ID for work
    # whose launch is no longer represented in the queue.
    jobs = path.parent/"jobs"
    if jobs.is_symlink():
        raise Refused("unsafe jobs directory")
    known = {job["id"] for job in state["jobs"]}
    retired = state.get("retired", [])
    if not isinstance(retired, list) or any(
        not isinstance(i, str) or not re.fullmatch(r"[1-9][0-9]*", i)
        or int(i) >= state["next"] or i in known for i in retired
    ):
        raise Refused("invalid retention journal")
    if jobs.is_dir():
        known.update(retired)
        for folder in jobs.iterdir():
            if folder.name.isdecimal() and folder.name not in known and os.path.lexists(folder/"attempted"):
                raise Refused("queue missing launch evidence; recover state before submitting")
    return state


@contextlib.contextmanager
def locked(save=True):
    root = private(base()/"pilot")
    fd = os.open(root/"lock", os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd, "r+") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        state = load()
        yield state
        if save:
            store(state)


def store(state):
    done = [j for j in state["jobs"] if j["state"] in TERMINAL]
    retired = state.setdefault("retired", [])
    for job in done[:-KEEP]:
        state["jobs"].remove(job)
        retired.append(job["id"])
    state["history"] = state["history"][-HISTORY:]
    live = {j["session"] for j in state["jobs"]}
    state["served"] = {name: stamp for name, stamp in state["served"].items() if name in live}
    write_private(base()/"pilot"/"state.json", json.dumps(state).encode())
    # Never remove evidence before the new queue is durable or recurse into foreign content.
    for ident in retired.copy():
        folder = base()/"pilot"/"jobs"/ident
        if folder.is_symlink() or folder.parent.is_symlink():
            continue
        if not os.path.lexists(folder):
            retired.remove(ident)
            continue
        with contextlib.suppress(OSError):
            # A restored queue must never see launchable input without its attempt marker.
            (folder/"manifest").unlink(missing_ok=True)
            sync_dir(folder)
            for name in ("brief", "approved", "log", "receipt", "attempted"):
                (folder/name).unlink(missing_ok=True)
            folder.rmdir()
            sync_dir(folder.parent)
            retired.remove(ident)


def current_state():
    with locked(save=False) as state:
        reconcile(state)
        return state


def snapshot():
    """Counters only: never prompts, paths or session names."""
    state = current_state()
    return dict(mode=state["mode"], paused=bool(state["paused"]),
                queue=[{k: j[k] for k in ("id", "priority", "state", "kind")} for j in state["jobs"]],
                history=state["history"][-HISTORY:])


def git(folder, *args):
    env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
    try:
        result = subprocess.run(["git", "-C", folder, *args], capture_output=True, text=True,
                                env=env, errors="surrogateescape", stdin=subprocess.DEVNULL, timeout=2)
    except subprocess.TimeoutExpired:
        raise ProbeTimeout("repository check timed out") from None
    if result.returncode:
        raise Refused("the task directory needs a git repository with a commit")
    return result.stdout.strip()


def parse(data, cloud):
    """Validate the reviewed bytes. Returns the launch facts of the single row."""
    try:
        text = data.decode()
    except UnicodeDecodeError:
        raise Refused("manifest is not UTF-8") from None
    if any(c < " " and c not in "\t\n" for c in text):
        raise Refused("control character in manifest")
    lines = text.split("\n")
    rows = [i for i, line in enumerate(lines) if line.strip(" \t") and not line.strip(" \t").startswith("#")]
    if len(rows) != 1:
        raise Refused("a standalone task needs exactly one manifest row")
    fields = [f.strip(" \t") for f in lines[rows[0]].split("|", 4)]
    if len(fields) != 5 or not all(fields):
        raise Refused("row must be KIND | name | dir | access | TASK")
    kind, name, folder, access, task = fields
    if cloud:
        if not re.fullmatch(r"cloud(:(haiku|sonnet|opus))?", kind):
            raise Refused("--cloud accepts only cloud, cloud:haiku, cloud:sonnet or cloud:opus")
    elif kind != "free":
        raise Refused("only free rows run without --cloud (cloud rows are paid and need it)")
    if not re.fullmatch(r"[A-Za-z0-9_.-]{1,48}", name):
        raise Refused("bad task name")
    if not (access in ("read", "write")
            or re.fullmatch(r"(Read|Glob|Grep|Edit|Write)(,(Read|Glob|Grep|Edit|Write))*", access)):
        raise Refused("access must be read, write or a lean tool list")
    if not os.path.isabs(folder) or not os.path.isdir(folder):
        raise Refused("dir must be an existing absolute directory")
    brief = None
    if task.startswith("@"):
        if not os.path.isabs(task[1:]):
            raise Refused("brief path must be absolute")
        brief = read_file(task[1:])
        try:
            task = brief.decode()
        except UnicodeDecodeError:
            raise Refused("brief is not UTF-8") from None
        if "\0" in task or not task.strip():
            raise Refused("empty or binary brief")
    if re.search(r"(?m)^[ \t]*AFTER:", task) or (cloud and task.startswith("AFTER:")):
        raise Refused("AFTER: is not a standalone task")
    if cloud and (access == "write" or re.search(r"Edit|Write", access)):
        owned = [p for line in re.findall(r"(?m)^[ \t]*OWNS:(.*)$", task)
                 for p in re.split(r"[, \t]+", line.strip()) if p]
        root = Path(folder).resolve()
        if not owned:
            raise Refused("a cloud write task needs OWNS: lines with relative files only")
        for name_path in owned:
            if (not re.fullmatch(r"[\w./@+-]+", name_path) or not re.search(r"[/.]", name_path)
                    or any(part.lower() in ("", ".", "..", ".git") for part in name_path.split("/"))):
                raise Refused("expected a relative file name in OWNS")
            target = root / name_path
            entry = root
            for part in name_path.split("/"):
                entry = entry / part
                try:
                    mode = entry.lstat().st_mode
                except FileNotFoundError:
                    continue
                if not (stat.S_ISREG(mode) if entry == target else stat.S_ISDIR(mode)):
                    raise Refused("OWNS must name files, not directories or links")
    folder = os.path.realpath(folder)
    if "|" in folder or not folder.isprintable() or folder.strip() != folder:
        raise Refused("task directory cannot be represented in a manifest")
    return dict(row=rows[0], lines=lines, kind=kind, access=access, dir=folder,
                task=task, brief=brief)


def digest(folder):
    return {p.name: hashlib.sha256(read_file(p)).hexdigest()
            for p in (folder/"manifest", folder/"brief") if os.path.lexists(p)}


def canonical_key(engine, facts, head):
    return hashlib.sha256(json.dumps([engine, facts["kind"], facts["access"], facts["dir"], head,
                                      facts["task"]]).encode()).hexdigest()


def submit(manifest, cloud=False, priority=0, label="task"):
    if not session():
        raise Refused("set FCC_SESSION_ID or run inside Codex or Claude Code")
    if not re.fullmatch(r"[a-z][a-z0-9-]{0,31}", label):
        raise Refused("kind label: a lowercase letter followed by up to 31 lowercase letters, digits or hyphens")
    data = read_file(manifest)
    facts = parse(data, cloud)
    repo = git(facts["dir"], "rev-parse", "--show-toplevel")
    head = git(facts["dir"], "rev-parse", "HEAD")
    engine = "cloud" if cloud else "free"
    key = canonical_key(engine, facts, head)
    with locked() as state:
        for job in state["jobs"]:
            if job["state"] not in PENDING:
                continue
            folder = base()/"pilot"/"jobs"/job["id"]
            if not os.path.lexists(folder/"attempted"):
                try:
                    approved = read_file(folder/"approved")
                except Refused:
                    # The affected job cannot launch without its own approval.
                    approved = None
                if approved is not None and approved != job["key"].encode():
                    if key.encode() == approved or key == job["key"]:
                        raise Refused("pending key does not match approval")
            if job["key"] == key and job["state"] in PENDING:
                return job["id"], False
        root = private(base()/"pilot"/"jobs")
        while True:
            ident = str(state["next"])
            state["next"] += 1
            folder = root/ident
            try:
                folder.mkdir(mode=0o700, exist_ok=False)
                sync_dir(root)
                break
            except FileExistsError:
                continue  # Preserve incomplete submissions without reusing their IDs.
        lines = facts["lines"]
        fields = lines[facts["row"]].split("|", 4)
        fields[2] = " " + facts["dir"] + " "
        if facts["brief"] is not None:
            # The row points at a private copy of the reviewed brief; nothing else changes.
            fields[4] = " @" + str(folder.resolve()/"brief")
        lines[facts["row"]] = "|".join(fields)
        data = "\n".join(lines).encode()
        if len(data) > LIMIT:
            folder.rmdir()
            raise Refused("expanded manifest too large")
        if facts["brief"] is not None:
            write_private(folder/"brief", facts["brief"])
        write_private(folder/"manifest", data)
        write_private(folder/"approved", key.encode())
        state["jobs"].append(dict(id=ident, state="queued", priority=clamp(priority), kind=label,
                                  engine=engine, key=key, session=session(), dir=facts["dir"], repo=repo,
                                  head=head, sha=digest(folder), created=time.time(), started=0,
                                  need=0, pid=0, born="", token=""))
    return ident, True


def clamp(number):
    return max(-100, min(100, number))


def born(pid):
    try:
        fields = Path(f"/proc/{pid}/stat").read_text().rsplit(")", 1)[1].split()
        return "" if fields[0] in ("Z", "X") else fields[19]
    except (OSError, IndexError):
        return ""


def reconcile(state):
    """A claim whose supervisor is gone may or may not have launched: keep it for a person."""
    for job in state["jobs"]:
        if job["state"] in ACTIVE and not (job["pid"] and job["born"] and born(job["pid"]) == job["born"]):
            job["state"] = "ambiguous"


def observations():
    """Scan worker records once per planning pass, not twice per queued job."""
    try:
        module = runpy.run_path(str(HERE/"fcc_insights.py"))
        options = {"samples": module["groups"]()} if "groups" in module else {}
        return module, options
    except (OSError, ValueError, KeyError, TypeError):
        return {}, {}


def insight(observed, function, kind, engine):
    module, options = observed
    try:
        value = module[function](kind, engine, **options)
        return value if isinstance(value, (int, float)) and math.isfinite(value) else None
    except Exception:
        return None


def need_mb(kind, observed):
    value = insight(observed, "estimate", kind, "free")
    if not value or value <= 0:
        try:
            value = runpy.run_path(str(HERE/"fcc_resources.py"))["estimate"](base(), "free")
        except Exception:
            value = 1024
    return math.ceil(value) if value and value > 0 else 1024


def number(name, default):
    try:
        value = float(os.environ.get(name) or default)
        return value if value >= 0 and math.isfinite(value) else default
    except ValueError:
        return default


def host():
    """(MemAvailable MiB or None, 1-minute load)."""
    try:
        text = read_file(os.environ.get("FCC_PROC_MEMINFO") or "/proc/meminfo").decode()
        free = int(re.search(r"(?m)^MemAvailable:\s+(\d+)", text)[1]) // 1024
    except (OSError, TypeError, ValueError, Refused):
        free = None
    try:
        load1 = float(read_file(os.environ.get("FCC_PROC_LOADAVG") or "/proc/loadavg").split()[0])
    except (OSError, ValueError, IndexError, Refused):
        load1 = -1
    return free, load1 if math.isfinite(load1) and load1 >= 0 else None


def gate(free, load1):
    """Why no local job may start now, or ''. The workers' own gates still apply afterwards."""
    cpus = number("FCC_NPROC", os.cpu_count() or 1) or 1
    limit = number("FCC_MAX_LOAD_PER_CPU", 2.5)
    if limit and load1 is None:
        return "load unknown"
    if limit and load1 / cpus > limit:
        return "load"
    if free is None:
        return "memory unknown"
    if (base()/"adaptive-memory").is_file():
        try:
            budget = runpy.run_path(str(HERE/"fcc_ram.py"))["budget"]
            if budget(base(), "check", int(number("FCC_MIN_FREE_MB", 3072))):
                return "memory guard"
        except Exception:
            return "memory guard unavailable"
    return ""


def stale(job):
    """Why the reviewed job may no longer start, or ''."""
    try:
        folder = base()/"pilot"/"jobs"/job["id"]
        if os.path.lexists(folder/"attempted"):
            return "prior launch uncertain"
        if (folder.is_symlink() or folder.parent.is_symlink()
                or digest(folder) != job["sha"] or job["engine"] not in ("free", "cloud")):
            return "reviewed bytes changed"
        facts = parse(read_file(folder/"manifest"), job["engine"] == "cloud")
        if (facts["dir"] != job["dir"] or canonical_key(job["engine"], facts, job["head"]) != job["key"]
                or read_file(folder/"approved") != job["key"].encode()):
            return "reviewed bytes changed"
        if (os.path.realpath(job["dir"]) != job["dir"] or
                git(job["dir"], "rev-parse", "--show-toplevel") != job["repo"] or
                git(job["dir"], "rev-parse", "HEAD") != job["head"]):
            return "repository revision changed"
    except ProbeTimeout:
        return "repository check timed out"
    except (Refused, OSError):
        return "reviewed input unavailable"
    return ""


def plan(state, now, free, load1, deferred=()):
    """Choose what starts now. Returns (chosen ids in order, {id: why not}, {id: MiB})."""
    mode = state["mode"]
    free_slots, cloud_slots, extra = MODES.get(mode, MODES["emergency"])
    running = [j for j in state["jobs"] if j["state"] in (*ACTIVE, "ambiguous")]
    slots = {"free": free_slots - sum(j["engine"] == "free" for j in running),
             "cloud": cloud_slots - sum(j["engine"] == "cloud" for j in running)}
    served, load_by = dict(state["served"]), {}
    for job in running:
        load_by[job["session"]] = load_by.get(job["session"], 0) + 1
    # A falling trend is projected once more; jobs started just now are not in MemAvailable yet.
    recent = [h["free_mb"] for h in state["history"] if 0 <= now - h["time"] <= 60]
    room = None
    if free is not None:
        booked = sum(max(j["need"], 1024 if j["state"] == "ambiguous" else 0)
                     for j in running if j["engine"] == "free"
                     and (j["state"] in ("launching", "ambiguous") or now - j["started"] < 20))
        drop = max(0, max(recent, default=free) - free)
        room = free - booked - drop - extra - int(number("FCC_MIN_FREE_MB", 3072))
    blocked = gate(free, load1)
    active = session() if mode != "night" else ""
    waiting = [j for j in state["jobs"] if j["state"] == "queued"]
    observed = observations() if waiting and not state["paused"] else ({}, {})
    scores = {j["id"]: insight(observed, "score", j["kind"], j["engine"]) for j in waiting}

    def order(job):
        boost = 2 if active and job["session"] == active else 0
        score = scores[job["id"]]
        return (mode == "cloud-first" and job["engine"] != "cloud",
                -(job["priority"] + int(max(0, now - job["created"]) // 600) + boost),
                load_by.get(job["session"], 0), served.get(job["session"], 0),
                -(0.5 if score is None else score), job["created"], int(job["id"]))

    chosen, why, needs = [], {}, {}
    timed_out = set()
    while waiting:
        job = min(waiting, key=order)
        waiting.remove(job)
        ident, engine = job["id"], job["engine"]
        reason = "paused" if state["paused"] else ""
        if not reason and ident in deferred:
            reason = "drain deadline reached"
        if not reason and slots[engine] <= 0:
            reason = "mode " + mode if not MODES[mode][engine == "cloud"] else "slots full"
            if any(j["engine"] == engine and j["state"] == "ambiguous" for j in running):
                reason = "unresolved launch"
        if not reason and job.get("retry_at", 0) > now:
            reason = "retry cooldown"
        if not reason:
            reason = "repository check timed out" if job["dir"] in timed_out else stale(job)
        if reason == "repository check timed out":
            timed_out.add(job["dir"])
        need = need_mb(job["kind"], observed) if engine == "free" and not reason else 0
        if not reason and engine == "free":
            reason = blocked
            if not reason and (room is None or need > room):
                reason = "does not fit"
        if reason:
            why[ident] = reason
            continue
        chosen.append(ident)
        needs[ident] = need
        slots[engine] -= 1
        if engine == "free":
            room -= need
        load_by[job["session"]] = load_by.get(job["session"], 0) + 1
        served[job["session"]] = now + len(chosen) / 1000
    return chosen, why, needs


def dispatch(attempted=None, deadline=0):
    """One pass: claim under the lock, then start one detached supervisor per claim."""
    children = []
    with locked() as state:
        reconcile(state)
        now = time.time()
        free, load1 = host()
        deferred = attempted if attempted is not None and time.monotonic() >= deadline else ()
        chosen, why, needs = plan(state, now, free, load1, deferred)
        if attempted is not None:
            attempted.update(chosen)
        if free is not None:
            state["history"].append(dict(time=now, free_mb=free, load=load1))
        jobs = {j["id"]: j for j in state["jobs"]}
        for ident, reason in why.items():
            if reason == "prior launch uncertain":
                jobs[ident]["state"] = "ambiguous"
            if reason in ("reviewed bytes changed", "repository revision changed", "reviewed input unavailable"):
                jobs[ident]["state"] = "stale"
                state["failures"] = state.get("failures", 0) + 1
        for ident in chosen:
            job = jobs[ident]
            job.update(state="launching", token=secrets.token_hex(16), started=time.time(), need=needs[ident])
            state["served"][job["session"]] = now + len(children) / 1000
            store(state)  # The claim is on disk before anything can start.
            log = None
            try:
                log = os.open(base()/"pilot"/"jobs"/ident/"log", os.O_WRONLY | os.O_CREAT | os.O_APPEND
                              | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
                if not stat.S_ISREG(os.fstat(log).st_mode):
                    raise OSError("unsafe job log")
                child = subprocess.Popen(
                    [sys.executable, "-I", str(HERE/"fcc_scheduler.py"), "_exec", ident, job["token"]],
                    stdin=subprocess.DEVNULL, stdout=log, stderr=log, start_new_session=True)
            except OSError:
                job["state"] = "queued"  # Nothing was started.
                why[ident] = "supervisor unavailable"
                continue
            finally:
                if log is not None:
                    os.close(log)
            job.update(pid=child.pid, born=born(child.pid))
            children.append(child)
    return children, why


WORKER_ID = rb"\d{4}-\d{6}-[a-z0-9][a-z0-9-]{0,30}-[0-9a-f]{4}"


def capture_receipt(folder):
    """Scan once in bounded chunks after launcher exit; never pick between conflicting IDs."""
    manifest = read_file(folder/"manifest").split(b"\n")
    row = next(line for line in manifest if line.strip() and not line.lstrip().startswith(b"#"))
    engine, name = (re.escape(part.strip()) for part in row.split(b"|", 2)[:2])
    pattern = re.compile(engine + rb"[ \t]+" + name + rb"[ \t]+(" + WORKER_ID + rb")[ \t]*")
    found = None
    fd = os.open(folder/"log", os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd, "rb") as stream:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            return
        start = True
        while chunk := stream.readline(4096):
            complete = len(chunk) < 4096 or chunk.endswith(b"\n")
            match = pattern.fullmatch(chunk.rstrip(b"\r\n")) if start and complete else None
            start = chunk.endswith(b"\n")
            if match:
                if found is not None and found != match[1]:
                    return
                found = match[1]
    if found:
        write_private(folder/"receipt", found)
    return found


def execute(ident, token):
    """Supervisor of one claim; it records the outcome even when the scheduler is gone."""
    def mine(state):
        return next((j for j in state["jobs"]
                     if j["id"] == ident and j["token"] == token and j["state"] in ACTIVE), None)

    folder = base()/"pilot"/"jobs"/ident
    env = {k: v for k, v in os.environ.items()
           if k not in ("CODEX_THREAD_ID", "TMUX", "TMUX_PANE", "FCC_OWNS", "FCC_CLOUD_MODEL")
           and not k.startswith("GIT_")}
    env["FCC_HOME"] = str(base())
    if env.get("FCC_WORKER_DIR"):
        env["FCC_WORKER_DIR"] = os.path.abspath(env["FCC_WORKER_DIR"])
    with locked() as state:
        job = mine(state)
        if not job or job["state"] != "launching":
            return 1
        if state.get("paused") or (state.get("mode") == "emergency" and job["engine"] == "free"):
            job["state"] = "queued"
            return 0
        env["FCC_SESSION_ID"] = job["session"]
        launcher = os.environ.get("FCC_PILOT_LAUNCHER") or str(HERE/"codex-free-swarm")
        reason = stale(job)
        if reason == "repository check timed out":
            job.update(state="queued", token="", pid=0, born="", started=0, need=0,
                       retry_at=time.time() + 5)
            return 75
        if reason:
            job["state"] = "ambiguous" if reason == "prior launch uncertain" else "stale"
            if job["state"] == "stale":
                state["failures"] = state.get("failures", 0) + 1
            return 1
        try:
            # Keep validation, the single-use marker and spawn in one critical section.
            os.link(folder/"approved", folder/"attempted", follow_symlinks=False)
            sync_dir(folder)
            child = subprocess.Popen([launcher, "--cloud" if job["engine"] == "cloud" else "--lean",
                                      str(folder/"manifest")], cwd=job["dir"], env=env)
        except FileExistsError:
            job["state"] = "ambiguous"
            return 1
        except OSError:
            job["state"] = "failed"
            state["failures"] = state.get("failures", 0) + 1
            return 1
        job.update(state="running", pid=os.getpid(), born=born(os.getpid()), started=time.time())
    code = child.wait()
    if job["engine"] == "cloud":
        if not capture_receipt(folder) and code == 0:
            code = 96  # Submission may have succeeded but there is no unique worker ID.
    if code == 0:
        outcome = "launched" if job["engine"] == "cloud" else "done"
    else:
        unsure = code < 0 or code >= 128 or job["engine"] == "cloud"
        outcome = "ambiguous" if unsure else "failed"
    with locked() as state:
        current = mine(state)
        if current:
            # Only an explicit local launcher refusal guarantees no work began.
            # Cloud failures and ordinary worker errors keep their launch fence.
            if code == 75 and current["engine"] == "free":
                (folder/"attempted").unlink()
                sync_dir(folder)
                current.update(state="queued", token="", pid=0, born="", started=0, need=0,
                               retry_at=time.time() + 5)
                return 75
            current["state"] = outcome
            if outcome in ("failed", "stale"):
                state["failures"] = state.get("failures", 0) + 1
    return 0


def preview():
    with locked(save=False) as state:
        reconcile(state)
        chosen, why, _ = plan(state, time.time(), *host())
    jobs = {j["id"]: j for j in state["jobs"]}
    for ident in chosen + list(why):
        job = jobs[ident]
        print(f"{ident}\t{job['engine']}\tpriority={job['priority']}\t{why.get(ident) or 'would start'}")


def drain(wait, interval):
    children, last = [], time.monotonic()
    # Give every waiting job a first chance, but bound retries even when
    # staggered final probes outlast each other's cooldown.
    attempted = set()
    retry_deadline = last + wait
    failures = current_state().get("failures", 0)
    while True:
        started, why = dispatch(attempted, retry_deadline)
        children = [c for c in children + started if c.poll() is None]
        current = current_state()
        jobs = current["jobs"]
        queued = [j for j in jobs if j["state"] == "queued"]
        busy = any(j["state"] in ACTIVE for j in jobs)
        bad = current.get("failures", 0) - failures + sum(j["state"] == "ambiguous" for j in jobs)
        if not queued and not busy:
            print(f"drained; needs attention: {bad}")
            return 1 if bad else 0
        if not busy and queued and (started or ("slots full" in why.values() and "supervisor unavailable" not in why.values())):
            # Capacity may have changed between the locked plan and this snapshot.
            continue
        if any(j["state"] == "running" for j in jobs):
            last = time.monotonic()
        never = queued and not busy and all(
            why.get(j["id"]) in ("paused", "unresolved launch", "drain deadline reached")
            or str(why.get(j["id"])).startswith("mode ") for j in queued)
        if never or (not busy and time.monotonic() - last >= wait):
            print(f"waiting: {len(queued)} queued ({', '.join(sorted(set(why.values()))) or 'blocked'})")
            return 1 if bad else 75
        if busy:
            time.sleep(min(interval, 0.25 if queued or any(j["state"] == "launching" for j in jobs) else 2))
        else:
            time.sleep(min(interval, max(0, wait - (time.monotonic() - last))))


def resolve(ident, outcome):
    with locked() as state:
        reconcile(state)
        job = next((j for j in state["jobs"] if j["id"] == ident), None)
        if not job or job["state"] not in ("ambiguous", "launched"):
            raise Refused("only an ambiguous or submitted cloud job can be resolved")
        job["state"] = outcome
        if outcome == "failed":
            state["failures"] = state.get("failures", 0) + 1


def main(argv=None):
    parser = argparse.ArgumentParser(
        prog="fcc_scheduler.py", description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog="examples:\n  fcc_scheduler.py submit task.txt --priority 3\n"
               "  fcc_scheduler.py submit paid.txt --cloud     # consent for this job only\n"
               "  fcc_scheduler.py preview\n  fcc_scheduler.py drain\n  fcc_scheduler.py mode eco\n"
               "  fcc_scheduler.py priority 4 10\n  fcc_scheduler.py resolve 4 done\n\n"
               "modes (free at once / cloud launches at once): eco 1/1 and 2 GiB more kept free,\n"
               "balanced 3/3, turbo 6/6, cloud-first 1/6 with cloud first, night 2/2 without the\n"
               "active-session boost, emergency 0/1 (no new local jobs)")
    sub = parser.add_subparsers(dest="command", required=True, metavar="COMMAND")
    add = sub.add_parser("submit", help="queue one reviewed one-row manifest", allow_abbrev=False)
    sub.add_parser("receipt", help="show a submitted cloud worker ID without dumping its log").add_argument("id")
    add.add_argument("manifest")
    add.add_argument("--cloud", action="store_true", help="explicit consent to run this paid cloud row")
    add.add_argument("--priority", type=int, default=0)
    add.add_argument("--kind", default="task", help="label for estimates, e.g. tests")
    for name, text in (("preview", "show what would start"), ("run", "one dispatch pass"),
                       ("pause", "start nothing new"), ("resume", "undo pause"),
                       ("snapshot", "queue and resource counters as JSON")):
        sub.add_parser(name, help=text)
    loop = sub.add_parser("drain", help="dispatch until the queue is empty (exit 75: blocked)")
    loop.add_argument("--wait", type=float, default=3600, help="seconds to stay blocked (default 3600)")
    loop.add_argument("--interval", type=float, default=2)
    item = sub.add_parser("priority", help="set a job's priority (-100..100)")
    item.add_argument("id")
    item.add_argument("priority", type=int)
    sub.add_parser("mode", help="set the dispatch mode").add_argument("mode", choices=MODES)
    item = sub.add_parser("resolve", help="close an ambiguous or submitted cloud job after checking it yourself")
    item.add_argument("id")
    item.add_argument("outcome", choices=("done", "failed"))
    argv = sys.argv[1:] if argv is None else argv
    if argv[:1] == ["_exec"] and len(argv) == 3:
        return execute(argv[1], argv[2])
    args = parser.parse_args(argv)
    try:
        if args.command == "submit":
            ident, new = submit(args.manifest, args.cloud, args.priority, args.kind)
            print(ident if new else f"{ident} (identical work is already pending)")
        elif args.command == "receipt":
            job = next((j for j in current_state()["jobs"] if j["id"] == args.id and j["engine"] == "cloud"), None)
            if not job:
                raise Refused("unknown cloud submission")
            path = base()/"pilot"/"jobs"/job["id"]/"receipt"
            if not path.is_file() or not re.fullmatch(WORKER_ID, receipt := read_file(path)):
                raise Refused("no unique receipt yet; check fcc-worker status before retrying")
            print(receipt.decode("ascii"))
        elif args.command == "preview":
            preview()
        elif args.command == "run":
            started, why = dispatch()
            errors = sum(reason in ("prior launch uncertain", "reviewed bytes changed", "repository revision changed",
                                    "reviewed input unavailable", "supervisor unavailable") for reason in why.values())
            print(f"started {len(started)}; waiting {len(why) - errors}; errors {errors}")
            return 1 if errors else 0
        elif args.command == "drain":
            if not all(math.isfinite(n) and 0 <= n <= 86400 for n in (args.wait, args.interval)):
                raise Refused("wait and interval must be between 0 and 86400 seconds")
            return drain(args.wait, max(0.05, args.interval))
        elif args.command == "snapshot":
            print(json.dumps(snapshot()))
        elif args.command == "resolve":
            resolve(args.id, args.outcome)
        else:
            with locked() as state:
                # The same lock covers spawn. Revoke unstarted claims so that the next
                # pass applies all new limits, including the eco reserve, together.
                if args.command == "pause" or (args.command == "mode" and state["mode"] != args.mode):
                    for job in state["jobs"]:
                        if job["state"] == "launching":
                            marker = base()/"pilot"/"jobs"/job["id"]/"attempted"
                            if os.path.lexists(marker):
                                job["state"] = "ambiguous"
                            else:
                                job.update(state="queued", token="", pid=0, born="", started=0, need=0)
                if args.command == "mode":
                    state["mode"] = args.mode
                elif args.command == "priority":
                    job = next((j for j in state["jobs"] if j["id"] == args.id), None)
                    if not job or job["state"] != "queued":
                        raise Refused("no such queued job")
                    job["priority"] = clamp(args.priority)
                else:
                    state["paused"] = args.command == "pause"
    except Refused as error:
        print(f"fcc pilot: {error}", file=sys.stderr)
        return 2
    except (OSError, ValueError, KeyError) as error:
        print(f"fcc pilot: state or system error ({type(error).__name__})", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
