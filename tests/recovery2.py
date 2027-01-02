"""Isolated contract for bin/fcc_recovery2.py: no network, workers or repository state."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "bin"))

from fcc_recovery2 import assess, recover

SCRIPT = Path(__file__).resolve().parent.parent / "bin" / "fcc_recovery2.py"
NOW = 1_000_000


def one(**fields):
    worker = {"id": "w", "status": "running", "access": "read", "heartbeat": NOW}
    worker.update(fields)
    return assess(worker, NOW)


def cli(text, *args):
    return subprocess.run([sys.executable, "-I", str(SCRIPT), "-", *args],
                          input=text, capture_output=True, text=True, timeout=30)


class Classify(unittest.TestCase):
    def test_healthy_and_done_need_nothing(self):
        self.assertEqual(one()["action"], "none")
        self.assertEqual(one(status="queued", heartbeat=None)["action"], "none")
        self.assertEqual(one(status="done", worktree_exists=False, failures=9)["issues"], [])

    def test_stale_heartbeat_confirms_exit_before_resume(self):
        for beat in (NOW - 301, NOW + 301, None):
            result = one(heartbeat=beat)
            self.assertEqual(result["issues"], ["stale_heartbeat"])
            self.assertEqual(result["steps"],
                             ["confirm_previous_run_exited", "checkpoint", "resume"])
        self.assertEqual(one(heartbeat=NOW - 300)["action"], "none")

    def test_quota_waits_for_reset_on_same_account(self):
        result = one(quota_exhausted=True, quota_reset_at=NOW + 600)
        self.assertEqual(result["steps"][0], "confirm_previous_run_exited")
        self.assertEqual((result["action"], result["retry_after_seconds"]), ("wait", 600))
        self.assertIn("confirm_quota_restored_on_same_account", result["steps"])
        far = one(quota_exhausted=True, quota_reset_at=NOW + 10**7)
        self.assertEqual(far["retry_after_seconds"], 86400)
        past = one(quota_exhausted=True, quota_reset_at=NOW - 1)
        self.assertEqual(past["retry_after_seconds"], 30)

    def test_disconnected_cloud(self):
        for cloud in ("disconnected", "unknown"):
            result = one(cloud=cloud)
            self.assertEqual(result["issues"], ["cloud_disconnected"])
            self.assertEqual(result["steps"][0], "confirm_previous_run_exited")

    def test_missing_worktree_is_manual(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.assertEqual(one(worktree=tmp)["action"], "none")
            gone = one(worktree=os.path.join(tmp, "gone"))
        self.assertEqual((gone["issues"], gone["action"]), (["missing_worktree"], "manual"))
        self.assertEqual(one(worktree_exists=False)["action"], "manual")

    def test_backoff_grows_is_capped_then_stops(self):
        delays = [one(status="failed", failures=n)["retry_after_seconds"] for n in range(3)]
        self.assertEqual(delays, [30, 60, 120])
        worker = {"id": "w", "status": "failed", "access": "read", "failures": 10**9}
        self.assertEqual(assess(worker, NOW, max_failures=10**10)["retry_after_seconds"], 900)
        repeated = one(status="failed", failures=3)
        self.assertEqual(repeated["action"], "manual")
        self.assertIn("repeated_failures", repeated["issues"])
        self.assertIsNone(repeated["retry_after_seconds"])

    def test_ambiguous_writes_are_manual(self):
        for access, state in (("write", None), ("write", "partial"), (None, "unknown")):
            result = one(status="failed", access=access, write_state=state)
            self.assertEqual(result["action"], "manual")
            self.assertIn("ambiguous_write", result["issues"])
            self.assertNotIn("resume", result["steps"])
        for state in ("none", "checkpointed"):
            self.assertEqual(one(status="failed", access="write", write_state=state)["action"],
                             "checkpoint_resume")
        queued = one(status="queued", access="write", quota_exhausted=True)
        self.assertEqual(queued["action"], "wait")
        retried = one(status="queued", access="write", quota_exhausted=True, failures=1)
        self.assertEqual(retried["action"], "manual")

    def test_queued_writer_with_reported_unsafe_write_state_is_manual(self):
        for state in ("partial", "unknown", None):
            with self.subTest(state=state):
                report = recover({"workers": [{"id": "q", "status": "queued", "access": "write",
                                               "write_state": state, "cloud": "disconnected"}]}, NOW)
                self.assertEqual(report["workers"][0]["action"], "manual")
                self.assertIn("ambiguous_write", report["workers"][0]["issues"])

    def test_recovery_and_stopped_are_manual(self):
        for status in ("recovery", "stopped"):
            self.assertEqual(one(status=status)["action"], "manual")

    def test_bad_input_is_rejected(self):
        bad = [None, {}, {"workers": [1]}, {"workers": [{"id": "w"}]},
               {"workers": [{"id": "w", "status": []}]},
               {"workers": [{"id": "w", "status": "done"}] * 2},
               {"workers": [{"id": str(n), "status": "done"} for n in range(257)]}]
        for field in ({"failures": True}, {"failures": -1}, {"heartbeat": float("nan")},
                      {"worktree": "relative"}, {"quota_exhausted": "no"},
                      {"access": "rw"}, {"cloud": "down"}):
            bad.append({"workers": [{"id": "w", "status": "running", **field}]})
        for snapshot in bad:
            with self.subTest(snapshot=str(snapshot)[:80]), self.assertRaises(ValueError):
                recover(snapshot, NOW)


class Cli(unittest.TestCase):
    def test_help_and_report(self):
        shown = subprocess.run([sys.executable, "-I", str(SCRIPT), "--help"],
                               capture_output=True, text=True, timeout=30)
        self.assertEqual(shown.returncode, 0)
        self.assertIn("--stale-after", shown.stdout)
        done = cli(json.dumps({"workers": [{"id": "a", "status": "failed", "access": "read"}]}),
                   "--now", str(NOW), "--backoff-base", "5")
        self.assertEqual(done.returncode, 0, done.stderr)
        report = json.loads(done.stdout)
        self.assertEqual(report["summary"]["checkpoint_resume"], 1)
        self.assertEqual(report["workers"][0]["retry_after_seconds"], 5)

    def test_errors_exit_2_without_traceback(self):
        for text, args in (("{", ()), ("[" * 100000, ()), (" " * (1 << 20) + "{}", ()),
                           ('{"workers": []}', ("--now", "nan")),
                           ('{"workers": []}', ("--backoff-base", "0"))):
            done = cli(text, *args)
            self.assertEqual(done.returncode, 2, done.stderr)
            self.assertEqual(done.stdout, "")
            self.assertNotIn("Traceback", done.stderr)


if __name__ == "__main__":
    unittest.main()
