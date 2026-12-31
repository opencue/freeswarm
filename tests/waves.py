#!/usr/bin/env python3
"""Unit tests for fcc_waves.plan."""

import os
import sys
import unittest

# Import plan from sibling bin directory
sys.path.insert(0, os.path.join(os.path.dirname(__file__), '..', 'bin'))
from fcc_waves import plan  # noqa: E402


class TestPlan(unittest.TestCase):
    def test_basic_no_deps(self):
        """Jobs with no dependencies go in wave 1."""
        jobs = [
            {"name": "a", "task": "task a", "files": ["a.txt"]},
            {"name": "b", "task": "task b", "files": ["b.txt"]},
        ]
        waves = plan(jobs, 10)
        self.assertEqual(len(waves), 1)
        self.assertEqual([j["name"] for j in waves[0]], ["a", "b"])

    def test_basic_with_deps(self):
        """Jobs with dependencies form multiple waves."""
        jobs = [
            {"name": "a", "task": "task a", "files": ["a.txt"]},
            {"name": "b", "task": "task b", "files": ["b.txt"], "after": ["a"]},
            {"name": "c", "task": "task c", "files": ["c.txt"], "after": ["b"]},
        ]
        waves = plan(jobs, 10)
        self.assertEqual(len(waves), 3)
        self.assertEqual([j["name"] for j in waves[0]], ["a"])
        self.assertEqual([j["name"] for j in waves[1]], ["b"])
        self.assertEqual([j["name"] for j in waves[2]], ["c"])

    def test_multiple_independent_deps(self):
        """Multiple jobs depending on same job go in same wave."""
        jobs = [
            {"name": "a", "task": "task a", "files": ["a.txt"]},
            {"name": "b", "task": "task b", "files": ["b.txt"], "after": ["a"]},
            {"name": "c", "task": "task c", "files": ["c.txt"], "after": ["a"]},
        ]
        waves = plan(jobs, 10)
        self.assertEqual(len(waves), 2)
        self.assertEqual([j["name"] for j in waves[0]], ["a"])
        self.assertEqual(sorted(j["name"] for j in waves[1]), ["b", "c"])

    def test_limit_enforcement(self):
        """Waves respect the limit, splitting level groups."""
        jobs = [
            {"name": "a", "task": "task a", "files": ["a.txt"]},
            {"name": "b", "task": "task b", "files": ["b.txt"]},
            {"name": "c", "task": "task c", "files": ["c.txt"]},
            {"name": "d", "task": "task d", "files": ["d.txt"]},
        ]
        waves = plan(jobs, 2)
        self.assertEqual(len(waves), 2)
        self.assertEqual(len(waves[0]), 2)
        self.assertEqual(len(waves[1]), 2)

    def test_limit_with_deps(self):
        """Limit splits waves even with dependencies."""
        jobs = [
            {"name": "a", "task": "task a", "files": ["a.txt"]},
            {"name": "b", "task": "task b", "files": ["b.txt"]},
            {"name": "c", "task": "task c", "files": ["c.txt"], "after": ["a", "b"]},
            {"name": "d", "task": "task d", "files": ["d.txt"], "after": ["a", "b"]},
        ]
        waves = plan(jobs, 1)
        self.assertEqual(len(waves), 4)
        self.assertEqual([j["name"] for j in waves[0]], ["a"])
        self.assertEqual([j["name"] for j in waves[1]], ["b"])
        self.assertEqual([j["name"] for j in waves[2]], ["c"])
        self.assertEqual([j["name"] for j in waves[3]], ["d"])

    def test_stable_manifest_order(self):
        """Within each wave, jobs appear in original manifest order."""
        jobs = [
            {"name": "z", "task": "task z", "files": ["z.txt"]},
            {"name": "a", "task": "task a", "files": ["a.txt"]},
            {"name": "m", "task": "task m", "files": ["m.txt"]},
        ]
        waves = plan(jobs, 10)
        self.assertEqual([j["name"] for j in waves[0]], ["z", "a", "m"])

    def test_empty_jobs(self):
        """Empty jobs list returns empty waves."""
        waves = plan([], 5)
        self.assertEqual(waves, [])

    def test_invalid_limit_zero(self):
        """Limit 0 raises ValueError."""
        with self.assertRaises(ValueError):
            plan([], 0)

    def test_invalid_limit_negative(self):
        """Negative limit raises ValueError."""
        with self.assertRaises(ValueError):
            plan([], -1)

    def test_invalid_limit_too_large(self):
        """Limit > 16 raises ValueError."""
        with self.assertRaises(ValueError):
            plan([], 17)

    def test_invalid_limit_float(self):
        """Float limit raises ValueError."""
        with self.assertRaises(ValueError):
            plan([], 5.0)

    def test_invalid_limit_bool(self):
        """Boolean limit raises ValueError."""
        with self.assertRaises(ValueError):
            plan([], True)

    def test_invalid_jobs_not_list(self):
        """Non-list jobs raises ValueError."""
        with self.assertRaises(ValueError):
            plan("not a list", 5)

    def test_missing_name(self):
        """Missing name key raises ValueError."""
        with self.assertRaises(ValueError):
            plan([{"task": "t", "files": ["f.txt"]}], 5)

    def test_missing_task(self):
        """Missing task key raises ValueError."""
        with self.assertRaises(ValueError):
            plan([{"name": "a", "files": ["f.txt"]}], 5)

    def test_missing_files(self):
        """Missing files key raises ValueError."""
        with self.assertRaises(ValueError):
            plan([{"name": "a", "task": "t"}], 5)

    def test_files_not_list(self):
        """Files not a list raises ValueError."""
        with self.assertRaises(ValueError):
            plan([{"name": "a", "task": "t", "files": "f.txt"}], 5)

    def test_empty_files(self):
        """Empty files list raises ValueError."""
        with self.assertRaises(ValueError):
            plan([{"name": "a", "task": "t", "files": []}], 5)

    def test_task_not_string(self):
        """Non-string task raises ValueError."""
        with self.assertRaises(ValueError):
            plan([{"name": "a", "task": 123, "files": ["f.txt"]}], 5)

    def test_duplicate_names(self):
        """Duplicate job names raise ValueError."""
        with self.assertRaises(ValueError):
            plan([
                {"name": "a", "task": "t1", "files": ["f1.txt"]},
                {"name": "a", "task": "t2", "files": ["f2.txt"]},
            ], 5)

    def test_unsafe_name_leading_dash(self):
        """Name starting with dash raises ValueError."""
        with self.assertRaises(ValueError):
            plan([{"name": "-bad", "task": "t", "files": ["f.txt"]}], 5)

    def test_unsafe_name_dotdot(self):
        """Name '..' raises ValueError."""
        with self.assertRaises(ValueError):
            plan([{"name": "..", "task": "t", "files": ["f.txt"]}], 5)

    def test_unsafe_name_dot(self):
        """Name '.' raises ValueError."""
        with self.assertRaises(ValueError):
            plan([{"name": ".", "task": "t", "files": ["f.txt"]}], 5)

    def test_unsafe_name_git(self):
        """Name '.git' raises ValueError."""
        with self.assertRaises(ValueError):
            plan([{"name": ".git", "task": "t", "files": ["f.txt"]}], 5)

    def test_unsafe_name_space(self):
        """Name with space raises ValueError."""
        with self.assertRaises(ValueError):
            plan([{"name": "bad name", "task": "t", "files": ["f.txt"]}], 5)

    def test_unsafe_name_special_chars(self):
        """Name with special chars raises ValueError."""
        with self.assertRaises(ValueError):
            plan([{"name": "bad@name", "task": "t", "files": ["f.txt"]}], 5)

    def test_unsafe_path_absolute(self):
        """Absolute file path raises ValueError."""
        with self.assertRaises(ValueError):
            plan([{"name": "a", "task": "t", "files": ["/etc/passwd"]}], 5)

    def test_unsafe_path_dotdot(self):
        """File path with .. raises ValueError."""
        with self.assertRaises(ValueError):
            plan([{"name": "a", "task": "t", "files": ["../secret.txt"]}], 5)

    def test_unsafe_path_git(self):
        """File path with .git raises ValueError."""
        with self.assertRaises(ValueError):
            plan([{"name": "a", "task": "t", "files": [".git/config"]}], 5)

    def test_unsafe_path_leading_dash(self):
        """File path starting with dash raises ValueError."""
        with self.assertRaises(ValueError):
            plan([{"name": "a", "task": "t", "files": ["-bad.txt"]}], 5)

    def test_unsafe_path_space(self):
        """File path with space raises ValueError."""
        with self.assertRaises(ValueError):
            plan([{"name": "a", "task": "t", "files": ["bad name.txt"]}], 5)

    def test_unsafe_path_dot_component(self):
        """File path with '.' component raises ValueError."""
        with self.assertRaises(ValueError):
            plan([{"name": "a", "task": "t", "files": ["./file.txt"]}], 5)

    def test_overlapping_files(self):
        """Overlapping files across jobs raise ValueError."""
        with self.assertRaises(ValueError):
            plan([
                {"name": "a", "task": "t1", "files": ["shared.txt"]},
                {"name": "b", "task": "t2", "files": ["shared.txt"]},
            ], 5)

    def test_missing_dependency(self):
        """Missing dependency raises ValueError."""
        with self.assertRaises(ValueError):
            plan([
                {"name": "a", "task": "t", "files": ["a.txt"], "after": ["nonexistent"]},
            ], 5)

    def test_cycle_direct(self):
        """Direct cycle raises ValueError."""
        with self.assertRaises(ValueError):
            plan([
                {"name": "a", "task": "t1", "files": ["a.txt"], "after": ["b"]},
                {"name": "b", "task": "t2", "files": ["b.txt"], "after": ["a"]},
            ], 5)

    def test_cycle_indirect(self):
        """Indirect cycle raises ValueError."""
        with self.assertRaises(ValueError):
            plan([
                {"name": "a", "task": "t1", "files": ["a.txt"], "after": ["c"]},
                {"name": "b", "task": "t2", "files": ["b.txt"], "after": ["a"]},
                {"name": "c", "task": "t3", "files": ["c.txt"], "after": ["b"]},
            ], 5)

    def test_unsafe_dependency_name(self):
        """Unsafe dependency name raises ValueError."""
        with self.assertRaises(ValueError):
            plan([
                {"name": "a", "task": "t", "files": ["a.txt"], "after": ["-bad"]},
            ], 5)

    def test_secret_in_task(self):
        """Secret in task raises ValueError."""
        with self.assertRaises(ValueError):
            plan([
                {"name": "a", "task": "Bearer secret123", "files": ["a.txt"]},
            ], 5)

    def test_secret_api_key_in_task(self):
        """API key in task raises ValueError."""
        with self.assertRaises(ValueError):
            plan([
                {"name": "a", "task": "api_key=sk-1234567890", "files": ["a.txt"]},
            ], 5)

    def test_complex_dag(self):
        """Complex DAG with multiple levels and branches."""
        jobs = [
            {"name": "a", "task": "a", "files": ["a.txt"]},
            {"name": "b", "task": "b", "files": ["b.txt"]},
            {"name": "c", "task": "c", "files": ["c.txt"], "after": ["a"]},
            {"name": "d", "task": "d", "files": ["d.txt"], "after": ["a", "b"]},
            {"name": "e", "task": "e", "files": ["e.txt"], "after": ["c", "d"]},
            {"name": "f", "task": "f", "files": ["f.txt"], "after": ["b"]},
        ]
        waves = plan(jobs, 10)
        # Level 0: a, b (manifest order)
        # Level 1: c, f, d (c after a, f after b, d after a,b - all level 1)
        # Level 2: e (after c,d)
        self.assertEqual(len(waves), 3)
        self.assertEqual([j["name"] for j in waves[0]], ["a", "b"])
        self.assertEqual([j["name"] for j in waves[1]], ["c", "d", "f"])
        self.assertEqual([j["name"] for j in waves[2]], ["e"])

    def test_valid_names_with_underscore_dot_dash(self):
        """Names with underscore, dot, dash are valid."""
        jobs = [
            {"name": "a_b", "task": "t", "files": ["a.txt"]},
            {"name": "a.b", "task": "t", "files": ["b.txt"]},
            {"name": "a-b", "task": "t", "files": ["c.txt"]},
        ]
        waves = plan(jobs, 10)
        self.assertEqual(len(waves), 1)
        self.assertEqual(len(waves[0]), 3)

    def test_valid_paths_with_subdirs(self):
        """Paths with subdirectories are valid."""
        jobs = [
            {"name": "a", "task": "t", "files": ["src/main.py", "tests/test.py"]},
        ]
        waves = plan(jobs, 10)
        self.assertEqual(len(waves), 1)

    def test_returns_original_job_dicts(self):
        """Waves contain the original job dicts, not copies."""
        job = {"name": "a", "task": "t", "files": ["a.txt"], "extra": "data"}
        waves = plan([job], 10)
        self.assertIs(waves[0][0], job)


if __name__ == "__main__":
    unittest.main()
