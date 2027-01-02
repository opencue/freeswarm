#!/usr/bin/env python3
"""Choose tests from a manifest you wrote and, only with --run, send them to the cloud.

  fcc_turbo_matrix.py --example > ~/matrix.json                    a manifest to start from
  fcc_turbo_matrix.py ~/matrix.json --changed src/a.ts src/b.ts    plan: what these paths need
  git diff -z --name-only BASE | fcc_turbo_matrix.py ~/matrix.json --changed0
  fcc_turbo_matrix.py ~/matrix.json --final --run -d ROOT -j 4     run every required entry

Manifest: {"tests": [{"name", "command", "paths", "after", "required"}]}
  command   one shell command; it goes unchanged, as one argument, to
            fcc-worker test -d ROOT COMMAND  and is never run on this computer
  paths     files, folders or patterns below ROOT; * and ** also match across folders
  after     names that must pass first (they are selected too); default []
  required  part of --final; default true

The manifest decides what is run with your account, so it must be a file of yours outside every git
working tree, which nobody else can write to or exchange (chmod go-w, also for its folders). Do not pass on one that came out of a
repository, an issue or a pull request.

Every argument after --changed is a path, also one like --run: give all options before it.
--run needs a commit in ROOT. Each test is bound to it, and fcc-cloud refuses to start one when HEAD has moved.
A result counts only for that commit (temporary test-door commits are not proof),
and nothing passes when HEAD has moved by the end.

The result is JSON on stdout. Nothing is tried again.
Exit: 0 planned, or every selected test passed; 1 a test failed; 2 wrong input or nothing to run;
      75 no place or quota; 96 no trustworthy result; 130 interrupted.
"""
import argparse
import json
import os
import re
import signal
import stat
import subprocess
import sys
import tempfile
import time
from graphlib import CycleError, TopologicalSorter
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from fcc_quality import _SECRET  # noqa: E402

WORKER = str(Path(__file__).resolve().with_name("fcc-worker"))
MAX_BYTES = 1 << 20
MAX_JOBS = 16
NAME = re.compile(r"[a-zA-Z0-9][a-zA-Z0-9_.-]{0,47}")
# fcc-cloud writes this line only when the command itself ran and its result was verified.
RAN = re.compile(r"^\[fcc-cloud\] ([0-9a-f]{12}) exit=(0|[1-9][0-9]{0,2}) \(", re.M)

EXAMPLE = {"tests": [
    {"name": "type", "command": "pnpm install --frozen-lockfile && pnpm exec tsc --noEmit",
     "paths": ["src", "tests", "tsconfig.json", "package.json", "pnpm-lock.yaml"]},
    {"name": "unit", "command": "pnpm install --frozen-lockfile && pnpm exec vitest run tests/unit",
     "paths": ["src", "tests/unit", "package.json", "pnpm-lock.yaml"]},
    {"name": "api", "command": "pnpm install --frozen-lockfile && pnpm exec vitest run tests/api",
     "paths": ["src/api", "tests/api", "package.json", "pnpm-lock.yaml"], "after": ["type"]},
    {"name": "database", "command": "pnpm install --frozen-lockfile && pnpm exec vitest run tests/database",
     "paths": ["src/db", "migrations", "tests/database", "package.json", "pnpm-lock.yaml"], "after": ["type"]},
    {"name": "build", "command": "pnpm install --frozen-lockfile && pnpm run build",
     "paths": ["src", "public", "package.json", "pnpm-lock.yaml"], "after": ["type"]},
    *({"name": "e2e-" + engine,
       "command": "pnpm install --frozen-lockfile && pnpm exec playwright install --with-deps " + engine +
                  " && pnpm exec playwright test tests/e2e --project=" + engine,
       "paths": ["src", "public", "tests/e2e", "package.json", "pnpm-lock.yaml"], "after": ["build"]}
      for engine in ("chromium", "firefox", "webkit")),
    {"name": "accessibility",
     "command": "pnpm install --frozen-lockfile && pnpm exec playwright install --with-deps chromium"
                " && pnpm exec playwright test tests/accessibility --project=chromium",
     "paths": ["src", "public", "tests/accessibility", "package.json", "pnpm-lock.yaml"], "after": ["build"]},
]}


