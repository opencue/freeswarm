#!/usr/bin/env python3
"""Read-only storage report over the git worktrees of one repository.

It never deletes, archives, prunes or writes anything, in git or on disk. A cleanup
candidate is a suggestion of a dry run: every doubt protects the worktree.
No content filter is run: where a tracked file uses a configured one (Git LFS too) or
there are submodules, `git status` is not asked and the worktree stays protected.
Merge evidence is only as fresh as the last fetch; nothing is fetched here.
"""
import argparse
import json
import os
import shlex
import stat
import subprocess
import sys
import time

GIT_TIMEOUT = 30
OPERATIONS = ("index.lock", "HEAD.lock", "MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD",
              "BISECT_LOG", "rebase-merge", "rebase-apply", "sequencer")
RESTORE_PREREQUISITES = [
    "Run this report again right before any removal: it is a snapshot, and work may start at any time.",
    "The repository (its common git directory) still exists and the old path is free.",
    "The recorded commit is still reachable: keep the local branch, or the base ref that contains it.",
    "Not restorable from git: the worktree's index, its reflog, its own config and any file "
    "created after the scan.",
]


class StorageError(Exception):
    pass


def git(cwd, *args, check=True):
    """Run one read-only git command; (exit code, stdout bytes)."""
    env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
    # No optional locks: `git status` must not rewrite the index.
    env.update(GIT_OPTIONAL_LOCKS="0", GIT_NO_REPLACE_OBJECTS="1", GIT_GRAFT_FILE=os.devnull,
               GIT_NO_LAZY_FETCH="1", GIT_TERMINAL_PROMPT="0")
    command = ["git", "-c", "core.fsmonitor=false", "-c", "core.untrackedCache=false",
               "-C", cwd, *args]
    try:
        done = subprocess.run(command, env=env, capture_output=True, timeout=GIT_TIMEOUT)
    except (OSError, subprocess.TimeoutExpired) as error:
        raise StorageError(f"git {args[0]}: {error}") from error
    if check and done.returncode:
        message = done.stderr.decode("utf-8", "replace").strip()
        raise StorageError(f"git {args[0]}: {message or done.returncode}")
    return done.returncode, done.stdout


def line(cwd, *args):
    return os.fsdecode(git(cwd, *args)[1]).rstrip("\n")


def parse_worktrees(raw):
    """Records of `git worktree list --porcelain -z`."""
    records, current = [], {}
    for field in raw.split(b"\0"):
        if not field:
            if current:
                records.append(current)
            current = {}
            continue
        key, _, value = os.fsdecode(field).partition(" ")
        current[key] = value
    if current:
        records.append(current)
    return records


def within(path, root):
    return path == root or path.startswith(root.rstrip(os.sep) + os.sep)


def process_paths(proc="/proc"):
    """(paths processes use, pids of this user that could not be inspected, scan worked)."""
    used, unreadable = [], []
    try:
        pids = [name for name in os.listdir(proc) if name.isdigit()]
    except OSError:
        return used, unreadable, False
    user = os.getuid()
    for pid in pids:
        if int(pid) == os.getpid():
            continue
        base = os.path.join(proc, pid)
        try:
            used.append(os.readlink(os.path.join(base, "cwd")))
            for name in os.listdir(os.path.join(base, "fd")):
                try:
                    used.append(os.readlink(os.path.join(base, "fd", name)))
                except FileNotFoundError:
                    pass
        except (FileNotFoundError, ProcessLookupError):
            continue  # ended, or a zombie
        except OSError:
            # The owner of /proc/PID says root for a non-dumpable process; status does not.
            try:
                with open(os.path.join(base, "status"), "rb") as status:
                    uids = [row.split()[1] for row in status if row.startswith(b"Uid:")]
                if user == 0 or int(uids[0]) == user:
                    unreadable.append(int(pid))
            except FileNotFoundError:
                pass
            except (OSError, IndexError, ValueError):
                unreadable.append(int(pid))
    return used, sorted(unreadable), bool(pids)


def recently_used(path, gitdir, idle_hours):
    newest = 0.0
    for name in (path, *(os.path.join(gitdir, n) for n in ("HEAD", "index", "logs/HEAD"))):
        try:
            newest = max(newest, os.lstat(name).st_mtime)
        except FileNotFoundError:
            pass
    return time.time() - newest < idle_hours * 3600


