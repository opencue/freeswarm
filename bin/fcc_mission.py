#!/usr/bin/env python3
"""Coordinate bounded Codex waves. Only publish explicitly reviewed missions."""
import argparse
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import tempfile
import time

BIN = Path(__file__).resolve().parent
sys.path.insert(0, str(BIN))
import fcc_quality as quality
import fcc_board as board
import fcc_living as living
import fcc_queue as queue
from fcc_team import classify, direct, scores
from fcc_capacity import choose
from fcc_conflicts import check_tree, predict
from fcc_lessons import recommend
from fcc_visual import design, visual
from fcc_control import render
from fcc_notes import handoff, read_note
from fcc_waves import plan

ROOT = Path(os.getenv("FCC_WORKER_DIR") or Path(os.getenv("FCC_HOME") or Path.home()/".fcc")/"workers").resolve()
SESSION = os.getenv("FCC_SESSION_ID") or os.getenv("CLAUDE_CODE_SESSION_ID") or os.getenv("CODEX_THREAD_ID")
SNAPSHOTS = ROOT/".codex-missions"
ID = r"[0-9]{4}-[0-9]{6}-[a-zA-Z0-9_.-]+-[0-9]+"


def git(*args):
    return subprocess.check_output(["git", *args], text=True).strip()


def leader_base():
    branch = git("symbolic-ref", "HEAD").removeprefix("refs/heads/")
    if branch.startswith("agent/"):
        return git("config", "--get", f"branch.{branch}.guardexBase")
    return branch


def origin_key():
    fetch = subprocess.check_output(["git", "remote", "get-url", "--all", "origin"])
    push = subprocess.check_output(["git", "remote", "get-url", "--push", "--all", "origin"])
    if fetch != push or fetch.count(b"\n") != 1:
        raise ValueError("mission needs one matching fetch and push URL")
    return hashlib.sha256(fetch + push).hexdigest()


def save(folder, state):
    with tempfile.NamedTemporaryFile(mode="w", dir=folder, delete=False) as out:
        json.dump(state, out)
    os.replace(out.name, folder/"state.json")


def batch(folder, rows, review=False):
    with tempfile.TemporaryDirectory(dir=folder) as temp:
        tasks = Path(temp)/"tasks"
        with tasks.open("w") as out:
            for i, (name, tree, prompt) in enumerate(rows):
                brief = Path(temp)/str(i)
                brief.write_text(prompt)
                print("codex", name, tree, "read" if review else "write", "@"+str(brief),
                      sep=" | ", file=out)
        cmd = [BIN/"codex-free-swarm", "--codex"]
        if not review:
            cmd.append("--collect")
        report = subprocess.check_output([*cmd, tasks], text=True)
    if review:
        ids = re.findall(r"^("+ID+r") done check=", report, re.M)
    else:
        prefix = "collected: fcc-worker gather --codex "
        ids = [part for line in report.splitlines() if line.startswith(prefix)
               for part in line[len(prefix):].split()]
    if len(ids) != len(rows) or not all(re.fullmatch(ID, token) for token in ids):
        raise ValueError("incomplete wave receipt")
    for (name, tree, _), token in zip(rows, ids):
        meta = (ROOT/token/"meta").read_text().splitlines()
        if not all(item in meta for item in ("name="+name, "session="+SESSION, "dir="+str(tree), "engine=codex")):
            raise ValueError("wrong worker receipt")
    return ids


def record(item, token):
    item.setdefault("attempts", []).append(token)
    count = board.metrics(ROOT/token)[2]
    previous = item.get("tokens", 0)
    item["tokens"] = None if count is None or previous is None else previous+count
    # Never infer a provider charge from a token count or a route name.
    for line in reversed(board.read(ROOT/token/"out.json", 65536).splitlines()):
        try:
            event = json.loads(line)
        except ValueError:
            continue
        if isinstance(event, dict) and event.get("type") == "result":
            charge = event.get("total_cost_usd")
            previous = item.get("cost_usd", 0)
            if type(charge) in (float, int) and 0 <= charge < 1e6 and previous is not None:
                item["cost_usd"] = previous+charge
                return
            break
    item["cost_usd"] = None


