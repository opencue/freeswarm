#!/usr/bin/env python3
"""Isolated tests for bin/fcc_storage2.py: throwaway repositories, a faked /proc."""
import json
import os
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
SCRIPT = HERE.parent / "bin" / "fcc_storage2.py"
sys.dont_write_bytecode = True
sys.path.insert(0, str(SCRIPT.parent))
import fcc_storage2 as storage

ENV = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
ENV.update(GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1",
           GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@t", GIT_COMMITTER_NAME="t",
           GIT_COMMITTER_EMAIL="t@t")


def git(cwd, *args):
    return subprocess.run(["git", "-C", str(cwd), *args], env=ENV, check=True,
                          capture_output=True, text=True).stdout.strip()


def snapshot(root):
    return {str(p): (p.lstat().st_mtime_ns, p.lstat().st_size) for p in Path(root).rglob("*")}


class StorageTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.tmp = Path(temp.name).resolve()
        self.repo = self.tmp / "repo"
        self.repo.mkdir()
        git(self.repo, "init", "-q", "-b", "main")
        (self.repo / "a.txt").write_text("a\n")
        (self.repo / ".gitignore").write_text("*.log\n")
        git(self.repo, "add", ".")
        git(self.repo, "commit", "-qm", "one")
        git(self.repo, "update-ref", "refs/remotes/origin/main", "HEAD")
        self.proc = self.tmp / "proc"
        self.process("1", self.tmp)

    def process(self, pid, cwd):
        folder = self.proc / pid
        (folder / "fd").mkdir(parents=True)
        os.symlink(cwd, folder / "cwd")

    def add(self, name, branch=None):
        path = self.tmp / name
        git(self.repo, "worktree", "add", "-q", "-b", branch or name, str(path))
        self.age(path)
        return path

    def age(self, path):
        old = time.time() - 7 * 86400
        gitdir = Path(git(path, "rev-parse", "--absolute-git-dir"))
        for item in (path, gitdir / "HEAD", gitdir / "index", gitdir / "logs" / "HEAD"):
            os.utime(item, (old, old))

    def report(self, **options):
        options.setdefault("base", "origin/main")
        return storage.inventory(str(self.repo), proc=str(self.proc), **options)

    def reasons(self, path, **options):
        for item in self.report(**options)["worktrees"]:
            if item["path"] == str(path):
                return item["protected_reasons"]
        self.fail(f"not listed: {path}")

    def candidates(self, **options):
        return [c["path"] for c in self.report(**options)["cleanup_candidates"]]

    def test_merged_idle_worktree_is_a_candidate_with_restore_data(self):
        cloud = self.add("job one", "fcc-cloud/job-1")
        other = self.add("other")
        report = self.report()
        self.assertTrue(report["dry_run"])
        self.assertTrue(report["restore_prerequisites"])
        found = {c["path"]: c for c in report["cleanup_candidates"]}
        self.assertEqual(set(found), {str(cloud), str(other)})
        self.assertEqual(found[str(cloud)]["kind"], "fcc-cloud")
        self.assertEqual(found[str(other)]["kind"], "other")
        self.assertEqual(found[str(cloud)]["merged_evidence"]["base_ref"],
                         "refs/remotes/origin/main")
        # The restore command really brings the worktree back.
        git(self.repo, "worktree", "remove", str(cloud))
        subprocess.run(found[str(cloud)]["restore"]["command"], shell=True, env=ENV,
                       check=True, capture_output=True)
        self.assertTrue((cloud / "a.txt").is_file())
        self.assertIn("main-worktree", self.reasons(self.repo))

    def test_no_candidates_without_base_and_local_base_refused(self):
        self.add("w")
        self.assertEqual(self.candidates(base=None), [])
        for base in ("main", "nope", "--all"):
            with self.assertRaises(storage.StorageError):
                self.report(base=base)

    def test_protections(self):
        dirty = self.add("dirty")
        (dirty / "new.txt").write_text("x")
        ignored = self.add("ignored")
        (ignored / "x.log").write_text("x")
        hidden = self.add("hidden")
        git(hidden, "update-index", "--assume-unchanged", "a.txt")
        (hidden / "a.txt").write_text("changed\n")
        locked = self.add("locked")
        git(self.repo, "worktree", "lock", str(locked))
        ahead = self.add("ahead")
        git(ahead, "commit", "-qm", "two", "--allow-empty")
        published = self.add("published")
        git(published, "commit", "-qm", "three", "--allow-empty")
        git(published, "update-ref", "refs/remotes/origin/topic", "HEAD")
        detached = self.add("detached")
        git(detached, "checkout", "-q", "--detach")
        busy = self.add("busy")
        (busy / "sub").mkdir()
        self.process("2", busy / "sub")
        merging = self.add("merging")
        Path(git(merging, "rev-parse", "--absolute-git-dir"), "MERGE_HEAD").write_text("x\n")
        gone = self.add("gone")
        gone.rename(self.tmp / "moved")
        expected = {dirty: "dirty", ignored: "ignored-files", hidden: "hidden-index-flags",
                    locked: "locked", ahead: "unpublished", published: "no-merged-evidence",
                    detached: "detached", busy: "active-process",
                    merging: "operation-in-progress", gone: "missing-path"}
        for path, reason in expected.items():
            with self.subTest(path.name):
                self.assertIn(reason, self.reasons(path))
        self.assertNotIn("unpublished", self.reasons(published))
        self.assertEqual(self.candidates(), [])

    def test_recent_use_and_unknown_activity_protect(self):
        fresh = self.add("fresh")
        os.utime(fresh)
        self.assertIn("recently-used", self.reasons(fresh))
        self.age(fresh)
        self.assertEqual(self.candidates(), [str(fresh)])
        self.proc = self.tmp / "no-proc"
        self.assertIn("activity-unknown", self.reasons(fresh))

    def test_reporting_cwd_protects_although_own_pid_is_skipped(self):
        path = self.add("here")
        (path / "sub").mkdir()
        self.process(str(os.getpid()), path)
        self.addCleanup(os.chdir, os.getcwd())
        self.assertNotIn("active-process", self.reasons(path))
        os.chdir(path / "sub")
        self.assertIn("active-process", self.reasons(path))
        self.assertEqual(self.candidates(), [])

    def test_nested_worktree_protects_its_parent(self):
        outer = self.add("outer")
        git(self.repo, "worktree", "add", "-q", "-b", "inner", str(outer / "inner"))
        self.assertIn("contains-worktree", self.reasons(outer))

    def test_content_filter_is_never_run(self):
        (self.repo / ".gitattributes").write_text("*.txt filter=mark\n")
        git(self.repo, "add", ".gitattributes")
        git(self.repo, "commit", "-qm", "attributes")
        git(self.repo, "update-ref", "refs/remotes/origin/main", "HEAD")
        path = self.add("filtered")
        ran = self.tmp / "ran"
        git(self.repo, "config", "filter.mark.clean", f"touch '{ran}'; cat")
        os.utime(path / "a.txt", (1, 1))  # stale stat data: status would read the file again
        self.age(path)
        self.assertIn("content-filters", self.reasons(path))
        self.assertFalse(ran.exists())
        self.assertEqual(self.candidates(), [])
        # A configured filter that no tracked file uses changes nothing.
        (self.repo / ".git" / "info" / "attributes").write_text("*.txt -filter\n")
        self.assertEqual(self.candidates(), [str(path)])

    def test_link_in_place_of_a_worktree_is_not_followed(self):
        path = self.add("w")
        other = self.tmp / "unrelated"
        other.mkdir()
        (other / "big").write_text("x" * 10000)
        path.rename(self.tmp / "moved")
        path.symlink_to(other)
        item = self.report(sizes=True)["worktrees"][1]
        self.assertEqual(item["size"], {"sampled_bytes": 0, "entries": 0, "complete": False})
        path.unlink()
        path.symlink_to(self.tmp / "moved")
        self.assertIn("identity-mismatch", self.reasons(path))

    def test_sizes_only_on_request_and_bounded(self):
        path = self.add("w")
        self.assertNotIn("size", self.report()["worktrees"][1])
        full = self.report(sizes=True)["worktrees"][1]["size"]
        self.assertTrue(full["complete"])
        self.assertGreater(full["sampled_bytes"], 0)
        cut = self.report(sizes=True, max_entries=1)["worktrees"][1]["size"]
        self.assertEqual((cut["entries"], cut["complete"]), (1, False))
        self.assertFalse(storage.sample_size(str(path), 100, time.monotonic())["complete"])

    def test_nothing_is_changed(self):
        path = self.add("w")
        os.utime(path / "a.txt", (1, 1))  # stale stat data would make status rewrite the index
        self.age(path)
        before = snapshot(self.tmp)
        self.report(sizes=True)
        self.assertEqual(snapshot(self.tmp), before)

    def test_cli(self):
        def run(*args):
            return subprocess.run([sys.executable, "-I", str(SCRIPT), *args], env=ENV,
                                  capture_output=True, text=True)
        self.assertIn("--sizes", run("--help").stdout)
        done = run("--repo", str(self.repo), "--base", "origin/main")
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(json.loads(done.stdout)["cleanup_candidates"], [])
        bad = run("--repo", str(self.tmp / "missing"))
        self.assertEqual(bad.returncode, 2)
        self.assertIn("error", json.loads(bad.stdout))
        self.assertEqual(run().returncode, 2)
        self.assertEqual(run("--repo", ".", "--max-seconds", "nan").returncode, 2)


if __name__ == "__main__":
    unittest.main()
