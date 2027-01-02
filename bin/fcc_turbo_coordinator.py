#!/usr/bin/env python3
"""Run a private manifest of approved jobs in the Claude cloud, once, and hand the result to a person.

  fcc_turbo_coordinator.py MANIFEST             check it and show the plan; no network, nothing starts
  fcc_turbo_coordinator.py MANIFEST --save-plan 4   save a private cloud-only schedule with four available slots
  fcc_turbo_coordinator.py MANIFEST --submit    start its jobs (paid Claude) through codex-free-swarm --cloud
  fcc_turbo_coordinator.py --monitor ID [--wait]   what became of them, at any later time

MANIFEST is JSON, a regular file of yours that nobody else can read (chmod 600), in folders nobody else can write to:
  {"id": "nightly-1", "provider": "cloud", "repo": "/abs/checkout", "commit": "<full HEAD commit>",
   "jobs": [{"name": "api", "task": "...", "files": ["src/api.py"]},
            {"name": "docs", "task": "...", "files": ["docs/api.md"], "after": ["api"],
             "model": "opus", "reason": "why it needs opus"}]}
model is haiku, sonnet (default) or opus; only opus has a reason. No two jobs may own the same path.

An id is dispatched at most once: the checkpoint is written before the dispatcher starts, and whatever happens after
that is only looked up in the receipts of fcc-cloud, never sent again. Needs FCC_SESSION_ID or CODEX_THREAD_ID to submit.
Nothing is gathered, merged or approved here. The final GX checks stay with a person.
Exit: 0 plan is valid, submitted, or all jobs done; 1 needs a person; 2 refused, nothing started; 3 still running;
75 no answer from the cloud."""
import argparse
import contextlib
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
import tempfile
import time

BIN = Path(__file__).resolve().parent
sys.path.insert(0, str(BIN))
from fcc_quality import _SECRET  # noqa: E402
from fcc_turbo_matrix import environment as caller, exchangeable  # noqa: E402
from fcc_waves import plan  # noqa: E402

ROOT = Path(os.getenv("FCC_WORKER_DIR") or Path(os.getenv("FCC_HOME") or Path.home() / ".fcc") / "workers").resolve()
NAME = re.compile(r"[a-z0-9][a-z0-9-]{0,30}")  # what fcc-cloud keeps of a name unchanged
CLOUD_ID = re.compile(r"[0-9]{4}-[0-9]{6}-([a-z0-9][a-z0-9-]{0,30})-[0-9a-f]{4}")
CONTROL = re.compile(r"[\x00-\x08\x0b-\x1f\x7f-\x9f]")
DIRECTIVE = re.compile(r"^\s*(AFTER|OWNS|MODEL|PIPELINE)\s*:", re.M | re.I)
OVER = ("done", "failed", "lost", "stopped")
MAX_JOBS = 64
POLL = 60
UNLISTED = 3  # so many looks in a row may not show a job whose receipt is there


class Refused(ValueError):
    """Nothing was dispatched by this call."""


def need(ok, why):
    if not ok:
        raise Refused(why)


def keys(value, required, optional=()):
    need(isinstance(value, dict), "manifest and jobs must be objects")
    need(set(required) <= set(value) <= {*required, *optional},
         f"expected the keys {', '.join(required)}" + (f" and optionally {', '.join(optional)}" if optional else ""))


def unique(pairs):
    need(len({key for key, _ in pairs}) == len(pairs), "duplicate key in the manifest")
    return dict(pairs)


def environment():
    """The caller's, without variables that point git at another repository."""
    return {**caller(), "FCC_WORKER_DIR": str(ROOT)}


def git(repo, *args):
    run = subprocess.run(["git", "-C", str(repo), *args], capture_output=True, text=True, env=environment())
    need(run.returncode == 0, f"git {args[0]} failed in the repository")
    return run.stdout.rstrip("\n")


