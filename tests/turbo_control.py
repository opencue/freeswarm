import contextlib
import datetime
import io
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "bin"))

import fcc_turbo_control as control

NOW = 1_800_000_000


class TestControl(unittest.TestCase):

    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name)
        env = mock.patch.dict(os.environ, {"FCC_HOME": str(self.home)})
        env.start()
        self.addCleanup(env.stop)
        os.environ.pop("FCC_WORKER_DIR", None)
        os.environ.pop("FCC_GALLERY_DIR", None)
        self.cloud = self.home / "workers" / ".cloud"

    def job(self, ident, state=None, queued=False, **record):
        folder = self.cloud / ident
        folder.mkdir(parents=True)
        record = {"name": ident, "model": "sonnet", "time": 1800, "started": NOW - 60} | record
        (folder / "job").write_text("".join(f"{k}={v}\n" for k, v in record.items()))
        (folder / "task").write_text("SECRET-TASK")
        if state is not None:
            (folder / "state").write_text(state + "\n")
        if queued:
            (folder / "queued").touch()
        return folder

    def test_missing_folders_are_unknown_not_zero(self):
        data = control.snapshot(now=NOW)
        for key in ("jobs", "tests", "providers", "recent", "gallery", "geometry"):
            self.assertIsNone(data[key], key)
        self.assertIn("queued: unknown", control.as_text(data))

    def test_states_kinds_and_providers(self):
        self.job("a")
        self.job("b", queued=True)
        self.job("c", state="done")
        self.job("d", started=NOW - 9999)              # over its time, nothing recorded
        self.job("e", state="nonsense", model="other")
        self.job("t", kind="test", state="failed")
        self.job("h", kind="host")
        again = self.job("f", started=NOW - 9999)
        with (again / "job").open("a") as f:
            f.write(f"started={NOW}\n")                # the last value counts
        day = datetime.date.fromtimestamp(NOW).isoformat()
        (self.cloud / f".tests-{day}").write_text("t\nu\n")
        data = control.snapshot(now=NOW)
        self.assertEqual({k: data["jobs"][k] for k in ("queued", "running", "done", "unknown")},
                         {"queued": 1, "running": 2, "done": 1, "unknown": 2})
        self.assertEqual((data["tests"]["failed"], data["tests"]["startedToday"]), (1, 2))
        self.assertEqual(data["providers"], {"claude": 5, "unknown": 1})

    def test_no_tasks_urls_or_markup_put_out(self):
        self.job("a", url="https://example.invalid/r.git", config="/home/SECRET", name="<script>x</script>")
        self.job("b", model="https://example.invalid")
        data = control.snapshot(now=NOW)
        for text in (json.dumps(data), control.as_html(data), control.as_text(data)):
            self.assertNotIn("SECRET", text)
            self.assertNotIn("example.invalid", text)
            self.assertNotIn("<script>", text)

    def test_html_escapes_labels(self):
        self.job("a")
        data = control.snapshot(now=NOW)
        data["recent"][0]["name"] = "<img src=x>"
        self.assertIn("&lt;img src=x&gt;", control.as_html(data))
        self.assertNotIn("<img", control.as_html(data))

    def test_links_and_pipes_are_not_read(self):
        folder = self.job("a")
        (folder / "job").unlink()
        os.mkfifo(folder / "job")
        self.assertEqual(control.snapshot(now=NOW)["unreadable"], 1)

    def test_job_still_being_made_is_left_out(self):
        (self.cloud / "new").mkdir(parents=True)
        data = control.snapshot(now=NOW)
        self.assertEqual((data["unreadable"], data["jobs"]["unknown"]), (0, 0))

    def test_bounds(self):
        for i in range(4):
            self.job(f"j{i}", state="done")
        self.job("open")
        os.utime(self.cloud / "open", (NOW, NOW * 2))
        with mock.patch.object(control, "MAX_ENTRIES", 3), mock.patch.object(control, "MAX_ROWS", 1):
            data = control.snapshot(now=NOW)
        self.assertTrue(data["truncated"])
        self.assertEqual([row["name"] for row in data["recent"]], ["open"])
        self.assertIn("counts are partial", control.as_text(data))

    def test_gallery_counts(self):
        items = self.home / "gallery" / "items"
        items.mkdir(parents=True)
        (items / "1.json").write_text(json.dumps({"file": "1.png", "source": "cloud", "seen": None}))
        (items / "2.json").write_text(json.dumps({"file": "", "source": "local", "seen": 1}))
        (items / "3.json").write_text("broken")
        self.assertEqual(control.snapshot(now=NOW)["gallery"], {
            "cards": 2, "pictures": 1, "unseen": 1, "cloudPictures": 1, "unreadable": 1, "truncated": False})

    def test_geometry(self):
        path = self.home / "geometry.json"
        path.write_text(json.dumps({"pages": [
            {"overflowPx": 4, "brokenImages": 1, "smallControls": 2, "clippedControls": -1},
            {"overflowPx": 9, "brokenImages": 0, "smallControls": 3}]}))
        self.assertEqual(control.snapshot(path, NOW)["geometry"], {
            "pages": 2, "truncated": False, "maxOverflowPx": 9, "brokenImages": 1, "smallControls": 5,
            "clippedControls": None})
        for bad in ("nope", "[]", '{"pages": 3}'):
            path.write_text(bad)
            self.assertIsNone(control.snapshot(path, NOW)["geometry"]["pages"], bad)

    def test_out_writes_both_files_and_leaves_no_temporaries(self):
        self.job("a")
        out = self.home / "page"
        self.assertEqual(control.main(["--out", str(out)]), 0)
        self.assertEqual(sorted(p.name for p in out.iterdir()), ["index.html", "snapshot.json"])
        self.assertIn("jobs", json.loads((out / "snapshot.json").read_text()))
        self.assertNotIn('http-equiv="refresh"', (out / "index.html").read_text())

    def test_watch_refreshes_until_interrupted(self):
        out = self.home / "page"
        with mock.patch.object(control.time, "sleep", side_effect=[None, KeyboardInterrupt]) as sleep:
            self.assertEqual(control.main(["--out", str(out), "--watch", "5"]), 0)
        self.assertEqual(sleep.call_count, 2)
        self.assertIn('content="5"', (out / "index.html").read_text())

    def test_out_never_overwrites_geometry(self):
        out = self.home / "page"
        out.mkdir()
        text = '{"pages": []}'
        real = self.home / "geometry.json"
        real.write_text(text)
        (self.home / "page-alias").symlink_to(out)

        def refused(geometry, folder=out):
            with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit) as stop:
                control.main(["--out", str(folder), "--geometry", str(geometry)])
            self.assertEqual(stop.exception.code, 2, geometry)

        for name in ("snapshot.json", "index.html"):
            target = out / name
            target.write_text(text)
            refused(target)
            refused(target, self.home / "page-alias")
            refused(self.home / "page-alias" / name)
            link = self.home / f"link-{name}"
            link.symlink_to(target)
            refused(link)
            self.assertEqual(target.read_text(), text)
            target.unlink()
            refused(target)                      # not there yet: the first write would make it
            os.link(real, target)
            refused(real)                        # a hard link
            target.unlink()
            target.symlink_to(real)
            refused(target)                      # the link itself would be replaced
            refused(link)
            self.assertTrue(target.is_symlink())
            target.unlink()
        self.assertEqual(real.read_text(), text)
        self.assertEqual(control.main(["--out", str(out), "--geometry", str(real)]), 0)

    def test_usage_errors(self):
        for argv in (["--watch", "0"], ["--out", str(self.cloud / "page")]):
            with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit) as stop:
                control.main(argv)
            self.assertEqual(stop.exception.code, 2)


if __name__ == "__main__":
    unittest.main()