def sample_size(path, max_entries, deadline):
    """Allocated bytes of at most max_entries files and folders, without following links."""
    total, entries, complete, seen, stack = 0, 0, True, set(), [path]
    nothing = {"sampled_bytes": 0, "entries": 0, "complete": False}
    try:
        device = os.lstat(path).st_dev
    except OSError:
        return nothing
    if os.path.realpath(path) != os.path.abspath(path):
        return nothing  # a link stands where the worktree was: its target is not this worktree
    while stack:
        try:
            with os.scandir(stack.pop()) as scan:
                for entry in scan:
                    if entries >= max_entries or time.monotonic() >= deadline:
                        return {"sampled_bytes": total, "entries": entries, "complete": False}
                    entries += 1
                    info = entry.stat(follow_symlinks=False)
                    if info.st_dev != device:
                        complete = False
                        continue
                    if entry.is_dir(follow_symlinks=False):
                        stack.append(entry.path)
                    elif info.st_nlink > 1:
                        if info.st_ino in seen:
                            continue
                        seen.add(info.st_ino)
                    total += info.st_blocks * 512
        except OSError:
            complete = False
    return {"sampled_bytes": total, "entries": entries, "complete": complete}


def uses_filter(path):
    """Does a tracked file go through a configured clean or process filter?"""
    code, out = git(path, "config", "-z", "--name-only", "--get-regexp",
                    r"^filter\..*\.(clean|process)$", check=False)
    if code not in (0, 1):
        raise StorageError(f"git config: {code}")
    names = {os.fsdecode(key)[len("filter."):].rpartition(".")[0] for key in out.split(b"\0") if key}
    # A name git cannot match as an attribute value makes ls-files fail, which protects.
    return bool(names) and bool(git(path, "ls-files", "-z", "--",
                                    *(f":(attr:filter={name})" for name in sorted(names)))[1])


def resolve_base(repo, base):
    """A remote-tracking ref only: a local branch proves nothing about what was merged."""
    code, out = git(repo, "rev-parse", "--verify", "--quiet", "--symbolic-full-name",
                    "--end-of-options", base, check=False)
    name = os.fsdecode(out).strip()
    if code or not name.startswith("refs/remotes/"):
        raise StorageError(f"base must name a remote-tracking ref (refs/remotes/...): {base}")
    return {"ref": name, "sha": line(repo, "rev-parse", "--verify", name + "^{commit}")}


def inspect(record, item, common, base, used, idle_hours):
    """Add to item what protects this worktree, and the merge evidence if there is any."""
    reasons, path = item["protected_reasons"], item["path"]
    if not os.path.isdir(path):
        reasons.append("missing-path")
        return
    real = os.path.realpath(path)
    if any(within(os.path.realpath(p), real) for p in used if p.startswith(os.sep)):
        reasons.append("active-process")
    gitdir = line(path, "rev-parse", "--absolute-git-dir")
    found = line(path, "rev-parse", "--git-common-dir")
    top = line(path, "rev-parse", "--show-toplevel")
    if (real != os.path.abspath(path)
            or os.path.realpath(os.path.join(path, found)) != common
            or os.path.realpath(top) != real
            or line(path, "rev-parse", "--verify", "HEAD") != record.get("HEAD")):
        reasons.append("identity-mismatch")
        return
    if any(os.path.lexists(os.path.join(gitdir, name)) for name in OPERATIONS):
        reasons.append("operation-in-progress")
    # Before `git status`, so that nothing of this scan counts as use.
    if recently_used(path, gitdir, idle_hours):
        reasons.append("recently-used")

    staged = git(path, "ls-files", "-s", "-z")[1].split(b"\0")
    submodules = any(s.startswith(b"160000 ") for s in staged)
    if submodules:
        reasons.append("submodules")
    # `git status` runs configured clean filters, also those of a submodule: then it is not asked.
    filtered = uses_filter(path)
    if filtered:
        reasons.append("content-filters")
    elif not submodules:
        changes = git(path, "status", "--porcelain=v1", "-z", "--untracked-files=all",
                      "--ignored=traditional")[1].split(b"\0")
        if any(c and not c.startswith(b"!! ") for c in changes):
            reasons.append("dirty")
        if any(c.startswith(b"!! ") for c in changes):
            reasons.append("ignored-files")  # removal would lose them for good
    # assume-unchanged (lower case) and skip-worktree (S) hide changes from status.
    flags = git(path, "ls-files", "-v", "-z")[1].split(b"\0")
    if any(f and (f[:1].islower() or f[:1] == b"S") for f in flags):
        reasons.append("hidden-index-flags")

    head = record["HEAD"]
    if not git(path, "for-each-ref", "--count=1", "--contains", head, "refs/remotes")[1].strip():
        reasons.append("unpublished")
    if base:
        code = git(path, "merge-base", "--is-ancestor", head, base["sha"], check=False)[0]
        if code == 0:
            item["merged_evidence"] = {"method": "git merge-base --is-ancestor", "head": head,
                                       "base_ref": base["ref"], "base_sha": base["sha"]}
        elif code != 1:
            reasons.append("merge-check-failed")