def _path(value, what):
    """A relative path without . or .. parts: anything else would silently match nothing."""
    if (not isinstance(value, str) or not value or "\0" in value
            or any(part in ("", ".", "..") for part in value.split("/"))):
        raise ValueError(f"{what} must be a plain path relative to the root: {value!r}")
    return value


def _matches(pattern, path):
    # Wildcards cross folders on purpose: a doubtful match runs a test too many, never one too few.
    # Follows all places in the path at once: a regular expression tries them one after the other, which can take years.
    places = {0}
    for part in re.findall(r"\*\*/|\*+|\?|[^*?]+", pattern):
        if part == "**/":
            places |= {at + 1 for at in range(min(places), len(path)) if path[at] == "/"}
        elif part[0] == "*":
            places = set(range(min(places), len(path) + 1))
        elif part == "?":
            places = {at + 1 for at in places if at < len(path)}
        else:
            places = {at + len(part) for at in places if path.startswith(part, at)}
        if not places:
            return False
    return any(at == len(path) or path[at] == "/" for at in places)


def _unique(pairs):
    found = dict(pairs)
    if len(found) != len(pairs):
        raise ValueError("the manifest has the same key twice in one object")
    return found


def parse(text):
    """Return the checked entries, by name and in manifest order."""
    try:
        data = json.loads(text, object_pairs_hook=_unique)
    except (json.JSONDecodeError, RecursionError):
        raise ValueError("the manifest is not valid JSON") from None
    if not isinstance(data, dict) or set(data) != {"tests"} or not isinstance(data["tests"], list) or not data["tests"]:
        raise ValueError('the manifest must be {"tests": [...]} with at least one test')
    tests = {}
    for index, raw in enumerate(data["tests"]):
        if (not isinstance(raw, dict) or not {"name", "command", "paths"} <= set(raw)
                or not set(raw) <= {"name", "command", "paths", "after", "required"}):
            raise ValueError(f"test {index}: needs name, command and paths; may have after and required")
        name, command, paths = raw["name"], raw["command"], raw["paths"]
        after, required = raw.get("after", []), raw.get("required", True)
        if not isinstance(name, str) or not NAME.fullmatch(name) or _SECRET.search(name):
            raise ValueError(f"test {index}: unsafe name")
        if name in tests:
            raise ValueError(f"{name}: this name is there twice")
        if not isinstance(command, str) or not command.strip() or command.startswith("-") or "\0" in command:
            raise ValueError(f"{name}: command must be one shell command that does not begin with a dash")
        try:
            size = len(command.encode())
        except UnicodeEncodeError:
            raise ValueError(f"{name}: command is not valid text") from None
        if size > 65000:
            raise ValueError(f"{name}: command is too long")
        # The dispatcher pushes the command to GitHub. The message must not repeat it.
        if _SECRET.search(command):
            raise ValueError(f"{name}: command seems to hold a secret")
        if not isinstance(paths, list) or not paths:
            raise ValueError(f"{name}: paths must be a list that is not empty")
        paths = [_path(p[:-1] if isinstance(p, str) and p.endswith("/") else p, f"{name}: a path") for p in paths]
        if not isinstance(after, list) or not all(isinstance(dep, str) for dep in after):
            raise ValueError(f"{name}: after must be a list of names")
        if not isinstance(required, bool):
            raise ValueError(f"{name}: required must be true or false")
        tests[name] = {"name": name, "command": command, "paths": paths, "after": after, "required": required}
    for test in tests.values():
        for dep in test["after"]:
            if dep not in tests:
                raise ValueError(f"{test['name']}: after names an unknown test: {dep!r}")
    try:
        TopologicalSorter({name: test["after"] for name, test in tests.items()}).prepare()
    except CycleError as error:
        raise ValueError("tests wait for each other: " + " > ".join(error.args[1])) from None
    return tests