def checkout(tree, state):
    cmd = ["git", "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false"]
    if state.get("follow"):
        # Inspect the draft index before checking out even one file. This
        # includes nested .gitattributes and previously tracked files.
        subprocess.run([*cmd, "worktree", "add", "-q", "--detach", "--no-checkout", tree, state["head"]], check=True)
        cmd += ["-C", tree]
        # Literal driver names can look like check-attr sentinel values.
        config = subprocess.run([*cmd, "config", "--name-only", "--get-regexp",
                                 r"^filter\.(unset|unspecified)\."], stdout=subprocess.DEVNULL)
        if config.returncode != 1:
            raise ValueError("ambiguous draft filter configuration")
        for driver in ("unset", "unspecified"):
            for operation in ("process", "smudge", "clean"):
                cmd.extend(["-c", f"filter.{driver}.{operation}="])
        subprocess.run([*cmd, "read-tree", state["head"]], check=True)
        files = subprocess.check_output([*cmd, "ls-files", "-z"])
        attrs = subprocess.check_output([*cmd, "check-attr", "--cached", "-z", "--stdin", "filter"], input=files)
        if any(value not in (b"unspecified", b"unset") for value in attrs.split(b"\0")[2::3]):
            raise ValueError("draft contains filtered paths; refusing checkout")
        subprocess.run([*cmd, "checkout-index", "--all"], check=True)
    else:
        subprocess.run([*cmd, "worktree", "add", "-q", "--detach", tree, state["head"]], check=True)


def run_wave(folder, state, wave, notes, repair):
    pending, findings, seen = wave, {}, set()
    peers = {}
    if state.get("discuss") and len(wave) > 1:
        for job in wave:
            state["jobs"][job["name"]].update(status="discussing", started=time.time())
        save(folder, state)
        rows = []
        for job in wave:
            name = job["name"]
            tree = folder/"discussion"/name
            checkout(tree, state)
            rows.append((name, tree, "Read only. Inspect tracked paths using git ls-files. "
                         "Propose one short interface contract for your peers, no code, commands in the reply or secrets. "
                         "Your scope: "+json.dumps(job["files"])+" Goal: "+json.dumps(job["task"])))
        for (name, _, _), token in zip(rows, batch(folder, rows, review=True)):
            peers[name] = read_note(ROOT/token)
            if not peers[name]:
                raise ValueError("unsafe discussion: "+name)
            state["jobs"][name]["discussion"] = token
            record(state["jobs"][name], token)
    round_no = 0
    while pending:
        rows = []
        for job in pending:
            name = job["name"]
            if any(not notes.get(dep) for dep in job.get("after", [])):
                raise ValueError("missing dependency evidence: "+name)
            item = state["jobs"][name]
            item.update(status="writing", repairs=round_no)
            item.setdefault("started", time.time())
            item.pop("id", None)
            item.pop("checksum", None)
            tree = folder/("work" if not round_no else "retry" if round_no == 1 else f"retry{round_no}")/name
            checkout(tree, state)
            prompt = ("OWNS: "+", ".join(job["files"])+"\nImplement this task on a clean base: "
                      + json.dumps(job["task"]) + handoff(job, notes)
                      + "\nNo staging, commits, delegation, tests or builds. Return one short evidence note.")
            prompt += quality.context({n: text for n, text in peers.items() if n != name})
            prompt += "\nFCC role: "+item.setdefault("role", classify(job["files"][0]))
            if name in findings:
                prompt += "\nRedo the entire original task from scratch, addressing this previous defect:\n"
                prompt += quality.repair_prompt(job["task"], findings[name])
            rows.append((name, tree, prompt))
        save(folder, state)
        if git("rev-parse", "HEAD") != state.get("leader", state["head"]) or leader_base() != state["base"]:
            raise ValueError("leader moved")
        ids = batch(folder, rows)
        for job, token in zip(pending, ids):
            name = job["name"]
            checksum = (SNAPSHOTS/token/"checksum").read_text().split()[0]
            receipt = (SNAPSHOTS/token/"job").read_text().splitlines()
            if "head="+state["head"] not in receipt or "base="+state["base"] not in receipt:
                raise ValueError("snapshot base changed")
            notes[name] = read_note(ROOT/token)
            record(state["jobs"][name], token)
            if not notes[name]:
                raise ValueError("missing, unsafe or blocked writer result: "+name)
            state["jobs"][name].update(id=token, checksum=checksum, status="reviewing" if repair else "done",
                                       note_hash=hashlib.sha256(notes[name].encode()).hexdigest())
        save(folder, state)
        if not repair:
            return
        checks, expected = [], {}
        with tempfile.TemporaryDirectory(dir=folder) as temp:
            for job, token in zip(pending, ids):
                name = job["name"]
                tree = Path(temp)/token
                patch = (SNAPSHOTS/token/"patch").read_bytes()
                if hashlib.sha256(patch).hexdigest() != state["jobs"][name]["checksum"]:
                    raise ValueError("snapshot changed before review")
                # Only populate the index. Never materialize worker-supplied
                # attributes or invoke checkout filters in the coordinator.
                isolated = dict(os.environ, GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1",
                                GIT_ATTR_NOSYSTEM="1", GIT_CONFIG_COUNT="0")
                subprocess.run(["git", "-c", "core.hooksPath=/dev/null", "clone", "--shared", "--no-checkout",
                                "--template=", "-q", state["repo"], tree], env=isolated, check=True)
                cmd = ["git", "-C", tree, "-c", "core.hooksPath=/dev/null"]
                subprocess.run([*cmd, "update-ref", "--no-deref", "HEAD", state["head"]], env=isolated, check=True)
                subprocess.run([*cmd, "read-tree", "HEAD"], env=isolated, check=True)
                subprocess.run([*cmd, "apply", "--cached", "--whitespace=nowarn", "-"], env=isolated, input=patch, check=True)
                diff = subprocess.check_output(shlex.split(quality.REVIEW_DIFF), cwd=tree)
                if not diff or re.search(rb"^Binary files .* differ$", diff, re.M):
                    raise ValueError("review requires a nonempty text diff")
                expected[name] = hashlib.sha256(diff).digest()
                checks.append((name, tree, quality.review_prompt(job["task"] + handoff(job, notes), staged=True)))
            reviews = batch(folder, checks, review=True)
        retry = []
        for job, token in zip(pending, reviews):
            name = job["name"]
            feedback = read_note(ROOT/token, verdict=True, expected=expected[name]).strip()
            record(state["jobs"][name], token)
            verdict = quality.verdict(feedback)
            if verdict == "pass":
                state["jobs"][name]["status"] = "done"
            elif (verdict == "repair" and round_no < state.get("max_repairs", 1) and (name, feedback) not in seen and
                  any(feedback.startswith("REPAIR: "+path+":") for path in job["files"])):
                findings[name] = feedback
                seen.add((name, feedback))
                retry.append(job)
            else:
                raise ValueError("blocked or repair exhausted: "+name)
        pending = retry
        round_no += 1
        save(folder, state)