def inventory(repo, base=None, sizes=False, idle_hours=24.0, max_entries=20000,
              max_seconds=10.0, proc="/proc"):
    repo = os.path.abspath(repo)
    common = os.path.realpath(os.path.join(repo, line(repo, "rev-parse", "--git-common-dir")))
    records = parse_worktrees(git(repo, "worktree", "list", "--porcelain", "-z")[1])
    evidence_base = resolve_base(repo, base) if base else None
    used, unreadable, scanned = process_paths(proc)
    try:
        used.append(os.getcwd())  # the scan leaves out this process, not where it reports from
    except FileNotFoundError:
        pass  # a removed folder is no worktree
    paths = [os.path.realpath(r.get("worktree", "")) for r in records]
    deadline = time.monotonic() + max_seconds
    worktrees, candidates = [], []

    for index, record in enumerate(records):
        path, ref = record.get("worktree", ""), record.get("branch")
        cloud = (ref or "").startswith("refs/heads/fcc-cloud/")
        item = {"path": path, "kind": "fcc-cloud" if cloud else "other", "branch": ref,
                "head": record.get("HEAD"), "protected_reasons": [], "merged_evidence": None}
        reasons = item["protected_reasons"]
        if index == 0:
            reasons.append("main-worktree")  # git always lists it first
        for key in ("bare", "detached", "locked", "prunable"):
            if key in record:
                reasons.append(key)
        if not ref and "detached" not in record and "bare" not in record:
            reasons.append("unknown-branch")
        if any(i != index and within(other, paths[index]) for i, other in enumerate(paths)):
            reasons.append("contains-worktree")
        if not scanned or unreadable:
            reasons.append("activity-unknown")
        if "bare" not in record:
            try:
                inspect(record, item, common, evidence_base, used, idle_hours)
            except (StorageError, OSError) as error:
                reasons.append("inspection-failed")
                item["error"] = str(error)
        if not item["merged_evidence"]:
            reasons.append("no-merged-evidence")
        item["protected"] = bool(reasons)
        if sizes:
            item["size"] = sample_size(path, max_entries, deadline)
        worktrees.append(item)
        if not reasons:
            branch = ref[len("refs/heads/"):]
            candidates.append({
                "path": path, "kind": item["kind"], "branch": ref, "head": item["head"],
                "merged_evidence": item["merged_evidence"],
                "restore": {"command": shlex.join(["git", "-C", common, "worktree", "add", "--",
                                                   path, branch]),
                            "requires_branch": ref, "requires_commit": item["head"]},
            })

    return {"dry_run": True, "repository": common, "base": evidence_base,
            "activity_scan": {"available": scanned, "unreadable_processes": unreadable,
                              "scope": "cwd and open files of local processes this user may see"},
            "worktrees": worktrees, "cleanup_candidates": candidates,
            "restore_prerequisites": RESTORE_PREREQUISITES}


def positive(kind):
    def parse(text):
        value = kind(text)
        if not 0 < value < float("inf"):
            raise argparse.ArgumentTypeError(f"must be a positive number: {text}")
        return value
    return parse


def main(argv=None):
    parser = argparse.ArgumentParser(
        prog="fcc_storage2.py",
        description="Report the git worktrees of a repository as JSON. Dry run only: "
                    "nothing is deleted, archived, pruned or changed.")
    parser.add_argument("--repo", required=True, help="repository or one of its worktrees")
    parser.add_argument("--base", help="remote-tracking ref that proves a merge, e.g. "
                        "origin/main; without it there are no cleanup candidates")
    parser.add_argument("--idle-hours", type=positive(float), default=24.0,
                        help="protect worktrees used more recently (default 24)")
    parser.add_argument("--sizes", action="store_true", help="add sampled sizes")
    parser.add_argument("--max-entries", type=positive(int), default=20000,
                        help="with --sizes: files and folders counted per worktree (default 20000)")
    parser.add_argument("--max-seconds", type=positive(float), default=10.0,
                        help="with --sizes: time for all sizes together (default 10)")
    args = parser.parse_args(argv)
    try:
        report = inventory(args.repo, args.base, args.sizes, args.idle_hours,
                           args.max_entries, args.max_seconds)
    except (StorageError, OSError) as error:
        print(json.dumps({"error": str(error)}))
        return 2
    print(json.dumps(report, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
