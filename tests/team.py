#!/usr/bin/env python3
import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]/"bin"))
import fcc_queue as queue
import fcc_visual
from fcc_team import direct, scores
from fcc_quality import context
from fcc_living import verify


class Team(unittest.TestCase):
    def test_direct(self):
        paths = ["src/ui/Menu.tsx", "api/index.ts", "docs/index.md", "src/Menu.test.tsx"]
        jobs = direct("one goal", paths)["jobs"]
        self.assertEqual(sorted(p for j in jobs for p in j["files"]), sorted(paths))
        self.assertEqual({j["name"] for j in jobs}, {"backend", "design", "docs", "test"})
        self.assertEqual(jobs[-1]["after"], ["backend", "design"])
        with self.assertRaises(ValueError):
            direct("goal", ["../out"])

    def test_metrics(self):
        sample = dict(role="backend", repairs=1, seconds=4, tokens=50, status="done")
        report = scores({"a":sample, "b":dict(sample, status="blocked"), "c":{"status":"queued"}})
        self.assertEqual(report["backend"], dict(count=2, success=50, repairs=2, seconds=8,
                                                tokens=100, cost_usd=None))

    def test_dedup(self):
        with self.assertRaises(ValueError):
            context({str(i):str(i)*510 for i in range(5)}, required=True)
        text = context({"a":"contract", "b":"contract", "c":"password=123"})
        self.assertEqual(json.loads(text.splitlines()[-1]), [[["a", "b"], "contract"]])

    @patch("fcc_visual.subprocess.run")
    def test_design(self, run):
        run.return_value.stdout = "\n".join("FCC_VIEW "+json.dumps(dict(
            width=w, viewport=w, overflow=15, broken=0, small=0, path="private"))
            for w in [375,1440])
        task = fcc_visual.design("http://localhost/before", "http://localhost/after")
        self.assertNotIn("private", task)
        self.assertIn("375", task)
        self.assertEqual(run.call_count, 2)
        run.return_value.stdout = ""
        with self.assertRaises(ValueError):
            fcc_visual.visual("http://localhost", measure=True)

    @patch("fcc_living.subprocess.check_output")
    def test_wrong_draft(self, gh):
        data = dict(status="published", session="s", repo="r", base="main", origin="o",
                    branch="swarm/a", tip="a"*40, pr="https://github.com/o/r/pull/42")
        gh.return_value = '{"state":"CLOSED"}'
        with self.assertRaises(ValueError):
            verify(data, data)
        with self.assertRaises(ValueError):
            verify(data, dict(data, session="other"))
        gh.assert_called_once()

    @patch("fcc_queue.subprocess.run")
    def test_queue(self, launch):
        with tempfile.TemporaryDirectory() as temp:
            folder = queue.queue(Path(temp), "session")
            for priority in [0, 9, 3]:
                queue.enqueue(folder, str(priority), {}, priority, {})
            with self.assertRaises(FileExistsError):
                queue.enqueue(folder, "0", {}, 5, {})
            with self.assertRaises(SystemExit) as busy:
                queue.drain(folder, "cmd", lambda: {"slots":0})
            self.assertEqual(busy.exception.code, 75)
            launch.assert_not_called()
            launch.return_value.returncode = 0
            queue.drain(folder, "cmd", lambda: {"slots":1})
            self.assertEqual([call.args[0][3] for call in launch.call_args_list], ["9","3","0"])
            self.assertFalse(queue.entries(folder))


if __name__ == "__main__":
    unittest.main()