def active():
    if not ROOT.is_dir():
        return []
    return [p for p in ROOT.iterdir() if not p.name.startswith(".") and not p.is_symlink()
            and (p/"pid").is_file() and board.status(p) in ("queued", "running")]


def capacity():
    return choose(16, board.capacity(), len(active()), os.environ)


def check_tracked(jobs, ref):
    tree = subprocess.check_output(["git", "ls-tree", "-rz", "--full-tree", "--name-only", ref])
    check_tree([path for job in jobs for path in job["files"]], os.fsdecode(tree).split("\0")[:-1])


def preflight(jobs, repo):
    busy = []
    for path in active():
        meta = board.read(path/"meta").splitlines()
        tree = next((s[4:] for s in meta if s.startswith("dir=")), None)
        if not tree or not Path(tree).is_dir():
            continue
        common = subprocess.run(["git", "-C", tree, "rev-parse", "--path-format=absolute", "--git-common-dir"],
                                capture_output=True, text=True)
        if not common.returncode and common.stdout.strip() == repo:
            busy.extend(s[5:] for s in meta if s.startswith("owns="))
    base = "refs/remotes/origin/"+leader_base()
    top = git("rev-parse", "--show-toplevel")
    inspect = ["git", "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null"]
    keys = subprocess.run([*inspect, "config", "-z", "--name-only", "--get-regexp",
                           r"^filter\..*\.(clean|process)$"], cwd=top, stdout=subprocess.PIPE)
    if keys.returncode not in (0, 1):
        raise ValueError("cannot inspect checkout filters")
    for key in os.fsdecode(keys.stdout).split("\0")[:-1]:
        if not re.fullmatch(r"filter\.[a-zA-Z0-9._-]+\.(clean|process)", key):
            raise ValueError("unsupported filter name")
        inspect.extend(["-c", key+"="])
    changed = set()
    paths = [path for job in jobs for path in job["files"]]
    ignored = subprocess.run([*inspect, "check-ignore", "--stdin", "-z"], cwd=top,
                             input=os.fsencode("\0".join(paths)+"\0"), stdout=subprocess.PIPE)
    if ignored.returncode not in (0, 1):
        raise ValueError("could not check ignored ownership")
    changed.update(os.fsdecode(ignored.stdout).split("\0")[:-1])
    for args in (["diff", "--no-renames", "--name-only", "-z", "HEAD", base],
                 ["diff", "--no-renames", "--name-only", "-z", "HEAD"],
                 ["diff", "--cached", "--no-renames", "--name-only", "-z", "HEAD"],
                 ["ls-files", "--others", "--exclude-standard", "-z"]):
        changed.update(os.fsdecode(subprocess.check_output([*inspect, *args], cwd=top)).split("\0")[:-1])
    hits = predict(jobs, changed, busy)
    # Unchanged tracked paths are absent from every diff. Only an exact
    # existing filename may be edited, never a case alias or file/directory clash.
    check_tracked(jobs, base)
    if hits:
        raise ValueError("conflicts: "+json.dumps(hits[:20]))


