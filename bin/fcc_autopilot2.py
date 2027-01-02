#!/usr/bin/env python3
"""Compose a mission DAG with its gates from an approved goal. Plans only.

Nothing here approves, launches, tests, publishes or merges: no process, network
or worker record is touched. Every stage that may not run yet is listed as blocked.
"""
import argparse
from graphlib import TopologicalSorter
import hashlib
import json
import os
import re
import sys

BIN = os.path.dirname(os.path.abspath(__file__))
if BIN not in sys.path:  # python3 -I leaves the script directory out.
    sys.path.insert(0, BIN)
from fcc_conflicts import predict  # noqa: E402
from fcc_quality import _SECRET  # noqa: E402
from fcc_team import classify, direct  # noqa: E402
from fcc_waves import plan  # noqa: E402

MAX_INPUT = 1 << 20
UI_FILE = re.compile(r"\.(tsx|jsx|vue|svelte|astro|css|scss|sass|less|html?|svg)$", re.I)

HELP = """\
SPEC is a JSON object:
  goal         the goal, one text
  paths        every exact file the mission may write (no globs)
  roles        optional {name: {files, after?, task?}}; together they own exactly
               `paths`. Without it the paths are allocated by kind of file.
  constraints  optional {limit: 1-16 (4), rules: [text], tests: [remote command],
               ui: true when the change is visible though no path shows it}
  approval     optional {by, digest}: written by the person who approves, after
               reading the plan. The digest is the one printed for this very spec;
               any later change of the spec makes the approval void.

--capacity FILE  output of `mission capacity`: {slots, reason, quota}
--claims FILE    {changed: [path], busy: [path]}: files that differ from the base, and
                 files owned by running workers of this repository
A missing snapshot blocks its gate. An approval names a person; it does not prove
who wrote it. Exit code 0: a plan was composed, blocked or not. 2: invalid input.
"""


def _fields(value, label, required, optional=()):
    if not isinstance(value, dict):
        raise ValueError(f"{label} must be an object")
    if set(required) - set(value):
        raise ValueError(f"{label} needs: " + ", ".join(required))
    if set(value) - set(required) - set(optional):
        raise ValueError(f"unknown field in {label}")
    return value


def _texts(value, label):
    if not isinstance(value, list):
        raise ValueError(f"{label} must be a list")
    for text in value:
        if (not isinstance(text, str) or not text.strip() or len(text) > 1024
                or not text.isprintable() or _SECRET.search(text)):
            raise ValueError(f"{label} must hold short single-line texts without secrets")
    return value


def _jobs(spec, rules):
    paths = spec["paths"]
    if not isinstance(paths, list) or not all(isinstance(p, str) for p in paths):
        raise ValueError("paths must be a list of texts")
    # Also checks the goal and every path when the roles are given explicitly.
    jobs = direct(spec["goal"], paths)["jobs"]
    if "roles" in spec:
        if not isinstance(spec["roles"], dict) or not spec["roles"]:
            raise ValueError("roles must be a non-empty object")
        jobs = []
        for name, row in spec["roles"].items():
            _fields(row, "role", ("files",), ("after", "task"))
            jobs.append(dict(name=name, task=row.get("task", spec["goal"]), files=row["files"],
                             after=row.get("after", [])))
        plan(jobs, 1)
        if {p for job in jobs for p in job["files"]} != set(paths):
            raise ValueError("roles must own exactly the approved paths")
    if rules:
        for job in jobs:
            job["task"] += "\nConstraints:\n" + "\n".join("- " + rule for rule in rules)
    plan(jobs, 1)
    if predict(jobs, [], []):
        raise ValueError("paths collide when letter case is ignored")
    return jobs


