import sys
import os
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "bin"))

from fcc_control import render


class TestRender(unittest.TestCase):

    def test_minimal_state(self):
        state = {"status": "running", "wave": 1, "jobs": {}}
        result = render(state)
        self.assertIn("Mission: running | Wave: 1", result)
        self.assertIn("Jobs: 0 total | 0 done", result)

    def test_jobs_with_status_and_id(self):
        state = {
            "status": "active",
            "wave": 3,
            "jobs": {
                "deploy": {"status": "done", "id": "j1"},
                "build": {"status": "running", "id": "j2"},
            },
        }
        result = render(state)
        self.assertIn("Mission: active | Wave: 3", result)
        self.assertIn("deploy: done id=j1", result)
        self.assertIn("build: running id=j2", result)

    def test_jobs_with_repairs(self):
        state = {
            "status": "recovering",
            "wave": 2,
            "jobs": {
                "worker": {"status": "failed", "repairs": 2},
            },
        }
        result = render(state)
        self.assertIn("worker: failed repairs=2", result)

    def test_pr_link_included(self):
        state = {
            "status": "pending",
            "wave": 1,
            "jobs": {},
            "pr": "https://github.com/org/repo/pull/42",
        }
        result = render(state)
        self.assertIn("PR: https://github.com/org/repo/pull/42", result)

    def test_no_pr_link_omitted(self):
        state = {
            "status": "pending",
            "wave": 1,
            "jobs": {},
        }
        result = render(state)
        self.assertNotIn("PR:", result)

    def test_compact_no_control_codes(self):
        state = {
            "status": "active",
            "wave": 5,
            "jobs": {
                "alpha": {"status": "done", "id": "a1", "repairs": 1},
                "beta": {"status": "running", "id": "b2"},
                "gamma": {"status": "failed"},
            },
        }
        result = render(state)
        # Should not contain ANSI escape codes
        self.assertNotIn("\033", result)
        self.assertNotIn("\x1b", result)

    def test_no_raw_notes_or_secrets(self):
        state = {
            "status": "active",
            "wave": 1,
            "jobs": {
                "secret_job": {"status": "done", "id": "s1"},
            },
            "pr": "https://github.com/org/repo/pull/1",
        }
        result = render(state)
        # Should not contain raw notes or task descriptions
        self.assertNotIn("note", result.lower())
        self.assertNotIn("task", result.lower())

    def test_returns_multiline_string(self):
        state = {"status": "ok", "wave": 0, "jobs": {}}
        result = render(state)
        self.assertIsInstance(result, str)
        self.assertIn("\n", result) or len(result.splitlines()) >= 2


if __name__ == "__main__":
    unittest.main()
