#!/usr/bin/env python3
"""Real Git and the real CLI in a temporary home; only gh is a stand-in."""
import fcntl
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

TOOL = Path(__file__).resolve().parents[1]/"bin/fcc_drafts2.py"
PR = "https://github.com/o/r/pull/7"
HEAD = "swarm/first"
# Logs each call, so the tests can prove that nothing but a read happens.
GH = """#!/bin/sh
echo "$*" >> "$GH_LOG"
[ -f "$GH_REPLY" ] && cat "$GH_REPLY"
"""


class Drafts(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.top = Path(temp.name).resolve()
        self.tree, self.store = self.top/"tree", self.top/"workers"
        self.log, self.reply = self.top/"log", self.top/"reply"
        (self.top/"bin").mkdir()
        (self.top/"bin/gh").write_text(GH)
        (self.top/"bin/gh").chmod(0o755)
        self.env = {"PATH": f"{self.top/'bin'}:{os.environ['PATH']}", "HOME": str(self.top),
                    "FCC_WORKER_DIR": str(self.store), "FCC_SESSION_ID": "me", "GIT_CONFIG_NOSYSTEM": "1",
                    "GH_LOG": str(self.log), "GH_REPLY": str(self.reply),
                    **{f"GIT_{who}_{key}": "t@example.invalid" for who in ("AUTHOR", "COMMITTER")
                       for key in ("NAME", "EMAIL")}}
        self.git("init", "-q", "-b", "main", self.tree, cwd=self.top)
        self.git("commit", "-q", "--allow-empty", "-m", "base")
        self.git("remote", "add", "origin", "https://github.com/o/r")
        self.base = self.git("rev-parse", "HEAD")
        url = b"https://github.com/o/r\n"
        self.same = dict(session="me", origin=hashlib.sha256(url*2).hexdigest(), repo=str(self.tree/".git"),
                         base="main", checkout=str(self.tree))
        self.first = self.publish("first", self.base, ["api", "ui"])
        self.live()

    def git(self, *args, cwd=None):
        return subprocess.check_output(["git", *args], cwd=cwd or self.tree, env=self.env, text=True).strip()

    def commit(self, parent, message):
        return self.git("commit-tree", "-p", parent, "-m", message, self.base+"^{tree}")

    def state(self, name, **values):
        folder = self.store/".missions"/name
        folder.mkdir(parents=True, exist_ok=True)
        path = folder/"state.json"
        old = json.loads(path.read_text()) if path.exists() else self.same
        path.write_text(json.dumps({**old, **values}))
        return folder

    def publish(self, name, parent, jobs, **values):
        rows = {}
        for i, job in enumerate(jobs):
            token = f"1231-120000-{name}.{job}-{i}"
            parent = self.commit(parent, f"{job}\n\nJob: {token}")
            rows[job] = dict(id=token, role="backend", attempts=[token], status="done")
        self.state(name, **{**dict(status="published", pr=PR, branch=HEAD, tip=parent, jobs=rows,
                                   inherited=self.base), **values})
        return parent

    def live(self, **changes):
        self.reply.write_text(json.dumps({**dict(state="OPEN", isDraft=True, isCrossRepository=False, url=PR,
                                                 baseRefName="main", headRefName=HEAD, headRefOid=self.first), **changes}))

    def run_tool(self, action, env=None, **changes):
        values = dict(repo="o/r", base="main", owner="me")
        if action == "plan":
            values.update(head=HEAD, expected=self.first)
        values.update(changes)
        done = subprocess.run([sys.executable, "-I", TOOL, action, *(f"--{k}={v}" for k, v in values.items())],
                              cwd=self.tree, env={**self.env, **(env or {})}, capture_output=True, text=True)
        report = json.loads(done.stdout)
        self.assertEqual(done.returncode, 0 if report["ok"] else 1)
        return report

    def refused(self, reason, **changes):
        report = self.run_tool("plan", **changes)
        self.assertFalse(report["ok"], report)
        self.assertIn(reason, report["error"])

    def test_plan(self):
        refs = self.git("show-ref", "--head")
        report = self.run_tool("plan")
        self.assertTrue(report["ok"], report)
        self.assertEqual(report["draft"], dict(pr=PR, repo="o/r", base="main", head=HEAD, expected=self.first))
        self.assertEqual([(w["job"], w["worker"]) for w in report["workers"]],
                         [("api", "1231-120000-first.api-0"), ("ui", "1231-120000-first.ui-1")])
        self.assertEqual(report["workers"][0]["parent"], self.base)
        self.assertEqual(report["workers"][1]["commit"], self.first)
        gate = report["final_gate"]
        self.assertEqual((gate["tool"], gate["required"], gate["status"], gate["land_check"]),
                         ("gx", True, "not_run", False))
        self.assertIn("--follow", report["steps"][1]["argv"])
        words = {word for step in report["steps"] for word in step["argv"]}
        self.assertFalse(words & {"push", "publish", "merge", "approve", "gather", "ready"})
        # One read of the pull request, no change of a ref.
        calls = self.log.read_text().splitlines()
        self.assertEqual(len(calls), 1)
        self.assertTrue(calls[0].startswith("pr view "+PR))
        self.assertEqual(self.git("show-ref", "--head"), refs)

    def test_gate_configuration(self):
        self.git("config", "guardex.landCheck", "secret-command")
        report = self.run_tool("plan")
        self.assertTrue(report["final_gate"]["land_check"])
        self.assertNotIn("secret-command", json.dumps(report))

    def test_exact_inputs(self):
        self.refused("current session", owner="other")
        self.refused("current session", env={"FCC_SESSION_ID": ""})
        self.refused("--base", base="dev")
        self.refused("0 receipts", repo="o/r2")
        self.refused("0 receipts", repo="example.com/o/r")
        self.refused("0 receipts", head="swarm/other")
        self.refused("full commit SHA", expected=self.first[:12])
        self.refused("published commit", expected=self.base)
        self.assertFalse(self.log.exists())
        self.assertTrue(self.run_tool("plan", repo="github.com/o/r")["ok"])
        self.git("remote", "set-url", "origin", "https://github.com/o/other")
        self.refused("0 receipts")

    def test_missing_input(self):
        done = subprocess.run([sys.executable, "-I", TOOL, "plan", "--repo=o/r", "--base=main", "--owner=me"],
                              cwd=self.tree, env=self.env, capture_output=True, text=True)
        self.assertEqual(done.returncode, 2)
        self.assertIn("--expected", done.stderr)

    def test_other_session(self):
        self.refused("another session", owner="other", env={"FCC_SESSION_ID": "other"})
        report = self.run_tool("discover", owner="other", env={"FCC_SESSION_ID": "other"})
        self.assertEqual((report["candidates"], report["rejected"], report["other_owners"]), ([], [], 1))
        self.assertNotIn(PR, json.dumps(report))

    def test_changed_draft(self):
        for change in (dict(headRefOid=self.base), dict(isDraft=False), dict(state="MERGED"),
                       dict(baseRefName="dev"), dict(isCrossRepository=True)):
            self.live(**change)
            self.refused("draft base, ownership, or head changed")
            report = self.run_tool("discover")
            self.assertEqual(report["candidates"], [])
            self.assertEqual(report["rejected"][0]["mission"], "first")
        self.reply.unlink()
        self.assertFalse(self.run_tool("plan")["ok"])

    def test_follow_up(self):
        second = self.publish("second", self.first, ["docs"], previous="first")
        self.refused("published commit")
        self.live(headRefOid=second)
        report = self.run_tool("discover")
        self.assertEqual([(c["mission"], c["expected"]) for c in report["candidates"]], [("second", second)])
        report = self.run_tool("plan", expected=second)
        self.assertEqual(report["history"], ["first", "second"])
        self.assertEqual([(w["mission"], w["job"]) for w in report["workers"]],
                         [("first", "api"), ("first", "ui"), ("second", "docs")])
        self.state("first", session="other")
        self.refused("missing receipt", expected=second)

    def test_foreign_commit(self):
        tip = self.commit(self.first, "api\n\nJob: 1231-120000-first.api-0")
        self.state("first", tip=tip)
        self.live(headRefOid=tip)
        self.refused("does not belong to worker", expected=tip)

    def test_commit_below_workers(self):
        tip = self.publish("first", self.commit(self.base, "stray"), ["api"])
        self.live(headRefOid=tip)
        self.refused("without a worker", expected=tip)

    def test_unrelated_checkout(self):
        self.git("commit", "-q", "--allow-empty", "-m", "newer")
        self.refused("could not be followed")

    def test_rival(self):
        for status in ("paused", "ready", "publishing", "recovery"):
            self.state("next", status=status, follow="first")
            self.refused("continued by: next")
        self.state("next", session="other")
        self.refused("continued by: next")
        self.state("next", checkout="/another/worktree")
        self.refused("continued by: next")
        for status in ("blocked", "running"):
            folder = self.state("next", status=status)
            self.assertTrue(self.run_tool("plan")["ok"])
        with (folder/"lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            self.refused("continued by: next")

    def test_damaged_receipts(self):
        (self.store/".missions/broken").mkdir()
        self.assertEqual(self.run_tool("discover")["unreadable"], ["broken"])
        self.log.unlink(missing_ok=True)  # discover has read the pull request
        self.refused("unreadable mission receipts: broken")
        for text in ("", "{", "[]", "{}", '{"status": "paused"}'):
            (self.store/".missions/broken/state.json").write_text(text)
            self.refused("unreadable mission receipts: broken")
        self.assertFalse(self.log.exists())
        self.state("first", jobs=[])
        self.refused("malformed")

    def test_empty(self):
        report = self.run_tool("discover", env={"FCC_WORKER_DIR": str(self.top/"none")})
        self.assertEqual((report["ok"], report["candidates"]), (True, []))


if __name__ == "__main__":
    unittest.main()
