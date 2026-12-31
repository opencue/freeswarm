#!/usr/bin/env python3
import sys
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]/"bin"))
from fcc_capacity import choose
from fcc_conflicts import predict
from fcc_lessons import recommend
from fcc_visual import visual


class Tools(unittest.TestCase):
    def test_capacity(self):
        self.assertEqual(choose(4, {}, 0, {})["reason"], "unavailable")
        stats = dict(cpus=2, load_1m=4.8, available_mb=4100, quota={"codex": 1})
        self.assertEqual(choose(8, stats, 2, {}), dict(slots=4, reason="ok", quota={"codex": 1}))
        self.assertEqual(choose(8, stats, 6, {})["slots"], 0)
        self.assertEqual(choose(8, stats, 1, {"FCC_MAX_LOAD_PER_CPU": "2.3"})["slots"], 0)
        stats.update(available_mb=12)
        self.assertEqual(choose(8, stats, 1, {})["slots"], 0)
        self.assertEqual(choose(8, stats, 1, {"FCC_MIN_FREE_MB": "0"})["slots"], 5)

    def test_prediction(self):
        jobs = [dict(name="a", files=["src/a.ts"]), dict(name="b", files=["src/A.ts"])]
        self.assertEqual(predict(jobs, ["src", "src2"], ["src/a.ts"]), [
            ("a", "src/a.ts", "base"), ("a", "src/a.ts", "case"), ("a", "src/a.ts", "writer"),
            ("b", "src/A.ts", "base"), ("b", "src/A.ts", "case"), ("b", "src/A.ts", "writer")])
        self.assertEqual(predict(jobs[:1], ["SRC/A.ts"], []), [("a", "src/a.ts", "base")])
        self.assertFalse(predict(jobs[:1], ["src2"], []))
        jobs[1]["files"] = ["src/A.ts/helper.ts"]
        self.assertEqual(len(predict(jobs, [], [])), 2)

    def test_lessons(self):
        item = dict(status="blocked", jobs={"sensitive": {"repairs": 2}, "b": {"repairs": 1}})
        self.assertEqual(recommend([None, {}, item]), [])
        advice = recommend([item, dict(item), {"status":"recovery","jobs":{}}])
        self.assertEqual(len(advice), 2)
        self.assertNotIn("sensitive", str(advice))
        self.assertTrue(all("2" in line for line in advice))

    @patch("fcc_visual.subprocess.run")
    def test_visual(self, run):
        for url in ("file:///etc", "https://localhost.evil", "http://user@localhost",
                    "https://localhost/?token=x", "http://evil\\@localhost"):
            with self.assertRaises(ValueError):
                visual(url)
        run.assert_not_called()
        visual("https://web.localhost:3010/preview")
        script = run.call_args.kwargs["input"]
        self.assertIn("375", script)
        self.assertIn("1440", script)
        self.assertIn("clearDeviceMetricsOverride", script)


if __name__ == "__main__":
    unittest.main()
