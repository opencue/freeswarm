"""Offline fixtures for the visual critic."""
import json
import os
import shutil
import struct
import subprocess
import sys
import tempfile
import zlib
from pathlib import Path
from unittest import TestCase, main
from unittest.mock import patch

BIN = Path(__file__).resolve().parents[1] / "bin"
sys.path.insert(0, str(BIN))
from fcc_turbo_critic import critique


def png(width, height=4, shade=0):
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 0, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress((b"\0" + bytes([shade]) * width) * height)) + chunk(b"IEND", b""))


def entry(phase, width=390, **values):
    return {"name": "home", "theme": "light", "width": width, "phase": phase, "overflowPx": 0,
            "brokenImages": 0, "smallControls": 0, "clippedControls": 0, **values}


class Critic(TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.shots = self.root / "fcc-shots"
        self.shots.mkdir()
        for phase in ("before", "after"):
            self.picture(phase).write_bytes(png(390))

    def picture(self, phase):
        return self.shots / f"home-light-{phase}-390.png"

    def run_critic(self, pages=None, **options):
        report = self.root / "report.json"
        report.write_text(json.dumps({"pages": [entry("before"), entry("after")] if pages is None else pages}))
        return critique(str(report), str(self.shots), **options)

    def kinds(self, result):
        return [f["kind"] for f in result["findings"]]

    def test_separate_visual_manifests(self):
        baseline = self.root / "geometry-before.json"
        baseline.write_text(json.dumps({"pages": [entry("before")]}))
        result = self.run_critic([entry("after")], before=baseline)
        self.assertEqual(result["verdict"], "pass")
        self.assertEqual(self.run_critic(before=baseline)["verdict"], "unknown")

    def test_pass_and_scaled_pictures(self):
        self.assertEqual(self.run_critic()["verdict"], "pass")
        self.picture("after").write_bytes(png(780))
        self.assertIsNone(self.run_critic()["nextRound"])

    def test_defects_and_regressions(self):
        result = self.run_critic([entry("before", smallControls=2),
                                  entry("after", overflowPx=12, clippedControls=1, brokenImages=1, smallControls=1)])
        self.assertEqual(result["verdict"], "fail")
        found = {f["kind"]: f for f in result["findings"]}
        self.assertEqual(set(found), {"overflow", "clipped_controls", "broken_images", "small_controls"})
        self.assertTrue(found["overflow"]["regression"])
        self.assertFalse(found["small_controls"]["regression"])
        self.assertTrue(all(f["viewport"] == 390 and f["repair"] for f in found.values()))

    def test_rounds_are_capped(self):
        pages = [entry("before"), entry("after", overflowPx=1)]
        self.assertEqual(self.run_critic(pages, round_number=2)["nextRound"], 3)
        self.assertIsNone(self.run_critic(pages, round_number=3)["nextRound"])
        for wrong in (0, 4):
            with self.assertRaises(ValueError):
                self.run_critic(pages, round_number=wrong)

    def test_missing_or_bad_measurements_are_unknown(self):
        for pages in ([], [entry("after")], [entry("before"), entry("after"), entry("after")],
                      [entry("before"), entry("after", overflowPx=-1)],
                      [entry("before"), entry("after", brokenImages=True)],
                      [entry("before"), entry("after"), entry("after", name="../x")],
                      [None], "no list"):
            self.assertEqual(self.run_critic(pages)["verdict"], "unknown", pages)

    def test_unreadable_report_is_unknown(self):
        report = self.root / "report.json"
        for text in ("{", "[" * 100000, '{"pages":[],"pages":[]}', " " * 300000):
            report.write_text(text)
            self.assertEqual(critique(str(report), str(self.shots))["verdict"], "unknown")
        report.unlink()
        os.mkfifo(report)
        self.assertEqual(critique(str(report), str(self.shots))["verdict"], "unknown")

    def test_untrusted_pictures_are_unknown(self):
        outside = self.root / "outside.png"
        outside.write_bytes(png(390))
        for data in (None, b"not a png", png(390)[:-5], png(400), png(390, 60000), outside):
            self.picture("after").unlink(missing_ok=True)
            if isinstance(data, Path):
                self.picture("after").symlink_to(data)
            elif data is not None:
                self.picture("after").write_bytes(data)
            result = self.run_critic()
            self.assertEqual((result["verdict"], self.kinds(result)), ("unknown", ["untrusted_picture"]))

    def test_picture_without_measurement_is_unknown(self):
        (self.shots / "home-dark-after-390.png").write_bytes(png(390))
        self.assertEqual(self.kinds(self.run_critic()), ["unmeasured_picture"])

    def test_missing_imagemagick_is_unknown(self):
        with patch("fcc_turbo_critic.shutil.which", return_value=None):
            self.assertEqual(self.kinds(self.run_critic(diff=True)), ["diff_unavailable"])

    def test_pixel_diff(self):
        if not (shutil.which("magick") or shutil.which("compare")):
            self.skipTest("no ImageMagick")
        self.assertEqual(self.run_critic(diff=True)["diffs"][0]["changedPixels"], 0)
        self.picture("after").write_bytes(png(390, shade=255))
        self.assertEqual(self.run_critic(diff=True)["diffs"][0]["changedPixels"], 390 * 4)
        self.picture("after").write_bytes(png(390, 8))
        self.assertNotIn("changedPixels", self.run_critic(diff=True)["diffs"][0])

    def test_cli(self):
        cli = [sys.executable, str(BIN / "fcc_turbo_critic.py")]
        self.assertEqual(subprocess.run(cli + ["--help"], capture_output=True).returncode, 0)
        self.run_critic([entry("before"), entry("after", overflowPx=3)])
        done = subprocess.run(cli + ["report.json"], cwd=self.root, capture_output=True, text=True)
        self.assertEqual((done.returncode, json.loads(done.stdout)["verdict"]), (1, "fail"))
        done = subprocess.run(cli + ["report.json", "--round", "4"], cwd=self.root, capture_output=True)
        self.assertEqual(done.returncode, 2)


if __name__ == "__main__":
    main()
