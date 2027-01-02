#!/usr/bin/env python3
"""Offline tests of bin/fcc_scheduler.py with a stub launcher: no model, network or paid call."""
import json
import contextlib
import runpy
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
import unittest

BIN = Path(__file__).resolve().parent.parent/"bin"
STUB = """#!/usr/bin/env python3
import json, os, sys, time
row = open(sys.argv[2]).read()
if sys.argv[1] == "--cloud":
    print(row.split("|")[0].strip(), row.split("|")[1].strip(), "1231-170047-pilot-scheduler-33db")
    print("x" * 80000)
    if "DOUBLE" in os.environ:
        print("cloud t1 1231-170047-second-77ef")
with open(os.environ["LOG"], "a") as out:
    out.write(json.dumps([sys.argv[1], row, os.environ["FCC_SESSION_ID"]]) + "\\n")
while os.path.exists(os.environ["LOG"] + ".hold"):
    time.sleep(0.05)
sys.exit(int(os.environ.get("RC", "0")))
"""


class Scheduler(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.repo = self.tmp/"repo"
        self.repo.mkdir()
        self.git("init", "-q")
        self.commit()
        stub = self.tmp/"stub"
        stub.write_text(STUB)
        stub.chmod(0o755)
        self.log = self.tmp/"log"
        self.memory(64000)
        (self.tmp/"load").write_text("0.1 0 0 1/1 1\n")
        self.env = dict(PATH=os.environ["PATH"], HOME=str(self.tmp), FCC_HOME=str(self.tmp/"fcc"),
                        FCC_PILOT_LAUNCHER=str(stub), LOG=str(self.log), FCC_SESSION_ID="s1",
                        FCC_PROC_MEMINFO=str(self.tmp/"mem"), FCC_PROC_LOADAVG=str(self.tmp/"load"),
                        FCC_NPROC="4")
        self.n = 0
        self.addCleanup(self.release)

    def git(self, *args):
        subprocess.run(["git", "-C", self.repo, "-c", "user.name=t", "-c", "user.email=t@t", *args], check=True)

    def commit(self):
        self.git("commit", "-q", "--allow-empty", "-m", "x")

    def memory(self, mb):
        (self.tmp/"mem").write_text(f"MemAvailable: {mb * 1024} kB\n")

    def release(self):
        Path(str(self.log) + ".hold").unlink(missing_ok=True)
        for _ in range(200):
            if not (self.tmp/"fcc").exists() or not self.states("launching", "running"):
                break
            time.sleep(0.05)

    def hold(self):
        Path(str(self.log) + ".hold").touch()

    def cli(self, *args, code=0, **env):
        done = subprocess.run([sys.executable, "-I", BIN/"fcc_scheduler.py", *map(str, args)],
                              env=dict(self.env, **env), capture_output=True, text=True, timeout=60)
        self.assertEqual(done.returncode, code, done.stdout + done.stderr)
        return done.stdout + done.stderr

    def manifest(self, text=None, kind="free", access="read"):
        self.n += 1
        path = self.tmp/f"m{self.n}"
        path.write_text(f"{kind} | t{self.n} | {self.repo} | {access} | {text or f'job {self.n}'}\n")
        return path

    def add(self, *flags, session="s1", **kw):
        return self.cli("submit", self.manifest(**kw), *flags, FCC_SESSION_ID=session).split()[0]

    def snap(self):
        return json.loads(self.cli("snapshot"))

    def states(self, *wanted):
        return [j["id"] for j in self.snap()["queue"] if j["state"] in wanted]

    def calls(self):
        return [json.loads(x) for x in self.log.read_text().splitlines()] if self.log.exists() else []

    def drain(self, code=0, **env):
        return self.cli("drain", "--wait", "0", "--interval", "0.05", code=code, **env)

    def test_local_admission_refusal_can_retry_but_not_cloud(self):
        ident = self.add()
        self.drain(code=75, RC="75")
        self.assertEqual(self.states("queued"), [ident])
        self.assertEqual(len(self.calls()), 1)
        self.cli("drain", "--wait", "10", "--interval", "0.1")
        self.assertEqual(self.states("done"), [ident])
        cloud = self.add("--cloud", kind="cloud")
        self.drain(code=1, RC="75")
        self.assertEqual(self.states("ambiguous"), [cloud])

    def test_refuses_unsafe_and_unconsented_input(self):
        for args, kw in (((), dict(kind="cloud")), ((), dict(kind="claude")), ((), dict(kind="codex")),
                         (("--cloud",), dict(kind="free")), (("--cloud",), dict(kind="cloud", access="write")),
                         (("--cloud",), dict(kind="cloud", access="write", text="OWNS: ../x")),
                         (("--cloud",), dict(kind="cloud", access="write", text="OWNS: /etc/x")),
                         (("--cloud",), dict(kind="cloud", access="write", text="OWNS: Makefile")),
                         ((), dict(access="full")), ((), dict(text="x\x1b[0m")), ((), dict(text="@rel/brief")),
                         (("--kind", "A B"), {})):
            self.cli("submit", self.manifest(**kw), *args, code=2)
        two = self.manifest()
        two.write_text(two.read_text() * 2)
        self.cli("submit", two, code=2)
        link = self.tmp/"link"
        link.symlink_to(self.manifest())
        self.cli("submit", link, code=2)
        self.cli("submit", self.manifest(), code=2, FCC_SESSION_ID="")
        self.assertEqual(self.snap()["queue"], [])
        self.assertEqual(self.calls(), [])

    def test_routes_only_consented_cloud_and_keeps_engines(self):
        self.add()
        self.add("--cloud", kind="cloud:haiku", access="write", text="OWNS: a.py")
        self.drain()
        calls = {policy: row for policy, row, _ in self.calls()}
        self.assertEqual(sorted(calls), ["--cloud", "--lean"])
        self.assertTrue(calls["--cloud"].startswith("cloud:haiku |"))
        self.assertTrue(calls["--lean"].startswith("free |"))
        self.assertEqual(sorted(j["state"] for j in self.snap()["queue"]), ["done", "launched"])

    def test_require_exact_cloud_consent(self):
        self.cli("submit", self.manifest(kind="cloud"), "--c", code=2)
        (self.repo/"src").mkdir()
        (self.repo/"src/sub").mkdir()
        (self.repo/"link").symlink_to(self.tmp)
        for owner in ("src/", "./src", "src/.", "src/sub", "src//new.py", "link/out.py", ".git/config"):
            manifest = self.manifest(kind="cloud", access="write", text="OWNS: " + owner)
            self.cli("submit", manifest, "--cloud", code=2)

    def test_previous_interrupted_submission(self):
        folder = self.tmp/"fcc/pilot/jobs/1"
        folder.mkdir(parents=True)
        self.assertEqual(self.add(), "2")
        self.assertFalse((folder/"manifest").exists())
        self.drain()
        self.assertEqual(len(self.calls()), 1)
        self.assertTrue(folder.is_dir())

    def test_bad_state_does_not_run_or_discard(self):
        self.add()
        path = self.tmp/"fcc/pilot/state.json"
        saved = path.read_text()
        try:
            state = json.loads(saved)
            state["jobs"][0]["state"] = "runing"
            state["jobs"].extend(dict(state["jobs"][0], id=str(n), state="done") for n in range(2, 102))
            state["next"] = 102
            path.write_text(json.dumps(state))
            self.cli("pause", code=2)
            self.cli("run", code=2)
            self.assertTrue((path.parent/"jobs/1/manifest").is_file())
            self.assertFalse(self.calls())
        finally:
            path.write_text(saved)

    def test_corrupt_route_and_replay(self):
        self.add()
        path = self.tmp/"fcc/pilot/state.json"
        saved = path.read_text()
        try:
            state = json.loads(saved)
            state["jobs"][0]["engine"] = "cloud"
            path.write_text(json.dumps(state))
            self.drain(code=1)
            self.assertFalse(self.calls())
        finally:
            path.write_text(saved)
        self.drain()
        path.write_text(saved)
        self.drain(code=1)
        self.assertEqual(len(self.calls()), 1)
        self.assertEqual(self.states("ambiguous"), ["1"])
        self.assertIn("already pending", self.cli("submit", self.tmp/"m1"))

    def test_cloud_receipt_survives_retention_until_resolved(self):
        manifest = self.manifest(kind="cloud")
        self.cli("submit", manifest, "--cloud")
        self.drain()
        path = self.tmp/"fcc/pilot/state.json"
        state = json.loads(path.read_text())
        state["jobs"].extend(dict(state["jobs"][0], id=str(n), state="done") for n in range(2, 102))
        state["next"] = 102
        path.write_text(json.dumps(state))
        self.cli("pause")
        self.assertEqual(self.states("launched"), ["1"])
        self.assertTrue((path.parent/"jobs/1/log").exists())
        self.assertEqual(self.cli("receipt", "1").strip(), "1231-170047-pilot-scheduler-33db")
        self.assertIn("already pending", self.cli("submit", manifest, "--cloud"))
        self.cli("resolve", "1", "done")

    def test_lost_queue_and_ambiguous_receipt(self):
        manifest = self.manifest(kind="cloud")
        self.cli("submit", manifest, "--cloud")
        self.drain(code=1, DOUBLE="yes")
        self.assertEqual(self.states("ambiguous"), ["1"])
        self.cli("receipt", "1", code=2)
        path = self.tmp/"fcc/pilot/state.json"
        saved = path.read_text()
        try:
            path.unlink()
            self.cli("submit", manifest, "--cloud", code=2)
            self.assertFalse(path.exists())
        finally:
            path.write_text(saved)

    def test_corrupted_launch_key_cannot_charge_twice(self):
        manifest = self.manifest(kind="cloud")
        self.cli("submit", manifest, "--cloud")
        path = self.tmp/"fcc/pilot/state.json"
        original = path.read_text()
        try:
            pending = json.loads(original)
            pending["jobs"][0]["key"] = "a"*64
            path.write_text(json.dumps(pending))
            self.cli("submit", manifest, "--cloud", code=2)
        finally:
            path.write_text(original)
        self.drain()
        path = self.tmp/"fcc/pilot/state.json"
        saved = path.read_text()
        try:
            for key in ("", "f"*64):
                state = json.loads(saved)
                state["jobs"][0]["key"] = key
                path.write_text(json.dumps(state))
                self.cli("submit", manifest, "--cloud", code=2)
            path.unlink()
            self.cli("drain", "--wait", "0", code=2)
            self.assertEqual(len(self.calls()), 1)
        finally:
            path.write_text(saved)

    def test_cleanup_interruption_does_not_lose_launch_evidence(self):
        self.add()
        self.drain()
        path = self.tmp/"fcc/pilot/state.json"
        state = json.loads(path.read_text())
        state["retired"] = ["1"]
        state["jobs"] = []
        path.write_text(json.dumps(state))
        self.assertEqual(self.add(), "2")
        self.assertFalse((path.parent/"jobs/1/attempted").exists())

    def test_retirement_unlinks_manifest_before_launch_evidence(self):
        self.add()
        self.drain()
        path = self.tmp/"fcc/pilot/state.json"
        state = json.loads(path.read_text())
        state.update(jobs=[], retired=["1"])
        path.write_text(json.dumps(state))
        job = path.parent/"jobs/1"
        (job/"approved").unlink()
        (job/"approved").mkdir()  # simulate an interrupted unlink, never recurse
        self.cli("pause")
        self.assertTrue((job/"attempted").exists())
        self.assertFalse((job/"manifest").exists())
        (job/"approved").rmdir()
        self.cli("resume")
        self.assertFalse(job.exists())

    def test_supervisor_validates_inside_claim_lock(self):
        supervisor = runpy.run_path(str(BIN/"fcc_scheduler.py"))["execute"]
        job = dict(id="1", engine="free", state="launching", session="s", token="t")
        inside = False

        @contextlib.contextmanager
        def claim(**kwargs):
            nonlocal inside
            inside = True
            try:
                yield dict(jobs=[job])
            finally:
                inside = False

        def changed(_):
            self.assertTrue(inside)
            return "repository revision changed"

        supervisor.__globals__.update(locked=claim, stale=changed)
        supervisor("1", "t")
        self.assertEqual(job["state"], "stale")

    def test_mode_change_revokes_pending_claim(self):
        self.add()
        path = self.tmp/"fcc/pilot/state.json"
        state = json.loads(path.read_text())
        state["jobs"][0].update(state="launching", token="t", pid=os.getpid(), born="123")
        path.write_text(json.dumps(state))
        self.cli("mode", "eco")
        self.cli("_exec", "1", "t", code=1)
        self.assertEqual(self.states("queued"), ["1"])
        self.assertFalse(self.calls())

    def test_ambiguous_worker_reserves_slot_until_resolved(self):
        self.cli("mode", "eco")
        self.add()
        self.add()
        path = self.tmp/"fcc/pilot/state.json"
        state = json.loads(path.read_text())
        state["jobs"][0].update(state="ambiguous", need=1000)
        path.write_text(json.dumps(state))
        self.drain(code=1)
        self.assertFalse(self.calls())
        self.cli("resolve", "1", "failed")
        self.drain()
        self.assertEqual(len(self.calls()), 1)

    def test_git_probe_timeout_keeps_work_pending(self):
        self.add()
        git = self.tmp/"git"
        git.write_text("#!/bin/sh\nexec sleep 8\n")
        git.chmod(0o755)
        self.drain(code=75, PATH=str(self.tmp)+":"+self.env["PATH"])
        self.assertEqual(self.states("queued"), ["1"])
        self.assertFalse(self.calls())
        self.drain()

    def test_lost_approval_does_not_block_other_jobs(self):
        manifest = self.manifest(kind="cloud")
        self.cli("submit", manifest, "--cloud")
        self.drain()
        (self.tmp/"fcc/pilot/jobs/1/approved").unlink()
        self.assertIn("already pending", self.cli("submit", manifest, "--cloud"))
        self.assertEqual(self.add(), "2")

    def test_supervisor_probe_timeout_not_progress(self):
        self.add()
        git = self.tmp/"git"
        git.write_text("#!/bin/sh\nif grep -qa _exec /proc/$PPID/cmdline; then\n"
                       "  if [ -e \"$LOG.retry\" ]; then exit 1; fi\n"
                       "  touch \"$LOG.retry\"; exec sleep 6\nfi\nexec " + shutil.which("git") + " \"$@\"\n")
        git.chmod(0o755)
        self.drain(code=75, PATH=str(self.tmp)+":"+self.env["PATH"])
        self.assertEqual(self.states("queued"), ["1"])
        self.assertFalse(self.calls())

    def test_staggered_probe_timeouts_cannot_restart_a_drain(self):
        self.cli("mode", "turbo")
        for i in range(5):
            self.repo = self.tmp/f"repo-{i}"
            self.repo.mkdir()
            self.git("init", "-q")
            self.commit()
            self.add()
        git = self.tmp/"git"
        git.write_text("#!/bin/sh\nif grep -qa _exec /proc/$PPID/cmdline; then\n"
                       "  if [ -e \"$2\"/.retry ]; then exit 1; fi\n"
                       "  touch \"$2\"/.retry; exec sleep 6\nfi\nexec " + shutil.which("git") + " \"$@\"\n")
        git.chmod(0o755)
        self.drain(code=75, PATH=str(self.tmp)+":"+self.env["PATH"])
        self.assertEqual(len(self.states("queued")), 5)
        self.assertFalse(self.calls())

    def test_pin_directory(self):
        link = self.tmp/"work"
        link.symlink_to(self.repo)
        path = self.manifest()
        path.write_text(path.read_text().replace(str(self.repo), str(link)))
        self.cli("submit", path)
        link.unlink()
        other = self.tmp/"same-head"
        self.git("clone", "-q", str(self.repo), str(other))
        link.symlink_to(other)
        self.drain()
        self.assertEqual(self.calls()[0][1].split("|")[2].strip(), str(self.repo.resolve()))

    def test_refuse_corrupt_next(self):
        self.add()
        path = self.tmp/"fcc/pilot/state.json"
        state = json.loads(path.read_text())
        for bad in (1, "../outside", True):
            path.write_text(json.dumps(dict(state, next=bad)))
            self.cli("submit", self.manifest(), code=2)
        self.assertFalse((path.parent/"outside").exists())
        path.write_text(json.dumps(state))

    def test_failure_retention(self):
        self.add()
        path = self.tmp/"fcc/pilot/state.json"
        state = json.loads(path.read_text())
        state["jobs"][0]["head"] = "stale"
        state["jobs"].extend(dict(state["jobs"][0], id=str(n), state="done") for n in range(2, 102))
        state["next"] = 102
        path.write_text(json.dumps(state))
        self.drain(code=1)

    def test_binds_brief_and_revision(self):
        brief = self.tmp/"brief"
        brief.write_text("reviewed words\n")
        self.cli("submit", self.manifest(text=f"@{brief}"))
        brief.write_text("changed words\n")
        self.drain()
        path = self.calls()[0][1].split("| @")[1].strip()
        self.assertEqual(Path(path).read_text(), "reviewed words\n")
        self.add()
        self.commit()
        self.drain(code=1)
        self.assertEqual(len(self.calls()), 1)
        self.assertEqual(self.states("stale"), ["2"])
        self.add()
        self.drain()  # an older refusal does not fail a later drain

    def test_dedup_and_no_duplicate_launch_under_concurrency(self):
        path = self.manifest()
        self.assertEqual(self.cli("submit", path).split()[0], self.cli("submit", path).split()[0])
        self.add()
        self.hold()
        command = [sys.executable, "-I", BIN/"fcc_scheduler.py", "run"]
        runs = [subprocess.Popen(command, env=self.env, stdout=subprocess.DEVNULL) for _ in range(6)]
        self.assertEqual([r.wait(60) for r in runs], [0] * 6)
        self.release()
        self.assertEqual(len(self.calls()), 2)

    def test_uncertain_launch_is_never_replayed(self):
        same = self.manifest(kind="cloud", text="look")
        self.cli("submit", same, "--cloud")
        self.drain(code=1, RC="1")
        self.drain(code=1)
        self.assertEqual(len(self.calls()), 1)
        self.assertEqual(self.states("ambiguous"), ["1"])
        self.assertIn("already pending", self.cli("submit", same, "--cloud"))
        self.cli("resolve", "1", "done")
        self.cli("resolve", "1", "done", code=2)
        # A claim whose supervisor vanished (crash) is kept, not started again.
        self.add()
        path = self.tmp/"fcc/pilot/state.json"
        state = json.loads(path.read_text())
        state["jobs"][-1].update(state="launching", pid=0)
        path.write_text(json.dumps(state))
        self.cli("run")
        self.assertEqual(self.states("ambiguous"), ["2"])
        self.assertEqual(len(self.calls()), 1)

    def test_pause_priority_and_fairness_between_sessions(self):
        for session in ("a", "a", "a", "b"):
            self.add(session=session)
        self.cli("mode", "eco")
        self.cli("pause")
        self.drain(code=75)
        self.assertEqual(self.calls(), [])
        self.cli("resume")
        self.cli("priority", "3", "5")
        self.cli("priority", "99", "5", code=2)
        self.drain(FCC_SESSION_ID="other")
        order = [row.split("|")[1].strip() for _, row, _ in self.calls()]
        self.assertEqual(order, ["t3", "t4", "t1", "t2"])  # priority, then the session not served yet

    def test_active_session_goes_first(self):
        self.add(session="a")
        self.add(session="b")
        out = self.cli("preview", FCC_SESSION_ID="b").splitlines()
        self.assertEqual([x.split("\t")[0] for x in out], ["2", "1"])

    def test_modes_change_dispatch(self):
        for _ in range(7):
            self.add()
        self.add("--cloud", kind="cloud", text="look")

        def starts():
            return sum("would start" in x for x in self.cli("preview").splitlines())
        for mode, count in (("eco", 2), ("balanced", 4), ("turbo", 7), ("night", 3), ("emergency", 1)):
            self.cli("mode", mode)
            self.assertEqual(starts(), count, mode)
        self.cli("mode", "cloud-first")
        self.assertTrue(self.cli("preview").startswith("8\tcloud"))
        self.assertEqual(self.calls(), [])
        self.cli("mode", "emergency")
        self.drain(code=75)
        self.assertEqual([c[0] for c in self.calls()], ["--cloud"])

    def test_resource_gates_and_smaller_job_fits(self):
        big = self.add("--kind", "big")
        small = self.add("--kind", "small")
        # A copy beside a stub insights module: the sibling is optional and found by path.
        lone = self.tmp/"bin"
        lone.mkdir()
        shutil.copy(BIN/"fcc_scheduler.py", lone)
        (lone/"fcc_insights.py").write_text(
            "def estimate(kind, engine): return {'big': 9000, 'small': 500}[kind]\n"
            "def score(kind, engine): return None\n")
        self.memory(5000)
        out = subprocess.run([sys.executable, "-I", lone/"fcc_scheduler.py", "preview"],
                             env=self.env, capture_output=True, text=True, check=True).stdout
        self.assertIn(f"{small}\tfree\tpriority=0\twould start", out)
        self.assertIn(f"{big}\tfree\tpriority=0\tdoes not fit", out)
        self.memory(1000)
        self.drain(code=75)
        self.memory(64000)
        (self.tmp/"load").write_text("99 0 0 1/1 1\n")
        self.drain(code=75)
        self.assertEqual(self.calls(), [])
        snap = self.snap()
        self.assertEqual(set(snap), {"mode", "paused", "queue", "history"})
        self.assertEqual(set(snap["queue"][0]), {"id", "priority", "state", "kind"})
        self.assertEqual(set(snap["history"][-1]), {"time", "free_mb", "load"})
        self.assertNotIn(str(self.tmp), json.dumps(snap))


if __name__ == "__main__":
    unittest.main()