def execute(folder, state, waves, step):
    notes = {}
    for wave in waves[:state["wave"]]:
        for job in wave:
            item = state["jobs"][job["name"]]
            token = item["id"]
            if item["status"] != "done" or not re.fullmatch(ID, token):
                raise ValueError("unsafe checkpoint")
            patch = (SNAPSHOTS/token/"patch").read_bytes()
            note = read_note(ROOT/token)
            if (not note or hashlib.sha256(patch).hexdigest() != item["checksum"]
                    or hashlib.sha256(note.encode()).hexdigest() != item["note_hash"]):
                raise ValueError("checkpoint evidence changed")
            notes[job["name"]] = note
    try:
        for i in range(state["wave"], len(waves)):
            state.update(status="running", wave=i+1)
            try:
                run_wave(folder, state, waves[i], notes, state["repair"])
            finally:
                for job in waves[i]:
                    item = state["jobs"][job["name"]]
                    if "started" in item:
                        item["seconds"] = round(max(0, time.time()-item["started"]), 2)
            if step and i+1 < len(waves):
                state["status"] = "paused"
                return
        state["status"] = "ready"
    except BaseException:
        state["status"] = "blocked"
        for item in state["jobs"].values():
            if item["status"] not in ("queued", "done"):
                item["status"] = "blocked"
        raise
    finally:
        save(folder, state)
        print(render(state))