def _capacity(snapshot):
    """Return (slots, why the gate is blocked)."""
    if snapshot is None:
        return 0, "no capacity snapshot"
    _fields(snapshot, "capacity", ("slots", "reason"), ("quota",))
    slots, reason = snapshot["slots"], snapshot["reason"]
    if type(slots) is not int or slots < 0:
        raise ValueError("capacity slots must be a non-negative integer")
    if not isinstance(reason, str) or not re.fullmatch(r"[a-z]{1,20}", reason):
        raise ValueError("invalid capacity reason")
    if bool(slots) != (reason == "ok"):
        raise ValueError("capacity slots and reason contradict")
    return slots, "" if slots else "no free slots: " + reason


def _claims(snapshot, jobs):
    """Return (conflicts, why the gate is blocked)."""
    if snapshot is None:
        return [], "no claims snapshot"
    _fields(snapshot, "claims", ("changed", "busy"))
    for key, paths in snapshot.items():
        if not isinstance(paths, list) or not all(isinstance(p, str) and p for p in paths):
            raise ValueError(f"claims {key} must be a list of paths")
        # Such a claim would silently match nothing.
        # "." alone claims the whole repository.
        if any(p.startswith("~") or any(c in p for c in "*?\\")
               or p != "." and any(part in ("", ".", "..") for part in p.split("/")) for p in paths):
            raise ValueError(f"claims {key} must be exact canonical paths relative to the repository")
    hits = [dict(job=job, file=file, reason=reason)
            for job, file, reason in predict(jobs, snapshot["changed"], snapshot["busy"])]
    return hits, "files are changed or claimed by another writer" if hits else ""


def _approval(approval, digest):
    if approval is None:
        return "waiting for a person to approve this digest"
    _fields(approval, "approval", ("by", "digest"))
    _texts([approval["by"]], "approval by")
    if not isinstance(approval["digest"], str) or not re.fullmatch(r"[0-9a-f]{64}", approval["digest"]):
        raise ValueError("approval digest must be a sha256")
    return "" if approval["digest"] == digest else "the spec changed since it was approved"


