#!/usr/bin/env python3
"""Find this session's open swarm drafts and plan a safe continuation. Read only."""
import argparse
import fcntl
import json
from pathlib import Path
import os
import re
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
import fcc_board as board
import fcc_living as living
import fcc_mission as mission

NAME = r"[a-zA-Z0-9][a-zA-Z0-9_.-]{0,47}"
SHA = r"[a-f0-9]{40}(?:[a-f0-9]{24})?"
IDENTITY = ("origin", "repo", "base", "checkout")
OPEN = ("paused", "ready", "publishing", "recovery", "running")
MAX_STATE = 4 << 20
ERRORS = (ValueError, KeyError, TypeError, AttributeError, OSError, subprocess.CalledProcessError)


def explain(error):
    if isinstance(error, subprocess.CalledProcessError):
        # The command line can hold local paths; its own stderr has the detail.
        return f"{error.cmd[0]} failed with exit {error.returncode}"
    if isinstance(error, (KeyError, TypeError, AttributeError)):
        return "malformed mission receipt"
    return str(error)


def identity(args):
    """What this checkout is, compared with what the caller says it is."""
    if not mission.SESSION or args.owner != mission.SESSION:
        raise ValueError("--owner is not the current session")
    if mission.leader_base() != args.base:
        raise ValueError("--base is not the base of this checkout")
    return dict(session=args.owner, base=args.base, origin=mission.origin_key(),
                repo=mission.git("rev-parse", "--path-format=absolute", "--git-common-dir"),
                checkout=mission.git("rev-parse", "--show-toplevel"))


def load(root):
    states, unreadable = {}, []
    for folder in board.latest(root, sys.maxsize):
        try:
            state = json.loads(board.read(folder/"state.json", MAX_STATE))
        except ValueError:
            state = None
        # One that may still go on must say where: without that it cannot be told apart from a rival.
        if isinstance(state, dict) and re.fullmatch(NAME, folder.name) and isinstance(state.get("status"), str) and (
                state["status"] not in OPEN or all(isinstance(state.get(key), str) for key in IDENTITY)):
            states[folder.name] = state
        else:
            unreadable.append(folder.name)
    return states, sorted(unreadable)


def in_repo(url, repo):
    found = re.fullmatch(r"https://([\w.-]+)/([\w.-]+/[\w.-]+)/pull/[0-9]+", url)
    return bool(found) and repo in ((found[1]+"/"+found[2],)
                                    + ((found[2],) if found[1] == "github.com" else ()))


def leaves(states, current, repo, head=None):
    """Latest receipt per draft, and how many drafts here belong to other sessions."""
    mine, foreign = {}, 0
    for name, state in states.items():
        if (state.get("status") != "published" or any(state.get(k) != current[k] for k in IDENTITY)
                or not in_repo(str(state.get("pr")), repo) or head not in (None, state.get("branch"))):
            continue
        if state.get("session") == current["session"]:
            mine[name] = state
        else:
            foreign += 1
    # A mission ID can be reused, so a successor counts only on the same draft.
    old = {s["previous"] for s in mine.values() if s.get("previous") in mine
           and all(s.get(k) == mine[s["previous"]].get(k) for k in ("pr", "branch"))}
    return {name: state for name, state in mine.items() if name not in old}, foreign


def busy(folder):
    try:
        with (folder/"lock").open("rb") as lock:
            fcntl.flock(lock, fcntl.LOCK_SH | fcntl.LOCK_NB)
    except BlockingIOError:
        return True
    except FileNotFoundError:
        pass
    return False


def rivals(states, root, chain, current):
    """Unfinished missions that would move the same draft."""
    found = []
    for name, state in states.items():
        # Not the checkout: another worktree of the repository can move the draft as well.
        if (any(state.get(k) != current[k] for k in IDENTITY if k != "checkout")
                or not {state.get("follow"), state.get("onto")} & set(chain)):
            continue
        status = state.get("status")
        # A dead "running" or a "blocked" mission can neither resume nor publish.
        if status in OPEN and (status != "running" or busy(root/name)):
            found.append(name)
    return sorted(found)


def mapping(states, name):
    """Bind each worker to its commit; anything else on the draft is refused.

    Gather writes one single-parent commit per worker in job order, so walking
    back from the tip has to meet exactly these workers and end at the base.
    """
    rows, chain = [], []
    sha = states[name]["tip"]
    while True:
        state = states[name]
        if name in chain or state["tip"] != sha:
            raise ValueError("broken follow-up history: "+name)
        chain.append(name)
        for job, item in reversed(state["jobs"].items()):
            token = item["id"]
            if not re.fullmatch(mission.ID, token) or not re.fullmatch(SHA, sha):
                raise ValueError("malformed mission receipt")
            header, _, body = mission.git("--no-replace-objects", "cat-file", "commit", sha).partition("\n\n")
            parents = [line[7:] for line in header.splitlines() if line.startswith("parent ")]
            if len(parents) != 1 or body != f"{job}\n\nJob: {token}":
                raise ValueError(f"commit {sha} does not belong to worker {token}")
            rows.append(dict(mission=name, job=job, role=item.get("role"), worker=token,
                             attempts=item.get("attempts", []), commit=sha, parent=parents[0]))
            sha = parents[0]
        previous = state.get("previous")
        if not previous:
            if sha != state["inherited"]:
                raise ValueError("draft holds commits without a worker")
            return rows[::-1], chain, sha
        if previous not in states or any(states[previous].get(k) != state[k] for k in
                                         ("status", "session", "pr", "branch", "inherited", *IDENTITY)):
            raise ValueError("missing receipt of earlier mission: "+str(previous))
        name = previous