def exchangeable(*folders):
    """True when somebody else can put another file or folder in the place of one in these folders."""
    for folder in folders:
        info = os.stat(folder)
        # In a sticky folder only the owner of an entry, of the folder or root can rename or remove it.
        if info.st_uid not in (0, os.geteuid()) or info.st_mode & 0o022 and not info.st_mode & stat.S_ISVTX:
            return True
    return False


def load(name):
    """Read a manifest that is not content of a git working tree, also not through a link."""
    path = Path(name).absolute()
    resolved = path.resolve(strict=True)
    if any(os.path.lexists(folder / ".git") for folder in (*path.parents, *resolved.parents)):
        raise ValueError("refusing a manifest inside a git working tree: keep it outside, as a file of your own")
    if resolved != path:
        raise ValueError("use the direct, canonical path to your manifest")
    if exchangeable(*path.parents):
        raise ValueError("others can exchange a folder above the manifest: chmod go-w, or keep it in another place")
    # Judged on the open file, so it cannot be exchanged in between; NONBLOCK: a pipe must not hang the check.
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode):
            raise ValueError("the manifest must be a regular file")
        if info.st_nlink != 1:
            raise ValueError("use a manifest without hard links")
        if info.st_uid != os.geteuid():
            raise ValueError("the manifest must be a file of yours")
        if info.st_mode & 0o022:
            raise ValueError("others can write to the manifest: chmod go-w")
        with open(fd, "rb", closefd=False) as file:
            data = file.read(MAX_BYTES + 1)
    finally:
        os.close(fd)
    if len(data) > MAX_BYTES:
        raise ValueError("the manifest is too big")
    return parse(data.decode("utf-8"))


def select(tests, changed=None):
    """Return ({name: reason} in manifest order, changed paths that no entry covers). None means final."""
    uncovered = []
    if changed is None:
        reasons = {name: "required" for name, test in tests.items() if test["required"]}
    else:
        reasons = {}
        for path in changed:
            _path(path, "a changed path")
            hits = [name for name, test in tests.items() if any(_matches(p, path) for p in test["paths"])]
            for name in hits:
                reasons.setdefault(name, "changed: " + path)
            if not hits:
                uncovered.append(path)
    waiting = list(reasons)
    while waiting:
        name = waiting.pop()
        for dep in tests[name]["after"]:
            if dep not in reasons:
                reasons[dep] = "needed by " + name
                waiting.append(dep)
    return {name: reasons[name] for name in tests if name in reasons}, uncovered


def argv(root, command):
    return [WORKER, "test", "-d", root, command]


def environment():
    """The caller's, without variables that point git at another repository."""
    told = subprocess.run(["git", "rev-parse", "--local-env-vars"], stdin=subprocess.DEVNULL, capture_output=True, text=True)
    if told.returncode:
        raise ValueError("git did not say which variables name a repository")
    drop = {name for name in told.stdout.split() if not name.startswith("GIT_CONFIG")}
    return {key: value for key, value in os.environ.items() if key not in drop}


def head_of(root):
    """Return the commit that is checked out in root."""
    try:
        done = subprocess.run(["git", "-C", root, "rev-parse", "--verify", "HEAD^{commit}"], env=environment(),
                              stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=30)
    except subprocess.TimeoutExpired:
        raise ValueError("git did not say which commit ROOT is at") from None
    if done.returncode:
        raise ValueError("ROOT has no commit that is checked out")
    return done.stdout.strip()