def compose(spec, capacity=None, claims=None):
    """Return the plan as a JSON-ready dict; ValueError on any invalid input."""
    _fields(spec, "spec", ("goal", "paths"), ("roles", "constraints", "approval"))
    limits = _fields(spec.get("constraints", {}), "constraints", (), ("limit", "rules", "tests", "ui"))
    rules, tests = (_texts(limits.get(key, []), key) for key in ("rules", "tests"))
    jobs = _jobs(spec, rules)
    limit = limits.get("limit", 4)
    plan(jobs, limit)
    ui_files = [p for p in spec["paths"]
                if classify(p) == "design" or UI_FILE.search(p) and classify(p) != "test"]
    ui = limits.get("ui", bool(ui_files))
    if not isinstance(ui, bool):
        raise ValueError("ui must be true or false")
    if ui_files and not ui:
        raise ValueError("ui cannot be false: the paths hold UI files")

    # Exactly what a person approves. Live snapshots stay out: they change by the minute.
    scope = dict(goal=spec["goal"], jobs=jobs, limit=limit, rules=rules, tests=tests, ui=ui)
    digest = hashlib.sha256(json.dumps(scope, sort_keys=True).encode()).hexdigest()

    slots, no_capacity = _capacity(capacity)
    conflicts, claimed = _claims(claims, jobs)
    waves = plan(jobs, min(limit, slots) if slots else limit)

    stages = []

    def stage(name, kind, after, requires, reason="", **extra):
        waiting = [s["id"] for s in stages if s["id"] in after and s["status"] != "passed"]
        if waiting and not reason:
            reason = "waiting for earlier stages"
        status = "blocked" if reason else "ready" if kind == "job" else "passed"
        stages.append(dict(id=name, kind=kind, status=status, after=after, requires=requires,
                           **({"reason": reason, "blocked_by": waiting} if reason else {}), **extra))

    stage("gate:approval", "gate", [], "a person approved exactly this digest",
          _approval(spec.get("approval"), digest))
    stage("gate:capacity", "gate", [], "a free worker slot, measured again at launch", no_capacity, slots=slots)
    stage("gate:claims", "gate", [], "no planned file is changed or owned by another writer, checked again at launch",
          claimed, conflicts=conflicts)
    before = [s["id"] for s in stages]
    for number, wave in enumerate(waves, 1):
        # Missions run wave by wave, so each job waits for the whole wave before it.
        done = {job["name"] for earlier in waves[:number-1] for job in earlier}
        current = ["job:" + job["name"] for job in wave]
        for job in wave:
            if not set(job["after"]) <= done:
                raise ValueError("dependency is not in an earlier wave")
            after = before + [name for dep in job["after"] if (name := "job:" + dep) not in before]
            stage("job:" + job["name"], "job", list(dict.fromkeys(after)), "an explicit launch by the coordinator",
                  wave=number, role=job["name"], files=job["files"])
        before = current

    # Their evidence can exist only after the jobs ran, so a plan never passes these.
    everything = ["job:" + job["name"] for job in jobs]
    stage("gate:remote-tests", "gate", everything, "the test commands pass remotely on the exact combined commit",
          "" if tests else "no remote test command is named", commands=tests)
    last = "gate:remote-tests"
    if ui:
        stage("gate:visual-proof", "gate", [last],
              "before and after pictures of the tested commit, 375 and 1440 wide, without overflow or broken images",
              files=ui_files)
        last = "gate:visual-proof"
    stage("gate:draft", "gate", [last], "one draft pull request for the whole mission, at the tested commit", drafts=1)
    stage("gate:gx-review", "gate", ["gate:draft"],
          "a complete GX BugHunter review without findings of the draft's exact head, by a reviewer that wrote "
          "none of it; a new commit voids it")
    stage("human:merge", "human", ["gate:gx-review"], "a person decides and merges")

    order = list(TopologicalSorter({s["id"]: s["after"] for s in stages}).static_order())
    if set(order) != {s["id"] for s in stages}:
        raise ValueError("stage depends on an unknown stage")
    return dict(version=1, status="ready" if any(s["status"] == "ready" for s in stages) else "blocked",
                digest=digest, goal=spec["goal"],
                constraints=dict(limit=limit, rules=rules, tests=tests, ui=ui),
                automatic=dict(approve=False, launch=False, merge=False),
                waves=[[job["name"] for job in wave] for wave in waves],
                stages=stages, order=order,
                blocked=[{k: s[k] for k in ("id", "reason", "blocked_by", "requires")}
                         for s in stages if s["status"] == "blocked"],
                manifest={"jobs": jobs})


def _unique(pairs):
    data = dict(pairs)
    if len(data) != len(pairs):
        raise ValueError("duplicate key in JSON")
    return data


def _load(path):
    if path == "-":
        raw = sys.stdin.buffer.read(MAX_INPUT + 1)
    else:
        with open(path, "rb") as file:
            raw = file.read(MAX_INPUT + 1)
    if len(raw) > MAX_INPUT:
        raise ValueError("input is too large")
    try:
        return json.loads(raw, object_pairs_hook=_unique)
    except RecursionError:
        raise ValueError("input is nested too deeply") from None


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, epilog=HELP,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("spec", help="mission spec as JSON, - for standard input")
    parser.add_argument("--capacity", metavar="FILE", help="capacity snapshot")
    parser.add_argument("--claims", metavar="FILE", help="claims snapshot")
    args = parser.parse_args(argv)
    if [args.spec, args.capacity, args.claims].count("-") > 1:
        parser.error("only one input can come from standard input")
    try:
        snapshots = [None if path is None else _load(path) for path in (args.capacity, args.claims)]
        # A file that says null is invalid, not a snapshot nobody took.
        if any(data is None and path for data, path in zip(snapshots, (args.capacity, args.claims))):
            raise ValueError("snapshot must be an object")
        print(json.dumps(compose(_load(args.spec), *snapshots), indent=2))
    except (OSError, ValueError) as error:
        print("autopilot: " + str(error), file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