def configured(key):
    return subprocess.run(["git", "config", "--get", key], stdout=subprocess.DEVNULL).returncode == 0


def discover(args, root):
    current = identity(args)
    states, unreadable = load(root)
    found, foreign = leaves(states, current, args.repo, args.head)
    candidates, rejected = [], []
    for name, state in found.items():
        try:
            branch, tip, url = living.verify(state, current)
        except ERRORS as error:
            rejected.append(dict(mission=name, reason=explain(error)))
        else:
            candidates.append(dict(mission=name, pr=url, repo=args.repo, base=args.base, head=branch,
                                   expected=tip, owner=args.owner))
    return dict(candidates=candidates, rejected=rejected, other_owners=foreign, unreadable=unreadable)


def plan(args, root):
    if not re.fullmatch(SHA, args.expected):
        raise ValueError("--expected needs the full commit SHA")
    current = identity(args)
    states, unreadable = load(root)
    found, foreign = leaves(states, current, args.repo, args.head)
    if len(found) != 1:
        raise ValueError("draft belongs to another session" if foreign and not found else
                         f"{len(found)} receipts match this repository, base, head and owner; need exactly one")
    (name, state), = found.items()
    if state.get("tip") != args.expected:
        raise ValueError("--expected is not the published commit of this draft")
    workers, chain, inherited = mapping(states, name)
    leader = mission.git("rev-parse", "HEAD")
    if subprocess.run(["git", "merge-base", "--is-ancestor", leader, args.expected]).returncode:
        raise ValueError("checkout HEAD is not part of the draft; it could not be followed")
    others = rivals(states, root, chain, current)
    if others:
        raise ValueError("draft is already being continued by: "+", ".join(others))
    # One of them could be exactly such a mission.
    if unreadable:
        raise ValueError("cannot rule out another continuation; unreadable mission receipts: "+", ".join(unreadable))
    # Last, so that the live answer is as fresh as possible.
    branch, tip, url = living.verify(state, current, args.expected)
    start = ["codex-free-swarm", "mission"]
    return dict(
        draft=dict(pr=url, repo=args.repo, base=args.base, head=branch, expected=tip),
        owner=dict(session=args.owner, mission=name, checkout=current["checkout"]),
        history=chain[::-1], inherited=inherited, workers=workers, unreadable=unreadable,
        steps=[dict(purpose="check the new manifest", argv=[*start, "check", "MANIFEST"]),
               dict(purpose="continue on the verified commit; ownership and head are verified again",
                    argv=[*start, "start", "NEW_ID", "MANIFEST", "--follow", name]),
               dict(purpose="inspect the result", argv=[*start, "status", "NEW_ID"])],
        stop_if=["the draft head is no longer "+tip, "the draft is closed, ready for review or has another base",
                 "another session or mission continues this draft"],
        publication="Not part of this plan. The owner decides on it after reviewing the result.",
        final_gate=dict(
            tool="gx", required=True, status="not_run",
            land_check=configured("guardex.landCheck"), land_reviewer=configured("guardex.landReviewer"),
            requirements=["run on the final draft head after the last continuation; any new commit voids it",
                          "cover the complete difference from the base, not only the new commits",
                          "required repository checks pass on that same commit",
                          "independent gx review is complete and CLEAN; blocked, truncated or missing is not clean",
                          "only the owner lands it, through gx land; worker reports are no approval"]),
        forbidden=["push", "force-push", "approve", "mark ready", "merge"])


def main():
    parser = argparse.ArgumentParser(description=__doc__, epilog="Run in the leader checkout, in the owning session. "
                                     "Prints JSON. Exit 1: refused, with the reason in 'error'.")
    commands = parser.add_subparsers(dest="action", required=True)
    for action, text in (("discover", "list open drafts of this session, repository and base"),
                         ("plan", "verify one draft and print how to continue it")):
        sub = commands.add_parser(action, help=text, description=text)
        sub.add_argument("--repo", required=True, metavar="[HOST/]OWNER/NAME", help="host defaults to github.com")
        sub.add_argument("--base", required=True, metavar="BRANCH")
        sub.add_argument("--owner", required=True, metavar="SESSION", help="has to be the current session ID")
        sub.add_argument("--head", required=action == "plan", metavar="BRANCH")
        if action == "plan":
            sub.add_argument("--expected", required=True, metavar="SHA", help="full commit SHA of the draft head")
    args = parser.parse_args()
    try:
        for key in mission.git("rev-parse", "--local-env-vars").splitlines():
            os.environ.pop(key, None)
        report = dict(ok=True, action=args.action,
                      **(discover if args.action == "discover" else plan)(args, mission.ROOT/".missions"))
    except ERRORS as error:
        report = dict(ok=False, action=args.action, error=explain(error))
    print(json.dumps(report, indent=2))
    return 0 if report["ok"] else 1


if __name__ == "__main__":
    sys.exit(main())
