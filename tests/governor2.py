#!/usr/bin/env python3
import json
import os
import runpy
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

SCRIPT = Path(__file__).resolve().parents[1] / "bin/fcc_governor2.py"
gov = runpy.run_path(str(SCRIPT))
STATS = dict(load_1m=1, cpus=8, available_mb=32000)
PAGES = 2**20 // os.sysconf("SC_PAGE_SIZE")  # pages of one MiB


class Governor(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name)
        self.state = self.home / "state"
        self.now = 1000.0
        self.swapped = 500  # MiB since boot
        self.burst = 0      # MiB swapped during the measurement
        self.disk = 50000
        for target, stub in (("time.monotonic", lambda: self.now), ("time.sleep", self.sleep),
                             ("os.statvfs", self.statvfs)):
            patcher = patch(target, stub)
            patcher.start()
            self.addCleanup(patcher.stop)
        self.vmstat = self.home / "vmstat"
        self.write()

    def write(self):
        self.vmstat.write_text(f"nr_free 1\npswpin {100 * PAGES}\npswpout {(self.swapped - 100) * PAGES}\n")

    def sleep(self, seconds):
        self.now += seconds
        self.swapped += self.burst
        self.write()

    def statvfs(self, _path):
        if self.disk is None:
            raise OSError("gone")
        return os.statvfs_result((4096, 2**20, 10**6, 10**6, self.disk, 0, 0, 0, 0, 255))

    def run_(self, action="check", **changes):
        given = dict(requested=4, active=0, stats=STATS, ram_budget_mb=16384, disk="/", state=self.state,
                     vmstat=self.vmstat, env={})
        return gov["govern"](action, **{**given, **changes})

    def test_never_above_ram_budget_or_capacity(self):
        choose = runpy.run_path(str(SCRIPT.with_name("fcc_capacity.py")))["choose"]
        for requested in (0, 1, 4, 40):
            for active in (0, 5, 9):
                for ram in (0, 1023, 1024, 3500, 10**6):
                    for stats in (STATS, dict(STATS, load_1m=99), dict(STATS, available_mb=1)):
                        slots = self.run_(requested=requested, active=active, ram_budget_mb=ram, stats=stats)["slots"]
                        self.assertEqual(slots, min(ram // 1024, choose(requested, stats, active, {})["slots"]))
        self.assertEqual(self.run_(env={"FCC_MAX_ACTIVE": "1"})["slots"], 1)

    def test_missing_inputs_hold(self):
        nan = float("nan")
        for changes in (dict(requested=None), dict(active=None), dict(active=-3), dict(requested=True),
                        dict(stats=None), dict(stats={}), dict(stats=[]), dict(stats=dict(STATS, load_1m=nan)),
                        dict(stats=dict(STATS, available_mb=None)), dict(stats=dict(STATS, cpus="8")),
                        dict(ram_budget_mb=None), dict(ram_budget_mb=nan), dict(ram_budget_mb=-1),
                        dict(ram_budget_mb=float("inf")), dict(worker_mb=0), dict(state=None)):
            with self.subTest(changes):
                result = self.run_(**changes)
                self.assertEqual(result["slots"], 0)
                self.assertTrue(result["reasons"])
        off = {"FCC_MAX_LOAD_PER_CPU": "0", "FCC_MIN_FREE_MB": "0"}
        for key in STATS:
            with self.subTest(missing=key):
                result = self.run_(stats={k: v for k, v in STATS.items() if k != key}, env=off)
                self.assertEqual((result["slots"], result["reasons"]), (0, ["capacity unavailable"]))
        # A caller's gap is not machine pressure, so it leaves no hold behind.
        self.assertEqual(self.run_()["slots"], 4)

    def test_missing_metrics_hold(self):
        self.disk = None
        self.assertEqual(self.run_("status")["reasons"], ["disk unavailable"])
        self.disk = 50000
        self.assertEqual(self.run_("status", vmstat=self.home / "none")["reasons"], ["swap unavailable"])
        self.burst = -10  # counters ran back
        self.assertEqual(self.run_("status")["reasons"], ["swap unavailable"])
        self.burst = 0
        with patch.object(self, "write", lambda: self.vmstat.write_text("pswpin 5\n")):
            self.assertEqual(self.run_("status")["reasons"], ["swap unavailable"])

    def test_disk_hysteresis(self):
        self.disk = 5119
        self.assertEqual(self.run_()["reasons"], ["disk"])
        self.disk = 8191  # above the floor, below the resume limit
        self.now += 500
        self.assertEqual(self.run_()["reasons"], ["recovering"])
        self.disk = 8192
        self.assertEqual(self.run_()["slots"], 0)
        self.now += 58
        self.assertEqual(self.run_()["slots"], 0)
        self.now += 1
        self.assertEqual(self.run_()["slots"], 4)
        self.disk = 5120  # not held: the floor alone counts
        self.assertEqual(self.run_()["slots"], 4)

    def test_swap_hysteresis(self):
        self.burst = 20
        self.assertEqual(self.run_()["slots"], 4)
        self.burst = 21
        result = self.run_()
        self.assertEqual((result["reasons"], result["swap_mb_s"]), (["swap"], 21))
        self.burst = 6
        self.now += 100
        self.assertEqual(self.run_()["reasons"], ["recovering"])
        self.burst = 0
        self.run_()
        self.swapped += 1000  # swapping that no check saw restarts the quiet stretch
        self.write()
        self.now += 100
        self.assertEqual(self.run_()["slots"], 0)
        self.now += 100
        self.assertEqual(self.run_()["slots"], 4)

    def test_swap_burst_is_not_averaged_away(self):
        self.burst = 21
        self.run_()
        self.burst = 0
        for _ in range(5):
            self.now += 9
            self.assertEqual(self.run_()["slots"], 0)
        self.swapped += 100  # 10 MiB/s since the last check, under 2 MiB/s over the whole stretch
        self.write()
        self.now += 9
        self.assertEqual(self.run_()["slots"], 0)
        self.now += 58
        self.assertEqual(self.run_()["slots"], 0)
        self.now += 1
        self.assertEqual(self.run_()["slots"], 4)

    def test_status_writes_nothing(self):
        before = sorted(self.home.iterdir())
        self.disk = 1
        self.assertEqual(self.run_("status")["slots"], 0)
        self.assertEqual(sorted(self.home.iterdir()), before)
        self.run_()
        stored = self.state.read_bytes()
        self.disk = 50000
        self.assertEqual(self.run_("status")["reasons"], ["recovering"])
        self.assertEqual(self.state.read_bytes(), stored)

    def test_untrusted_state_holds_then_heals(self):
        for text in ("", "{", "[]", "{}", '{"held": 0, "since": null}', '{"held": true, "since": [1]}',
                     '{"held": true, "since": [NaN, 1]}'):
            with self.subTest(text):
                self.state.write_text(text)
                self.assertEqual(self.run_()["reasons"], ["recovering"])
                self.now += 60
                self.assertEqual(self.run_()["slots"], 4)
        self.state.write_text('{"held": true, "since": [999999, 0]}')  # from before a reboot
        self.assertEqual(self.run_()["slots"], 0)
        self.now += 60
        self.assertEqual(self.run_()["slots"], 4)
        target = self.home / "target"
        target.write_text('{"held": false, "since": null}')
        self.state.unlink()
        self.state.symlink_to(target)
        self.assertEqual(self.run_("status")["slots"], 0)

    def test_reversed_or_half_checkpoint_is_not_trusted(self):
        quiet = [self.now - 100, 0]
        for since, last in ((quiet, [self.now - 1000, 0]), ([self.now - 100, 9], [self.now - 1, 0]),
                            (quiet, None), (None, quiet)):
            with self.subTest(since=since, last=last):
                self.state.write_text(json.dumps(dict(held=True, since=since, last=last)))
                self.assertEqual(self.run_()["reasons"], ["recovering"])

    def test_failed_checkpoint_write_keeps_the_hold(self):
        for earlier in (None, dict(held=False, since=None)):
            with self.subTest(earlier=earlier):
                self.state.unlink(missing_ok=True)
                if earlier:
                    self.state.write_text(json.dumps(earlier))
                self.disk = 100
                with patch("tempfile.NamedTemporaryFile", side_effect=OSError("disk full")):
                    self.assertEqual(self.run_()["reasons"], ["disk", "state unavailable"])
                self.disk = 50000
                self.assertEqual(self.run_()["reasons"], ["recovering"])

    def test_failed_checkpoint_write_leaves_a_linked_file_alone(self):
        other = self.home / "other"
        other.write_text(json.dumps(dict(held=False, since=None)))
        self.state.hardlink_to(other)
        self.disk = 100
        with patch("tempfile.NamedTemporaryFile", side_effect=OSError("disk full")):
            self.run_()
        self.assertEqual(json.loads(other.read_text()), dict(held=False, since=None))
        self.disk = 50000
        self.assertEqual(self.run_()["reasons"], ["recovering"])

    def test_unwritable_state_holds(self):
        self.assertEqual(self.run_(state=self.home / "none/state")["reasons"], ["state unavailable"])
        with patch("os.replace", side_effect=OSError("disk full")):
            self.assertEqual(self.run_()["reasons"], ["state unavailable"])
        self.assertEqual({p.name for p in self.home.iterdir()}, {"vmstat", "state.lock"})


class Cli(unittest.TestCase):
    """The real process, with its own clock and files."""

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name)
        self.vmstat = self.home / "vmstat"
        self.vmstat.write_text("pswpin 1\npswpout 1\n")
        self.args = ["--requested", "3", "--active", "0", "--stats", "-", "--ram-budget-mb", "2048",
                     "--disk", self.home, "--state", self.home / "state", "--vmstat", self.vmstat,
                     "--interval", "0.05", "--min-disk-mb", "0", "--resume-disk-mb", "0"]
        self.env = {k: v for k, v in os.environ.items() if not k.startswith("FCC_")}

    def command(self, *args):
        return [sys.executable, "-I", str(SCRIPT), *map(str, args)]

    def cli(self, *args, stdin=json.dumps(STATS)):
        return subprocess.run(self.command(*args), input=stdin, capture_output=True, text=True, env=self.env)

    def test_cli(self):
        self.assertEqual(self.cli("--help").returncode, 0)
        bare = self.cli()
        self.assertEqual((bare.returncode, json.loads(bare.stdout)["slots"]), (0, 0))
        status = self.cli(*self.args)
        self.assertEqual(json.loads(status.stdout)["slots"], 2, status)
        self.assertEqual([p.name for p in self.home.iterdir()], ["vmstat"])
        check = self.cli("check", *self.args)
        self.assertEqual((check.returncode, json.loads(check.stdout)["slots"]), (0, 2))
        held = self.cli("check", *self.args, stdin="not json")
        self.assertEqual((held.returncode, json.loads(held.stdout)["slots"]), (75, 0))
        for bad in (["--interval", "0"], ["--interval", "nan"], ["--active", "-1"], ["--worker-mb", "0"],
                    ["--min-disk-mb", "9", "--resume-disk-mb", "8"], ["--resume-swap-mb-s", "99"], ["start"]):
            self.assertEqual(self.cli(*bad).returncode, 2, bad)

    def test_parallel_checks_keep_a_hold(self):
        full = ["--min-disk-mb", "1e15", "--resume-disk-mb", "1e15"]
        self.assertEqual(self.cli("check", *self.args, *full).returncode, 75)
        runs = [subprocess.Popen(self.command("check", *self.args), stdin=subprocess.PIPE,
                                 stdout=subprocess.PIPE, text=True, env=self.env) for _ in range(8)]
        for run in runs:
            out, _ = run.communicate(json.dumps(STATS))
            self.assertEqual((run.returncode, json.loads(out)["reasons"]), (75, ["recovering"]))
        self.assertTrue(json.loads((self.home / "state").read_text())["held"])


if __name__ == "__main__":
    unittest.main()