def judge(code, notes, head=None):
    """Return (status, commit). Only the dispatcher's own line, for head if given, proves that the command ran."""
    ran = RAN.findall(notes)
    if len(ran) == 1 and int(ran[0][1]) == code and (head is None or head.startswith(ran[0][0])):
        return ("failed" if code else "passed"), ran[0][0]
    if not ran and code == 75:
        return "no-place", None
    if not ran and code == 96:
        return "no-result", None
    return "unknown", None


def proof(log):
    """The dispatcher's own lines in its log, two at most: a second one is enough to know that they prove nothing.
    Read in small parts, because nothing limits the length of the log or of a line in it."""
    found, begins = [], True
    with open(log, errors="replace") as file:
        while len(found) < 2 and (part := file.readline(4096)):
            if begins and RAN.match(part):
                found.append(part)
            begins = part.endswith("\n")
    return "\n".join(found)  # a long line was cut before its end


def run(tests, chosen, root, jobs, logs, stopped=lambda: False, poll=.2, head=None, env=None):
    """Run the chosen tests in the cloud, with env for the dispatcher, and return {name: result}.

    One thread starts and collects everything, so a stop request cannot fall between a start and its record.
    A failed test blocks what waits for it. Without a trustworthy answer nothing new is started at all.
    """
    waiting, running = list(chosen), {}
    results, halted = {}, None
    try:
        while (waiting or running) and not stopped():
            for name in list(waiting):
                if stopped():
                    break
                bad = [dep for dep in tests[name]["after"] if dep in results and results[dep]["status"] != "passed"]
                if bad:
                    results[name] = {"status": "blocked", "by": bad}
                elif halted:
                    results[name] = {"status": "not-started", "by": [halted]}
                elif len(running) < jobs and all(dep in results for dep in tests[name]["after"]):
                    try:
                        with open(logs / (name + ".out"), "xb") as out, open(logs / (name + ".err"), "xb") as err:
                            running[name] = subprocess.Popen(argv(root, tests[name]["command"]), env=env,
                                                             stdin=subprocess.DEVNULL, stdout=out, stderr=err)
                        print(f"[matrix] {name} started", file=sys.stderr)
                    except OSError as error:
                        results[name] = {"status": "unknown", "why": error.strerror}
                        halted = halted or name
                else:
                    continue
                waiting.remove(name)
            for name, process in list(running.items()):
                if stopped():
                    break
                code = process.poll()
                if code is None:
                    continue
                del running[name]
                try:
                    out, err = logs / (name + ".out"), logs / (name + ".err")
                    if not all(stat.S_ISREG(os.lstat(log).st_mode) for log in (out, err)):
                        raise OSError("a log is not a file")
                    status, commit = judge(code, proof(err), head)
                except OSError:
                    status, commit = "unknown", None
                results[name] = {"status": status, "exit": code, "commit": commit}
                print(f"[matrix] {name} {status} (exit {code})", file=sys.stderr)
                if status not in ("passed", "failed"):
                    halted = halted or name
            if running:
                time.sleep(poll)
    finally:
        # TERM lets the dispatcher withdraw its own cloud test; KILL would leave it there.
        for process in running.values():
            process.terminate()
        end = time.monotonic() + 30
        for name, process in running.items():
            try:
                process.wait(max(0, end - time.monotonic()))
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()
            results[name] = {"status": "interrupted"}
    for name in waiting:
        results.setdefault(name, {"status": "not-started"})
    return {name: results[name] for name in chosen}


def verdict(results):
    """Return the exit code: 0 only when everything passed, and on the same commit."""
    seen = {result["status"] for result in results.values()}
    if "interrupted" in seen:
        return 130
    if "failed" in seen:
        return 1
    if seen & {"no-result", "unknown"}:
        return 96
    if "no-place" in seen:
        return 75
    if seen != {"passed"} or len({result["commit"] for result in results.values()}) != 1:
        return 96
    return 0


def _jobs(value):
    if not re.fullmatch(r"[0-9]{1,2}", value) or not 1 <= int(value) <= MAX_JOBS:
        raise argparse.ArgumentTypeError(f"must be 1 to {MAX_JOBS}")
    return int(value)