def load(path):
    """The validated manifest and its digest. Only local reads."""
    path = Path(path).absolute()
    real = path.parent.resolve(strict=True) / path.name
    need(not exchangeable(*path.parents, *real.parents), "others can exchange a folder above the manifest: chmod go-w, or keep it in another place")
    fd = os.open(real, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with open(fd, "rb") as source:
        info = os.fstat(source.fileno())
        need(stat.S_ISREG(info.st_mode) and info.st_uid == os.geteuid() and not info.st_mode & 0o077,
             "the manifest must be a regular file of yours with mode 600")
        raw = source.read(1_000_001)
    need(len(raw) <= 1_000_000, "the manifest is too large")
    data = json.loads(raw, object_pairs_hook=unique)
    keys(data, ("id", "provider", "repo", "commit", "jobs"))
    need(isinstance(data["id"], str) and NAME.fullmatch(data["id"]), "id: use up to 31 of a-z, 0-9 and dash")
    need(data["provider"] == "cloud", "provider must be cloud")
    need(isinstance(data["commit"], str) and re.fullmatch(r"[0-9a-f]{40}|[0-9a-f]{64}", data["commit"]),
         "commit must be a full commit hash")
    need(isinstance(data["repo"], str) and data["repo"].startswith("/"), "repo must be an absolute path")
    jobs = data["jobs"]
    need(isinstance(jobs, list) and 1 <= len(jobs) <= MAX_JOBS, f"jobs must be a list of 1 to {MAX_JOBS}")
    for job in jobs:
        keys(job, ("name", "task", "files"), ("after", "model", "reason"))
        need(isinstance(job["name"], str) and NAME.fullmatch(job["name"]), "job name: use up to 31 of a-z, 0-9 and dash")
        job.setdefault("after", [])
        job.setdefault("model", "sonnet")
        need(job["model"] in ("haiku", "sonnet", "opus"), f"{job['name']}: model must be haiku, sonnet or opus")
        reason = job.get("reason")
        need((reason is not None) == (job["model"] == "opus"), f"{job['name']}: opus, and only opus, needs a reason")
        need(reason is None or isinstance(reason, str) and len(reason) <= 300 and reason[:1].isalnum()
             and reason.isprintable() and not _SECRET.search(reason), f"{job['name']}: reason must be one plain line")
        # Such a line would change the graph or the ownership that is validated here.
        need(isinstance(job["task"], str) and not CONTROL.search(job["task"]) and not DIRECTIVE.search(job["task"]),
             f"{job['name']}: task must be text without control characters and lines AFTER:, OWNS:, MODEL: or PIPELINE:")
    plan(jobs, 16)  # names, secrets, paths, overlaps, missing dependencies, circles

    repo = Path(data["repo"])
    need(not re.search(r"[|\x00-\x1f\x7f]", f"{repo}{ROOT}") and str(repo) == str(repo).strip(), "unsafe path of the repository or FCC_WORKER_DIR")
    need(repo.is_dir() and str(repo.resolve()) == data["repo"] == git(repo, "rev-parse", "--show-toplevel"),
         "repo must be the real path of the top folder of a git checkout")
    owned = []
    for job in jobs:
        for name in job["files"]:
            # The dispatcher drops a dot at the end; a link could lead to a path of another job.
            path = (repo / name).resolve()
            need(not name.endswith(".") and path.is_relative_to(repo) and path != repo, f"{job['name']}: unsafe path {name}")
            need(not any(path.is_relative_to(other) or other.is_relative_to(path) for other in owned),
                 f"{job['name']}: {name} overlaps another path")
            owned.append(path)
    at_commit(data)
    data["rules"] = rules_of(data["repo"])  # part of every task, so of what is approved
    return data, hashlib.sha256(json.dumps(data, sort_keys=True).encode()).hexdigest()


def at_commit(data):
    need(git(data["repo"], "rev-parse", "HEAD^{commit}") == data["commit"], "the checkout is not at the commit of the manifest")
    need(not git(data["repo"], "status", "--porcelain", "--untracked-files=normal"), "the checkout has uncommitted changes")


def folder_of(name):
    return ROOT / ".pipelines" / name


def sync(folder):
    fd = os.open(folder, os.O_RDONLY | os.O_DIRECTORY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def write(path, text):
    """A new private file in the place of the old one: a link there is replaced, not followed, and no old mode stays."""
    out = tempfile.NamedTemporaryFile("w", dir=path.parent, prefix=f".{path.name}.", delete=False)
    try:
        with out:
            out.write(text)
            out.flush()
            os.fsync(out.fileno())
        os.replace(out.name, path)
    finally:
        with contextlib.suppress(FileNotFoundError):
            os.unlink(out.name)


def save(folder, state):
    write(folder / "state.json", json.dumps(state, indent=1))
    sync(folder)


@contextlib.contextmanager
def locked(folder, wait):
    need(not folder.is_symlink() and not folder.parent.is_symlink(), "unsafe pipeline folder")
    os.chmod(folder, 0o700)
    fd = os.open(folder / "lock", os.O_WRONLY | os.O_APPEND | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
    with open(fd, "a") as lock:
        info = os.fstat(fd)
        need(stat.S_ISREG(info.st_mode) and info.st_uid == os.geteuid() and info.st_nlink == 1, "unsafe pipeline lock")
        os.fchmod(fd, 0o600)
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | (0 if wait else fcntl.LOCK_NB))
        except BlockingIOError:
            raise Refused("this pipeline is in use by another process") from None
        yield


def mark(state, name):
    return f"PIPELINE: {state['id']} {state['digest'][:16]} {name}"


def rules_of(repo):
    """What fcc-worker puts before each task, as its swarm_rules says it. In another shape nothing is sent:
    the receipts could not be compared with the manifest."""
    own = os.getenv("FCC_SWARM_RULES_FILE")
    if own and os.access(Path(repo) / own, os.R_OK):
        return (Path(repo) / own).read_bytes().decode()
    found = re.search(r"^swarm_rules\(\) \{$.*?<<'RULES'\n(.*?)^RULES$", (BIN / "fcc-worker").read_text(), re.M | re.S)
    need(found, "the swarm rules of fcc-worker were not found")
    return found[1]


def write_rows(folder, state, jobs, rules):
    """The rows for the dispatcher, and each file that was written with its text. The digest of each whole task, as a receipt must have it, goes into the state."""
    rows, files = [], {}
    for job, kept in zip(jobs, state["jobs"]):
        brief = folder / f"{job['name']}.md"
        head = [f"AFTER: {', '.join(job['after'])}"] if job["after"] else []
        head.append("OWNS: " + ", ".join("./" + name for name in job["files"]))  # a bare name is no path to the dispatcher
        if job["model"] == "opus":
            head.append(f"MODEL: opus, because {job['reason']}")
        text = "\n".join([*head, mark(state, job["name"]), "", job["task"], ""])
        write(brief, text)
        files[brief] = text
        whole = rules.rstrip("\n") + "\n\n" + text.rstrip("\n") + "\n"
        kept["task"] = hashlib.sha256(whole.encode()).hexdigest()
        rows.append(f"cloud:{job['model']} | {job['name']} | {state['repo']} | write | @{brief}\n")
    write(folder / "tasks", "".join(rows))
    files[folder / "tasks"] = "".join(rows)
    return str(folder / "tasks"), files


def receipt(cloud_id):
    """First value of each key: `base` is given again when a job starts from the work of others.
    None while the receipt is not whole: a line counts only with its end."""
    text = (ROOT / ".cloud" / cloud_id / "job").read_text()
    fields = {}
    for line in text[:text.rfind("\n") + 1].splitlines():
        key, _, value = line.partition("=")
        if fields.setdefault(key, value) != value and key in ("name", "tree", "access", "after", "model"):
            fields[key] += " / " + value  # these never change: two values agree with no manifest
    return fields if {"name", "tree", "base", "access", "model"} <= set(fields) else None


def reconcile(state):
    """Take over the ids of our jobs from the receipts of fcc-cloud, found by the mark in their task. Starts nothing.
    Also a job that has its id is looked for again: a second receipt means that it was sent twice."""
    jobs = state["jobs"]
    found, named = {job["name"]: [] for job in jobs}, {job["name"]: job for job in jobs}
    for folder in sorted((ROOT / ".cloud").glob("*")):
        match = CLOUD_ID.fullmatch(folder.name)
        if not match or match[1] not in found:
            continue
        known = named[match[1]]["id"] == folder.name  # ours for good, also when its task was changed since
        try:
            raw = (folder / "task").read_bytes()
            lines = raw.decode().splitlines()
        except (OSError, UnicodeError):  # gone, or not whole yet
            if known and (folder / "job").exists():
                named[match[1]]["problem"] = "its task cannot be read any more"
            continue
        with contextlib.suppress(OSError, UnicodeError):
            if known or mark(state, match[1]) in lines:
                told, job = None, named[match[1]]
                with contextlib.suppress(OSError, UnicodeError):
                    told = receipt(folder.name)
                if told is None and known and (folder / "job").exists():
                    job["problem"] = "its receipt cannot be read any more"
                # `after` is written behind the other fields: a job that should have it is not taken over without it.
                if told is not None and ("after" in told or not job["after"] or job["id"]):
                    told["task"] = hashlib.sha256(raw).hexdigest()
                    told["ownership"] = [line for line in lines if re.match(r"^\s*OWNS:", line, re.I)]
                    found[match[1]].append((folder.name, told))
    ids = {job["name"]: job["id"] or next((name for name, _ in found[job["name"]]), None) for job in jobs}
    for job in jobs:
        hits = found[job["name"]]
        # A job that waits is judged only when the ids it waits for are known: a problem stays for good.
        if hits and all(ids[name] for name in job["after"]):
            if not job["id"]:
                job["id"] = hits[0][0]
            told = dict(hits).get(job["id"], {})
            expected = {"name": job["name"], "tree": state["repo"], "base": state["commit"], "access": "write", "model": job["model"]}
            expected["task"] = job.get("task")
            expected["ownership"] = ["OWNS: " + ", ".join("./" + name for name in job["files"])]
            wrong = [key for key, value in expected.items() if told.get(key) != value]
            if set(told.get("after", "").split()) != {ids[name] for name in job["after"]}:
                wrong.append("after")
            if wrong:
                job["problem"] = "receipt differs from the manifest: " + ", ".join(wrong)
        # Kept in the checkpoint: a receipt that is cleaned later does not undo that it was there.
        sent = sorted({*job.get("seen", ()), *(name for name, _ in hits), *([job["id"]] if job["id"] else ())})
        if sent:
            job["seen"] = sent
        if len(sent) > 1:
            head = job.get("problem", "receipt differs from the manifest: ").split("sent more than once")[0]
            head += "" if head.endswith((": ", ", ")) else ", "
            job["problem"] = head + "sent more than once: " + " ".join(sent)


def submit(data, digest):
    need(os.getenv("CODEX_THREAD_ID") or os.getenv("FCC_SESSION_ID"), "run from Codex or set a private FCC_SESSION_ID")
    for tool in ("codex-free-swarm", "fcc-worker", "fcc-cloud"):
        need((BIN / tool).is_file(), f"{tool} is missing beside this program")
    folder = folder_of(data["id"])
    folder.mkdir(parents=True, exist_ok=True)
    with locked(folder, wait=False):
        need(not os.path.lexists(folder / "state.json"), f"{data['id']} was dispatched before and is never sent again: use --monitor {data['id']}")
        state = {"id": data["id"], "digest": digest, "repo": data["repo"], "commit": data["commit"], "provider": data["provider"],
                 "phase": "dispatching", "jobs": [{**{key: job[key] for key in ("name", "files", "after", "model")}, "id": None, "state": None}
                                                    for job in data["jobs"]]}
        rows, files = write_rows(folder, state, data["jobs"], data["rules"])
        env = environment()
        env["FCC_CLOUD_APPROVED_SHA"] = data["commit"]
        # Its dry run finds what would refuse the batch (not pushed, not signed in, OWNS of other sessions) while that costs no id.
        dry = subprocess.run(["bash", BIN / "fcc-worker", "swarm", "--strict-owns", "--plan", "-f", rows],
                             stdin=subprocess.DEVNULL, stdout=2, env=env, cwd=data["repo"])
        need(dry.returncode == 0, "the dispatcher refuses this batch, nothing was started")
        at_commit(data)
        for parent in (folder.parent, ROOT):
            sync(parent)
        need(all(path.read_bytes() == text.encode() for path, text in files.items()) and rules_of(data["repo"]) == data["rules"],
             "a brief or the swarm rules were changed after the check, nothing was started")
        save(folder, state)
        # From here on the jobs may exist, whatever happens to this process or that one.
        try:
            state["dispatch_exit"] = subprocess.run(["bash", BIN / "codex-free-swarm", "--cloud", rows],
                                                    stdin=subprocess.DEVNULL, stdout=2, env=env, cwd=data["repo"]).returncode
        except OSError:
            state["dispatch_exit"] = None
        reconcile(state)
        settle(state)
        save(folder, state)
    return state


def settle(state):
    if all(job["id"] for job in state["jobs"]):
        state["phase"] = "submitted"


def refresh(name):
    """One look: ids from the receipts, states from fcc-cloud. Returns the state and whether the cloud answered."""
    folder = folder_of(name)
    need((folder / "state.json").is_file(), f"no dispatched pipeline {name}")
    with locked(folder, wait=True):
        state = json.loads((folder / "state.json").read_text())
        reconcile(state)
        settle(state)
        save(folder, state)
        run = subprocess.run(["bash", BIN / "fcc-cloud", "status"], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                             text=True, errors="replace", env=environment(), cwd="/")
        answered = run.returncode == 0
        live = dict(line.split("\t")[:2] for line in run.stdout.splitlines() if "\t" in line) if answered else {}
        for job in state["jobs"]:
            if not job["id"]:
                continue
            told, before = None, job["state"]
            with contextlib.suppress(OSError):
                told = (ROOT / ".cloud" / job["id"] / "state").read_text().strip()
            if told in OVER:
                job["state"] = told
            elif job["id"] in live:
                job["state"] = live[job["id"]]
                job.pop("unlisted", None)
            elif answered and job["state"] not in OVER:  # a receipt may be cleaned once its job is over
                job["unlisted"] = job.get("unlisted", 0) + 1
                if job["unlisted"] >= UNLISTED or not (ROOT / ".cloud" / job["id"] / "job").exists():
                    job["state"] = "missing"
            # Cleaned later is fine. Gone before its end was seen here means: nobody compared what was done.
            if before not in OVER and job["state"] in OVER and not (ROOT / ".cloud" / job["id"] / "job").exists():
                job["problem"] = "its receipt was gone before it ended"
        save(folder, state)
    return state, answered


def verdict(state, answered=True):
    """Exit code and one word for the whole pipeline."""
    jobs = state["jobs"]
    if any(not job["id"] or job.get("problem") or job["state"] == "missing" for job in jobs):
        return 1, "ambiguous"
    if any(job["state"] not in OVER for job in jobs):
        return (3, "running") if answered else (75, "no answer")
    return (0, "ready for a person") if all(job["state"] == "done" for job in jobs) else (1, "failed")


def tip(state, job):
    """The commit a person is to check, as this checkout knows it."""
    with contextlib.suppress(Refused, OSError):
        return git(state["repo"], "rev-parse", "-q", "--verify", f"refs/fcc-cloud/{job['id']}^{{commit}}")
    return None


def report(state, word):
    out = {"pipeline": state["id"], "status": word, "repo": state["repo"], "commit": state["commit"],
           "jobs": [{key: job.get(key) for key in ("name", "id", "state", "problem") if key != "problem" or job.get(key)}
                    for job in state["jobs"]]}
    if word == "ambiguous":
        out["next"] = "Nothing is sent again. Look at https://claude.ai/code and fcc-cloud status; a job without an id may still run. " \
                      "What is really missing goes into a new manifest with a new id."
    elif word == "failed":
        out["next"] = "Read fcc-cloud result ID of each job that is not done. Nothing is sent again."
    elif word == "ready for a person":
        for row, job in zip(out["jobs"], state["jobs"]):
            row["tip"] = tip(state, job)
        out["handoff"] = {
            "gx_final_checks": "REQUIRED, NOT RUN", "merged": False, "approved": False,
            "steps": ["read each answer: fcc-cloud result ID",
                      "in the repository, make one local branch: fcc-worker gather --no-pr " + " ".join(job["id"] for job in state["jobs"]),
                      "run the mandatory final GX checks on exactly that branch",
                      "a person reviews, approves and merges"]}
    print(json.dumps(out, indent=2), flush=True)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter,
                                     allow_abbrev=False)
    parser.add_argument("manifest", nargs="?", metavar="MANIFEST")
    parser.add_argument("--save-plan", type=int, choices=range(1, 17), metavar="SLOTS",
                        help="save a redacted preview for 1-16 available cloud slots, never submit")
    parser.add_argument("--submit", action="store_true", help="start the jobs; without it only the plan is shown")
    parser.add_argument("--monitor", metavar="ID", help="look at a dispatched pipeline")
    parser.add_argument("--wait", action="store_true", help=f"with --monitor: look every {POLL} s until it is over or needs a person")
    args = parser.parse_args(argv)
    if args.save_plan and (args.submit or args.monitor):
        parser.error("--save-plan is preview only")
    if bool(args.manifest) == bool(args.monitor) or args.submit and args.monitor or args.wait and not args.monitor:
        parser.error("give MANIFEST [--submit] or --monitor ID [--wait]")
    os.umask(0o077)
    data = None
    try:
        if args.monitor:
            need(NAME.fullmatch(args.monitor), "bad pipeline id")
            while True:
                state, answered = refresh(args.monitor)
                code, word = verdict(state, answered)
                if not args.wait or code not in (3, 75):
                    report(state, word)
                    return code
                time.sleep(POLL)
        data, digest = load(args.manifest)
        if args.submit:
            state = submit(data, digest)
            code, word = verdict(state)
            report(state, "submitted" if code == 3 else word)
            return 0 if code == 3 else code
        waves = plan(data["jobs"], args.save_plan or 16)
        if args.save_plan:
            # Only the approved cloud provider and per-job models from load(). Never persist
            # free-form text, repository paths or file names in the scheduling checkpoint.
            folder = ROOT / ".plans" / f"{digest}-{args.save_plan}"
            folder.mkdir(mode=0o700, parents=True, exist_ok=True)
            schedule = {"digest": digest, "provider": "cloud", "slots": args.save_plan,
                        "tests": "fcc-worker test", "waves": [
                            [{"id": hashlib.sha256(f"{digest}:{job['name']}".encode()).hexdigest(),
                              "model": job["model"]} for job in wave] for wave in waves]}
            with locked(folder, wait=True):
                save(folder, schedule)
            print(json.dumps(schedule))
            return 0
        print(json.dumps({"pipeline": data["id"], "status": "preview, nothing was started", "provider": data["provider"],
                          "repo": data["repo"], "commit": data["commit"], "digest": digest,
                          "dispatched_before": (folder_of(data["id"]) / "state.json").exists(),
                          "waves": [[{key: job[key] for key in ("name", "model", "files", "after")} for job in wave] for wave in waves]}, indent=2))
        return 0
    except (ValueError, OSError, subprocess.SubprocessError, RecursionError) as error:
        print(f"fcc_turbo_coordinator: {error}", file=sys.stderr)
        # A failure after the checkpoint is no refusal: the jobs may exist.
        return 1 if data and not isinstance(error, Refused) and (folder_of(data["id"]) / "state.json").exists() else 2
    except KeyboardInterrupt:
        print("fcc_turbo_coordinator: interrupted; --monitor ID goes on from the checkpoint", file=sys.stderr)
        return 130


if __name__ == "__main__":
    sys.exit(main())