def main():
    # Keep one absolute store when dispatch changes cwd to a different project.
    os.environ["FCC_WORKER_DIR"] = str(ROOT)
    if os.environ.get("FCC_HOME"):
        os.environ["FCC_HOME"] = str(Path(os.environ["FCC_HOME"]).resolve())
    parser = argparse.ArgumentParser()
    commands = parser.add_subparsers(dest="action", required=True)
    commands.add_parser("capacity")
    commands.add_parser("lessons")
    commands.add_parser("queue")
    commands.add_parser("drain").add_argument("--detach", action="store_true")
    bg = commands.add_parser("background")
    bg.add_argument("id")
    bg.add_argument("command")
    remove = commands.add_parser("dequeue")
    remove.add_argument("id")
    director = commands.add_parser("direct")
    director.add_argument("goal")
    director.add_argument("paths", nargs="+")
    designer = commands.add_parser("design")
    designer.add_argument("before")
    designer.add_argument("after")
    designer.add_argument("paths", nargs="+")
    commands.add_parser("visual").add_argument("url")
    for action in ("plan", "check", "start", "resume", "status", "score", "publish", "enqueue"):
        sub = commands.add_parser(action)
        if action not in ("plan", "check"):
            sub.add_argument("id")
        if action in ("plan", "check", "start", "resume", "enqueue"):
            sub.add_argument("file", type=Path)
        if action == "enqueue":
            sub.add_argument("--priority", type=int, default=0, choices=range(10))
        if action in ("plan", "start"):
            sub.add_argument("--jobs", default="4")
        if action in ("start", "resume"):
            sub.add_argument("--step", action="store_true")
        if action == "start":
            sub.add_argument("--repair", action="store_true")
            sub.add_argument("--max-repairs", type=int, choices=(1, 2, 3))
            sub.add_argument("--discuss", action="store_true")
            sub.add_argument("--follow", help="work from this published draft and keep its PR")
        if action == "publish":
            sub.add_argument("--onto", help="previous published mission ID")
        if action == "score":
            sub.add_argument("--agents", action="store_true")
    args = parser.parse_args()
    if args.action in ("direct", "design"):
        goal = args.goal if args.action == "direct" else design(args.before, args.after)
        print(json.dumps(direct(goal, args.paths), ensure_ascii=False, indent=2))
        return
    if args.action == "capacity":
        print(json.dumps(capacity()))
        return
    if args.action == "visual":
        visual(args.url)
        return
    if args.action in ("queue", "drain", "dequeue"):
        if not SESSION:
            raise ValueError("need a session")
        for key in git("rev-parse", "--local-env-vars").splitlines():
            os.environ.pop(key, None)
        directory = queue.queue(ROOT, SESSION)
        if args.action == "drain":
            if args.detach:
                log = directory/f"drain-{time.time_ns()}.log"
                with log.open("x") as stream:
                    child = subprocess.Popen([BIN/"codex-free-swarm", "mission", "drain"],
                                             stdin=subprocess.DEVNULL, stdout=stream, stderr=stream,
                                             start_new_session=True)
                print("dispatcher", child.pid, log)
                return
            return queue.drain(directory, BIN/"codex-free-swarm", capacity)
        if args.action == "dequeue":
            if not re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9_.-]{0,47}", args.id):
                raise ValueError("invalid queue ID")
            with (directory/"lock").open("a") as lock:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                (directory/(args.id+".json")).unlink()
            return
        for row in queue.entries(directory):
            print(row["priority"], row["name"])
        return
    if args.action not in ("plan", "status", "score"):
        for key in git("rev-parse", "--local-env-vars").splitlines():
            os.environ.pop(key, None)
        repo = git("rev-parse", "--path-format=absolute", "--git-common-dir")
    if args.action == "lessons":
        states = []
        for folder in board.latest(ROOT/".missions", 100):
            try:
                entry = json.loads(board.read(folder/"state.json", 65536))
            except ValueError:
                continue
            if isinstance(entry, dict) and entry.get("repo") == repo:
                states.append(entry)
        print(json.dumps(recommend(states)))
        return
    if hasattr(args, "file"):
        manifest = json.loads(args.file.read_text())
        if not isinstance(manifest, dict) or set(manifest) != {"jobs"}:
            raise ValueError("expected jobs manifest")
        digest = hashlib.sha256(json.dumps(manifest, sort_keys=True).encode()).hexdigest()
        limit = getattr(args, "jobs", "4")
        if limit == "auto":
            decision = capacity()
            limit = decision["slots"]
            if not limit:
                if "FCC_QUEUED_IDENTITY" in os.environ:
                    raise SystemExit(75)
                raise ValueError("no slots: "+decision["reason"])
        waves = plan(manifest["jobs"], int(limit))
        if not waves:
            raise ValueError("empty mission")
        for job in manifest["jobs"]:
            if set(job) - {"name", "task", "files", "after"}:
                raise ValueError("unknown job field")
            if any(not re.search(r"[./]", path) or path.endswith(".") for path in job["files"]):
                raise ValueError("OWNS paths need an extension or directory and no trailing dot")
        if args.action == "check":
            preflight(manifest["jobs"], repo)
        if args.action in ("plan", "check"):
            for i, wave in enumerate(waves, 1):
                print("wave", i, *(j["name"] for j in wave), flush=True)
            return
    if not re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9_.-]{0,47}", args.id):
        raise ValueError("invalid mission ID")
    folder = ROOT/".missions"/args.id
    if args.action == "score":
        jobs = json.loads((folder/"state.json").read_text())["jobs"]
        if args.agents:
            jobs = {name: dict(item, role=name) for name, item in jobs.items()}
        print(json.dumps(scores(jobs)))
        return
    if args.action == "status":
        print(render(json.loads((folder/"state.json").read_text())))
        return
    if not SESSION or not SESSION.isprintable() or "|" in str(folder) or not str(folder).isprintable():
        raise ValueError("need a Codex session and safe FCC worker directory")
    os.environ["FCC_SESSION_ID"] = SESSION
    os.environ["CODEX_THREAD_ID"] = SESSION
    origin = origin_key()
    def prior(name, current):
        if not re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9_.-]{0,47}", name):
            raise ValueError("invalid previous mission")
        previous = json.loads((folder.parent/name/"state.json").read_text())
        return previous, living.verify(previous, current)
    if args.action in ("enqueue", "start", "resume"):
        identity = dict(head=git("rev-parse", "HEAD"), base=leader_base(), repo=repo, checkout=git("rev-parse", "--show-toplevel"),
                        origin=origin, session=SESSION, manifest=digest)
        if args.action == "start" and "FCC_QUEUED_IDENTITY" in os.environ:
            if json.loads(os.environ["FCC_QUEUED_IDENTITY"]) != identity:
                raise ValueError("queued checkout changed")
        preflight(manifest["jobs"], repo)
    if args.action == "enqueue":
        if folder.exists():
            raise ValueError("mission exists")
        return queue.enqueue(queue.queue(ROOT, SESSION), args.id, manifest, args.priority, identity)
    if args.action == "start":
        if args.follow:
            _, (_, tip, _) = prior(args.follow, identity)
            git("merge-base", "--is-ancestor", identity["head"], tip)
            check_tracked(manifest["jobs"], tip)
        folder.mkdir(parents=True, mode=0o700)
    with (folder/"lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        if args.action in ("start", "resume"):
            os.environ["FCC_MISSION_ID"] = args.id
            os.environ["FCC_MISSION_ORIGIN"] = origin
            os.environ.pop("FCC_MISSION_HEAD", None)
            if args.action == "resume":
                state = json.loads((folder/"state.json").read_text())
            follow = args.follow if args.action == "start" else state.get("follow")
            if follow:
                _, (_, tip, _) = prior(follow, identity)
                git("merge-base", "--is-ancestor", identity["head"], tip)
                check_tracked(manifest["jobs"], tip)
                identity.update(leader=identity["head"], head=tip, follow=follow)
                os.environ["FCC_MISSION_HEAD"] = tip
            if args.action == "start":
                state = dict(**identity, status="running", wave=0, limit=int(limit),
                             repair=bool(args.repair or args.max_repairs), max_repairs=args.max_repairs or 1,
                             discuss=args.discuss,
                             jobs={j["name"]: dict(status="queued", role=classify(j["files"][0]))
                                   for wave in waves for j in wave})
            else:
                if state["status"] != "paused" or any(state.get(k) != v for k,v in identity.items()):
                    raise ValueError("need paused mission with unchanged manifest, session and repository")
                waves = plan(manifest["jobs"], state["limit"])
            return execute(folder, state, waves, args.step)
        state = json.loads((folder/"state.json").read_text())
        if state.get("checkout") != git("rev-parse", "--show-toplevel"):
            raise ValueError("wrong leader checkout")
        if state["origin"] != origin:
            raise ValueError("mission origin changed")
        if args.action == "background":
            if (state["repo"] != repo or state["session"] != SESSION or not args.command.strip()
                    or not args.command.isprintable() or args.command.startswith("-")
                    or quality._SECRET.search(args.command)):
                raise ValueError("need matching session and non-sensitive cloud check")
            _, tip, _ = living.verify(state, state)
            subprocess.run([BIN/"fcc-worker", "test", "--detach", "-s", tip, args.command], check=True)
            return
        if state["status"] not in ("ready", "publishing") or state["repo"] != repo or state["session"] != SESSION:
            raise ValueError("mission is not ready in this repository and session")
        ids = [item["id"] for item in state["jobs"].values()]
        for item in state["jobs"].values():
            note = read_note(ROOT/item["id"])
            if not note or hashlib.sha256(note.encode()).hexdigest() != item["note_hash"]:
                raise ValueError("publication evidence changed")
        branch = "swarm/"+ids[0].replace(".", "-")
        if state["status"] == "ready" and subprocess.run(
                ["git", "show-ref", "--verify", "--quiet", "refs/heads/"+branch]).returncode == 0:
            raise ValueError("publication branch already exists: "+branch)
        def consumed():
            return (any((SNAPSHOTS/token/"gathered").exists() for token in ids) or
                    subprocess.run(["git", "show-ref", "--verify", "--quiet", "refs/heads/"+branch]).returncode != 1)

        if consumed():
            state["status"] = "recovery"
            save(folder, state)
            raise ValueError("partial publication: inspect publication.log and gathered records")
        extra, parent = [], ""
        if state.get("follow"):
            if args.onto and args.onto != state["follow"]:
                raise ValueError("draft binding changed")
            args.onto = state["follow"]
        if args.onto:
            previous, (target, parent, link) = prior(args.onto, state)
            if state.get("follow") and state["head"] != parent:
                raise ValueError("draft moved since start")
            extra = ["--no-pr"]
        if state["status"] == "publishing" and state.get("onto") != args.onto:
            raise ValueError("interrupted publication must retain its chosen destination")
        state.update(status="publishing", onto=args.onto)
        save(folder, state)
        log = folder/"publication.log"
        try:
            with log.open("a") as out:
                start = out.tell()
                result = subprocess.run([BIN/"fcc-worker", "gather", "--codex", *ids, *extra],
                                        env={**os.environ, "FCC_PUBLISH_MISSION": args.id, "FCC_MISSION_BASE": state["base"],
                                             "FCC_APPEND_TIP": parent,
                                             "FCC_DRAFT_BASE": previous.get("inherited", "") if parent else ""},
                                        stdout=out, stderr=subprocess.STDOUT, pass_fds=(lock.fileno(),))
            with log.open("rb") as stream:
                stream.seek(start)
                report = stream.read().decode(errors="replace")
            print(report, end="")
            if not result.returncode:
                receipts = re.findall(r"^assembled commit: ([a-f0-9]{40}(?:[a-f0-9]{24})?)$", report, re.M)
                if len(receipts) != 1:
                    raise ValueError("invalid assembly receipt")
                tip = receipts[0]
                if git("rev-parse", "--verify", "refs/heads/"+branch) != tip:
                    raise ValueError("assembly branch moved")
                if parent:
                    living.verify(previous, state)
                    destination = git("remote", "get-url", "origin")
                    digest = hashlib.sha256(((destination+"\n")*2).encode()).hexdigest()
                    if digest != origin or origin_key() != origin or subprocess.run(
                            ["git", "config", "--get-regexp", r"^url\..*\.(pushinsteadof|insteadof)$"],
                            stdout=subprocess.DEVNULL).returncode != 1:
                        raise ValueError("draft destination changed")
                    git("merge-base", "--is-ancestor", parent, tip)
                    ref = "refs/heads/"+target
                    subprocess.run(["git", "push", "--no-follow-tags", "--recurse-submodules=no",
                                    "--force-with-lease="+ref+":"+parent, destination, tip+":"+ref],
                                   check=True, pass_fds=(lock.fileno(),))
                    living.verify(previous, state, tip)
                    state.update(status="published", pr=link, branch=target, tip=tip,
                                 inherited=previous["inherited"], previous=args.onto)
                    save(folder, state)
                    print("pull request:", link)
                    return
        except BaseException:
            state["status"] = "recovery" if consumed() else "ready"
            save(folder, state)
            raise
        if result.returncode:
            # Gather marks consumed IDs before push; never retry a partial publication.
            state["status"] = "recovery" if consumed() else "ready"
            save(folder, state)
            raise ValueError(f"inspect publication progress before retrying: {log}")
        links = re.findall(r"^pull request: (https://[\w.-]+/[\w.-]+/[\w.-]+/pull/[0-9]+)$", report, re.M)
        if len(links) != 1:
            state["status"] = "recovery"
            save(folder, state)
            raise ValueError("missing PR receipt; inspect publication.log")
        state.update(status="published", pr=links[0], branch=branch, tip=tip,
                     inherited=git("rev-parse", "--verify", f"{tip}~{len(ids)}"))
        save(folder, state)


if __name__ == "__main__":
    os.umask(0o077)
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit("mission: "+str(error))
