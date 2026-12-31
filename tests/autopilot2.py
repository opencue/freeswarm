#!/usr/bin/env python3
"""Offline autopilot fixtures: only temporary files, never a worker or account."""
import copy
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

BIN = Path(__file__).resolve().parents[1]/"bin"
sys.path.insert(0, str(BIN))
from fcc_autopilot2 import compose
from fcc_waves import plan

SPEC = dict(goal="Add the menu", paths=["src/ui/Menu.tsx", "api/menu.py", "docs/menu.md"],
            constraints=dict(tests=["npm test -- menu"], rules=["No new dependency"]))
FREE = dict(slots=3, reason="ok", quota={})
CLEAR = dict(changed=[], busy=[])


def approved(spec):
    spec = copy.deepcopy(spec)
    spec["approval"] = dict(by="Owner", digest=compose(spec)["digest"])
    return spec


def stages(result):
    return {s["id"]: s for s in result["stages"]}


class Autopilot(unittest.TestCase):
    def test_nothing_is_ready_without_approval_and_snapshots(self):
        result = compose(SPEC)
        self.assertEqual(result["status"], "blocked")
        self.assertEqual({s["status"] for s in result["stages"]}, {"blocked"})
        self.assertEqual([b["id"] for b in result["blocked"]], [s["id"] for s in result["stages"]])
        self.assertEqual(result["automatic"], dict(approve=False, launch=False, merge=False))
        for spec, capacity, claims, gate in (
                (SPEC, FREE, CLEAR, "approval"), (approved(SPEC), None, CLEAR, "capacity"),
                (approved(SPEC), dict(slots=0, reason="memory"), CLEAR, "capacity"),
                (approved(SPEC), FREE, None, "claims")):
            result = compose(spec, capacity, claims)
            self.assertEqual(result["status"], "blocked")
            self.assertEqual(stages(result)["job:design"]["blocked_by"], ["gate:"+gate])

    def test_only_the_first_wave_becomes_ready(self):
        result = compose(approved(SPEC), FREE, CLEAR)
        self.assertEqual(result["status"], "ready")
        self.assertEqual(result["waves"], [["backend", "design"], ["docs"]])
        rows = stages(result)
        self.assertEqual({n for n, s in rows.items() if s["status"] == "ready"}, {"job:backend", "job:design"})
        self.assertEqual({n for n, s in rows.items() if s["status"] == "passed"},
                         {"gate:approval", "gate:capacity", "gate:claims"})
        self.assertEqual(rows["job:docs"]["blocked_by"], ["job:backend", "job:design"])
        chain = ["gate:remote-tests", "gate:visual-proof", "gate:draft", "gate:gx-review", "human:merge"]
        self.assertEqual(result["order"][-5:], chain)
        for before, name in zip(chain, chain[1:]):
            self.assertEqual(rows[name]["after"], [before])
        self.assertEqual(rows[chain[0]]["after"], ["job:backend", "job:design", "job:docs"])
        self.assertEqual([s["drafts"] for s in rows.values() if "drafts" in s], [1])

    def test_manifest_is_what_missions_accept(self):
        manifest = compose(SPEC)["manifest"]
        self.assertEqual(set(manifest), {"jobs"})
        for job in manifest["jobs"]:
            self.assertEqual(set(job), {"name", "task", "files", "after"})
            self.assertIn("No new dependency", job["task"])
        self.assertTrue(plan(manifest["jobs"], 4))

    def test_any_change_voids_the_approval(self):
        for change in (dict(goal="Other"), dict(paths=SPEC["paths"][:2]),
                       dict(constraints=dict(SPEC["constraints"], limit=2)),
                       dict(constraints=dict(SPEC["constraints"], tests=["true"])),
                       dict(constraints=dict(SPEC["constraints"], rules=[]))):
            result = compose(dict(approved(SPEC), **change), FREE, CLEAR)
            self.assertEqual(result["status"], "blocked")
            self.assertIn("changed since", stages(result)["gate:approval"]["reason"])
        self.assertEqual(compose(approved(SPEC), FREE, CLEAR)["digest"], compose(SPEC)["digest"])

    def test_capacity_narrows_waves_but_never_widens_them(self):
        paths = [f"src/{c}.py" for c in "abc"]
        spec = dict(SPEC, paths=paths, roles={p[4]: dict(files=[p]) for p in paths})
        self.assertEqual(compose(spec, dict(slots=1, reason="ok"))["waves"], [["a"], ["b"], ["c"]])
        spec["constraints"] = dict(limit=2)
        self.assertEqual(compose(spec, dict(slots=9, reason="ok"))["waves"], [["a", "b"], ["c"]])

    def test_roles_and_dependencies(self):
        spec = dict(SPEC, roles=dict(ui=dict(files=[SPEC["paths"][0]], after=["api"], task="Draw it"),
                                     api=dict(files=[SPEC["paths"][1]]),
                                     text=dict(files=[SPEC["paths"][2]], after=["ui", "api"])))
        result = compose(spec)
        self.assertEqual(result["waves"], [["api"], ["ui"], ["text"]])
        self.assertEqual(stages(result)["job:text"]["after"], ["job:ui", "job:api"])
        for change in (dict(api=dict(files=["api/other.py"])), dict(api=dict(files=["api/menu.py"], after=["ui"])),
                       dict(api=dict(files=["api/menu.py"], after=["ghost"])),
                       dict(api=dict(files=[SPEC["paths"][0]])), dict(extra=dict(files=["src/extra.py"])),
                       dict(api=dict(files=["api/menu.py"], approve=True))):
            with self.subTest(change), self.assertRaises(ValueError):
                compose(dict(spec, roles=dict(spec["roles"], **change)))

    def test_claims_block(self):
        for claims in (dict(changed=["api/menu.py"], busy=[]), dict(changed=[], busy=["api"]),
                       dict(changed=[], busy=["."]), dict(changed=[], busy=["API/Menu.py"])):
            result = compose(approved(SPEC), FREE, claims)
            self.assertEqual(result["status"], "blocked")
            self.assertIn("backend", [hit["job"] for hit in stages(result)["gate:claims"]["conflicts"]])
        self.assertEqual(compose(approved(SPEC), FREE, dict(changed=["api2/x"], busy=[]))["status"], "ready")

    def test_visual_proof(self):
        def gated(path, **constraints):
            return "gate:visual-proof" in stages(compose(dict(goal="g", paths=[path], constraints=constraints)))
        for path in ("a/B.tsx", "a/B.svelte", "docs/index.html", "a/B.SCSS"):
            self.assertTrue(gated(path), path)
        self.assertFalse(gated("api/menu.py"))
        self.assertTrue(gated("api/menu.py", ui=True))
        with self.assertRaises(ValueError):
            gated("a/B.tsx", ui=False)

    def test_missing_test_command_is_named(self):
        gate = stages(compose(dict(goal="g", paths=["a.py"])))["gate:remote-tests"]
        self.assertIn("no remote test command", gate["reason"])

    def test_invalid_input(self):
        for change in (dict(goal=""), dict(goal=None), dict(goal="password=hunter2"), dict(paths=[]), dict(paths="a.py"),
                       dict(paths=[1]), dict(paths=["../a.py"]), dict(paths=["/a.py"]), dict(paths=["src/*.py"]),
                       dict(paths=["src/a.py", "src/A.py"]), dict(paths=["a.py", "a.py"]), dict(roles={}),
                       dict(merge=True), dict(constraints=[]), dict(constraints=dict(limit=0)),
                       dict(constraints=dict(limit=True)), dict(constraints=dict(tests=["TOKEN=abc npm test"])),
                       dict(constraints=dict(rules=["a\nb"])), dict(constraints=dict(ui=1)),
                       dict(constraints=dict(merge=True)), dict(approval=True), dict(approval=dict(by="x", digest="y"))):
            with self.subTest(change), self.assertRaises(ValueError):
                compose(dict(SPEC, **change))
        for capacity in ([], {}, dict(slots=-1, reason="ok"), dict(slots=True, reason="ok"), dict(slots=2, reason="load"),
                         dict(slots=0, reason="ok")):
            with self.subTest(capacity), self.assertRaises(ValueError):
                compose(SPEC, capacity)
        for claims in ([], {}, dict(changed=[]), dict(changed="a", busy=[]), dict(changed=[], busy=["/repo/api"]),
                       dict(changed=[], busy=["api/*"]), dict(changed=[], busy=["x/../api"]),
                       dict(changed=[], busy=["./api"]), dict(changed=["api//menu.py"], busy=[]),
                       dict(changed=[], busy=["api/./menu.py"]), dict(changed=[], busy=["api/"]),
                       dict(changed=[], busy=["api/."]), dict(changed=["api\\menu.py"], busy=[])):
            with self.subTest(claims), self.assertRaises(ValueError):
                compose(SPEC, None, claims)

    def test_input_is_untouched_and_no_process_starts(self):
        spec = approved(SPEC)
        kept = copy.deepcopy(spec)
        with patch("subprocess.Popen", side_effect=AssertionError), patch("os.system", side_effect=AssertionError):
            compose(spec, FREE, CLEAR)
        self.assertEqual(spec, kept)

    def test_cli(self):
        def run(*args, text=""):
            return subprocess.run([sys.executable, "-I", str(BIN/"fcc_autopilot2.py"), *args], input=text,
                                  capture_output=True, text=True, cwd=temp, env={})
        with tempfile.TemporaryDirectory() as temp:
            self.assertIn("--claims", run("--help").stdout)
            for name, data in (("spec", approved(SPEC)), ("capacity", FREE), ("claims", CLEAR), ("null", None)):
                (Path(temp)/name).write_text(json.dumps(data))
            result = run("spec", "--capacity", "capacity", "--claims", "claims")
            self.assertEqual((result.returncode, json.loads(result.stdout)["status"]), (0, "ready"))
            blocked = run("-", text=json.dumps(SPEC))
            self.assertEqual((blocked.returncode, json.loads(blocked.stdout)["status"]), (0, "blocked"))
            for args, text in ((["-"], "{"), (["-"], "null"), (["-"], '{"goal":"a","goal":"b","paths":["a.py"]}'),
                               (["-"], "["*100000), (["-"], " "*(1 << 20)+"{}"), (["missing"], ""),
                               (["spec", "--claims", "null"], ""), (["-", "--claims", "-"], "{}")):
                bad = run(*args, text=text)
                self.assertEqual((bad.returncode, bad.stdout), (2, ""), bad.stderr)
                self.assertNotIn("Traceback", bad.stderr)
            self.assertEqual({p.name for p in Path(temp).iterdir()}, {"spec", "capacity", "claims", "null"})


if __name__ == "__main__":
    unittest.main()
