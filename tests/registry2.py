#!/usr/bin/env python3
import contextlib
import io
import json
import os
import stat
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch
from pathlib import Path

BIN = Path(__file__).resolve().parents[1]/"bin"
sys.path.insert(0, str(BIN))
import fcc_registry2 as registry


class Registry(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)/"workers"
        self.root.mkdir()

    def job(self, name, session="s1", claims=("src/a.py",), repo="host/org/repo", code=None, started=None):
        folder = self.root/name
        folder.mkdir()
        lines = [f"name={name}", f"session={session}", "dir=/private/checkout",
                 f"started={int(started or time.time())}", f"owns_repo={repo}", *("owns="+c for c in claims)]
        (folder/"meta").write_text("\n".join(lines)+"\n")
        (folder/"prompt.txt").write_text("RAW PROMPT")
        (folder/"out.json").write_text("RAW LOG")
        if code is not None:
            (folder/"exit").write_text(code)
        return folder

    def test_private_fields_and_collision(self):
        self.job("one", session="session-one", claims=("src",))
        self.job("two", session="session-two")
        self.job("elsewhere", repo="host/org/other")
        self.job("finished", code="0")
        data = registry.build(self.root)
        text = json.dumps(data)
        for hidden in ("session-one", "session-two", "host/org", "/private/checkout", "RAW"):
            self.assertNotIn(hidden, text)
        self.assertEqual([w["jobs"] for w in data["warnings"]], [["one", "two"]])
        self.assertEqual(data["warnings"][0]["paths"], ["src/a.py"])
        self.assertFalse(data["warnings"][0]["same_session"])
        jobs = {j["id"]: j for j in data["jobs"]}
        self.assertEqual(jobs["finished"]["status"], "done")
        self.assertIsNotNone(jobs["finished"]["finished"])
        self.assertEqual(jobs["one"]["status"], "starting")
        self.assertEqual(len(jobs["one"]["session"]), 12)
        self.assertEqual(jobs["one"]["repository"], jobs["two"]["repository"])

    def test_claims_without_repository_are_compared_by_folder(self):
        for name in ("one", "two"):
            meta = self.job(name)/"meta"
            meta.write_text(meta.read_text().replace("owns_repo=host/org/repo\n", ""))
        data = registry.build(self.root)
        self.assertEqual([sorted(w["jobs"]) for w in data["warnings"]], [["one", "two"]])
        self.assertEqual((data["complete"], data["unreadable"]), (False, ["one", "two"]))

    def test_folder_that_cannot_be_listed_is_no_complete_answer(self):
        self.job("one")
        with patch.object(registry.os, "scandir", side_effect=PermissionError("no")):
            self.assertFalse(registry.build(self.root)["complete"])

    def test_running_and_lost(self):
        folder = self.job("live", started=1000)
        child = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(30)", "_exec", str(folder.resolve())])
        self.addCleanup(child.wait)
        self.addCleanup(child.kill)
        (folder/"pid").write_text(str(child.pid))
        self.job("lost", started=1000)
        data = registry.build(self.root)
        jobs = {j["id"]: j for j in data["jobs"]}
        self.assertEqual(jobs["live"]["status"], "running")
        self.assertFalse(jobs["lost"]["active"])
        self.assertEqual(data["warnings"], [])

    def test_limit_keeps_unfinished(self):
        self.job("open")
        self.job("old", code="1")
        self.assertEqual([j["id"] for j in registry.build(self.root, limit=0)["jobs"]], ["open"])

    def test_secrets_redacted_but_still_compared(self):
        claim = "docs/token=abc123"
        self.job("one", claims=(claim,))
        self.job("two", claims=(claim,))
        data = registry.build(self.root)
        self.assertNotIn("abc123", json.dumps(data))
        self.assertEqual(data["warnings"][0]["paths"], ["[redacted]"])
        self.assertTrue(data["warnings"][0]["same_session"])

    def test_server_and_missions(self):
        server = self.root/".server"
        server.mkdir()
        (server/"cloud1").write_text("name=c\nsession=s2\ndir=/x\nstate=running\nsince=5\n")
        (server/".cloud1.owns").write_text("owns_repo=host/org/repo\nowns=.\n")
        self.job("local")
        for name, text in (("good", json.dumps(dict(status="running", session="secret-session", repo="/r/.git",
                                                    jobs={"a": dict(status="done", started=12.5, task="RAW")}))),
                           ("broken", "{"), ("wrong", "[1]"), ("huge", " "*(registry.STATE_BYTES+1))):
            folder = self.root/".missions"/name
            folder.mkdir(parents=True)
            (folder/"state.json").write_text(text)
        data = registry.build(self.root)
        self.assertEqual([m["id"] for m in data["missions"]], ["good"])
        self.assertEqual(data["missions"][0]["jobs"], [dict(name="a", status="done", started=12)])
        self.assertNotIn("secret-session", json.dumps(data))
        self.assertNotIn("RAW", json.dumps(data))
        self.assertEqual(data["warnings"][0]["jobs"], ["cloud1", "local"])

    def test_unreadable_records_are_reported(self):
        self.job("ok")
        self.assertTrue(registry.build(self.root)["complete"])
        (self.job("huge")/"meta").write_text("x=" + "y"*registry.META_BYTES + "\n")
        (self.job("cut")/"meta").write_text("dir=/x\nowns=sr")
        (self.job("locked")/"meta").unlink()
        os.symlink("nowhere", self.root/"locked"/"meta")
        (self.job("ended", code="0")/"meta").write_text("")
        server = self.root/".server"
        server.mkdir()
        (server/"cloud-cut").write_text("state=run")
        (server/"cloud-owns").write_text("state=running\n")
        (server/".cloud-owns.owns").write_text("owns=sr")
        data = registry.build(self.root)
        self.assertFalse(data["complete"])
        self.assertEqual(data["unreadable"], ["cloud-cut", "cloud-owns", "cut", "huge", "locked"])

    def test_claims_differing_in_case_collide(self):
        self.job("one", claims=("src/App.ts",))
        self.job("two", claims=("SRC/app.ts",))
        self.assertEqual(len(registry.build(self.root)["warnings"]), 1)

    def test_symlinks_ignored(self):
        folder = self.job("real")
        (self.root/"linked").symlink_to(folder)
        other = self.root/"meta-link"
        other.mkdir()
        (other/"meta").symlink_to(folder/"meta")
        self.assertEqual([j["id"] for j in registry.build(self.root)["jobs"]], ["real"])

    def test_out_inside_records_refused(self):
        job = self.job("one")
        mission = self.root/".missions"/"m"
        mission.mkdir(parents=True)
        (mission/"state.json").write_text("{}")
        outside = self.root.parent
        (outside/"alias").symlink_to(job)
        (outside/"file-alias").symlink_to(job/"meta")
        (job/"link-out").symlink_to(outside/"elsewhere")
        before = (job/"meta").read_text()
        for out in (job/"meta", mission/"state.json", self.root/".server"/"new", self.root/"new"/"r.json",
                    outside/"alias"/"r.json", outside/"file-alias", job/"link-out"):
            with self.subTest(str(out)), contextlib.redirect_stderr(io.StringIO()):
                self.assertEqual(registry.main(["--root", str(self.root), "--out", str(out)]), 1)
        self.assertEqual((job/"meta").read_text(), before)
        self.assertEqual((mission/"state.json").read_text(), "{}")
        self.assertTrue((job/"link-out").is_symlink())
        self.assertFalse((job/"r.json").exists() or (self.root/"new").exists())
        self.assertEqual(registry.main(["--root", str(self.root), "--out", str(self.root/"registry.json")]), 0)

    def test_cli(self):
        self.job("one")
        cli = [sys.executable, "-I", str(BIN/"fcc_registry2.py")]
        self.assertEqual(subprocess.run([*cli, "--help"], capture_output=True).returncode, 0)
        out = self.root.parent/"private"/"registry.json"
        subprocess.run([*cli, "--root", str(self.root), "--out", str(out)], check=True)
        self.assertEqual(json.loads(out.read_text())["jobs"][0]["id"], "one")
        self.assertEqual(stat.S_IMODE(out.stat().st_mode), 0o600)
        self.assertEqual(stat.S_IMODE(out.parent.stat().st_mode), 0o700)
        self.assertEqual(os.listdir(out.parent), ["registry.json"])
        missing = subprocess.run([*cli, "--root", str(self.root/"none")], capture_output=True)
        self.assertEqual((missing.returncode, missing.stdout), (1, b""))


if __name__ == "__main__":
    unittest.main()