def main(args=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter,
                                     allow_abbrev=False)
    parser.add_argument("manifest", nargs="?", help="your JSON manifest, outside every git working tree")
    which = parser.add_mutually_exclusive_group(required=True)
    which.add_argument("--changed", action="store_true",
                       help="PATH...: entries for these paths, relative to ROOT; every later argument is a path")
    which.add_argument("--changed0", action="store_true", help="the same, paths from stdin, each ended by NUL (git diff -z)")
    which.add_argument("--final", action="store_true", help="every required entry")
    which.add_argument("--example", action="store_true", help="print an example manifest")
    parser.add_argument("-d", "--root", default=".", metavar="ROOT", help="repository to test (default: this folder)")
    parser.add_argument("-j", "--jobs", type=_jobs, default=4, help=f"tests at the same time, 1 to {MAX_JOBS} (default: 4)")
    parser.add_argument("--run", action="store_true", help="really run them in the cloud; without it only the plan is printed")
    # argparse would take a file that is called --run for the option, so it never sees what follows --changed.
    args, paths = list(sys.argv[1:] if args is None else args), []
    for index, arg in enumerate(args):
        if arg == "--changed" or arg.startswith("--changed="):
            paths = ([arg.partition("=")[2]] if "=" in arg else []) + args[index + 1:]
            args[index:] = ["--changed"]
            break
    options = parser.parse_args(args)
    if options.changed and not paths:
        parser.error("--changed needs at least one path")
    if options.example:
        if options.manifest or options.run:
            parser.error("--example takes no manifest and no --run")
        print(json.dumps(EXAMPLE, indent=2))
        return 0
    if not options.manifest:
        parser.error("a manifest is needed")
    try:
        tests = load(options.manifest)
        root = str(Path(options.root).resolve(strict=True))
        if not os.path.isdir(root):
            raise ValueError("ROOT is not a folder")
        changed = paths if options.changed else None
        if options.changed0:
            data = sys.stdin.buffer.read()
            if data and not data.endswith(b"\0"):
                raise ValueError("--changed0 needs paths that end with NUL: git diff -z --name-only")
            changed = [os.fsdecode(path) for path in data.split(b"\0")[:-1]]
        chosen, uncovered = select(tests, changed)
        head = head_of(root) if options.run and chosen else None
        # fcc-cloud starts nothing when ROOT is at another commit by then.
        env = {**environment(), "FCC_CLOUD_APPROVED_SHA": head} if head else None
    except (OSError, ValueError) as error:
        print(f"fcc_turbo_matrix: {error}", file=sys.stderr)
        return 2
    report = {"mode": "run" if options.run else "plan", "root": root, "jobs": options.jobs, "uncovered": uncovered,
              "tests": [{"name": name, "reason": reason, "after": tests[name]["after"],
                         "argv": argv(root, tests[name]["command"])} for name, reason in chosen.items()]}
    code = 0
    if options.run:
        if not chosen:
            print("fcc_turbo_matrix: no test was selected, so nothing is proven", file=sys.stderr)
            return 2
        stop = []
        for number in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
            signal.signal(number, lambda got, frame: stop.append(got))
        logs = Path(tempfile.mkdtemp(prefix="fcc-turbo-matrix-"))
        results = run(tests, chosen, root, options.jobs, logs, lambda: bool(stop), head=head, env=env)
        code = 130 if stop else verdict(results)
        if code == 0:
            try:
                moved = head_of(root) != head
            except (OSError, ValueError):
                moved = True
            if moved:
                print("fcc_turbo_matrix: HEAD of ROOT has moved during the run, so nothing is proven", file=sys.stderr)
                code = 96
        for test in report["tests"]:
            test.update(results[test["name"]])
        report.update(head=head, logs=str(logs), exit=code)
    print(json.dumps(report, indent=2))
    return code


if __name__ == "__main__":
    sys.exit(main())
