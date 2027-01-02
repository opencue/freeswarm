#!/usr/bin/env python3
"""Offline tests for fcc_turbo_matrix: the dispatcher is a fake, no command of a manifest ever runs."""
import json
import os
import signal
import subprocess
import sys
import tempfile
import time
import tracemalloc
import unittest
from pathlib import Path
from unittest import mock

BIN = Path(__file__).resolve().parent.parent / "bin"
sys.path.insert(0, str(BIN))
import fcc_turbo_matrix as matrix  # noqa: E402

SHA = "0123456789ab"
# It notes its exact arguments and when it ran, then answers as answers.json says: [exit, stderr, seconds].
FAKE = """#!/usr/bin/env python3
import json, os, sys, time, signal
from pathlib import Path
here = Path(__file__).parent
def note(kind):
    with open(here / "calls", "a") as f:
        f.write(json.dumps([kind, sys.argv[1:]]) + "\\n")
def term(*_):
    note("term"); sys.exit(143)
signal.signal(signal.SIGTERM, term)
note("start")
code, notes, seconds = json.loads((here / "answers.json").read_text()).get(sys.argv[-1], [0, None, 0])
time.sleep(seconds)
print("output of", sys.argv[-1])
act = here / ("act-" + sys.argv[-1].replace(" ", "-"))
if act.exists():
    exec(act.read_text())
print(f"[fcc-cloud] SHA exit={code} (1 s in the cloud, test 1)" if notes is None else notes, file=sys.stderr)
note("end")
sys.exit(code)
""".replace("SHA", SHA)


def entry(name, after=(), **more):
    return {"name": name, "command": "run " + name, "paths": ["src/" + name], "after": list(after), **more}


def tests_of(*entries):
    return matrix.parse(json.dumps({"tests": entries}))


class Parse(unittest.TestCase):
    def test_invocation_symlink_cannot_supply_imports(self):
        with tempfile.TemporaryDirectory() as tmp:
            link = Path(tmp) / "matrix"
            link.symlink_to(BIN / "fcc_turbo_matrix.py")
            (link.parent / "fcc_quality.py").write_text("raise SystemExit(42)")
            self.assertEqual(subprocess.run([sys.executable, link, "--help"], stdout=subprocess.DEVNULL).returncode, 0)

    def test_example_is_valid_and_complete(self):
        tests = matrix.parse(json.dumps(matrix.EXAMPLE))
        self.assertEqual(set(tests), {"unit", "api", "database", "build", "type", "e2e-chromium", "e2e-firefox",
                                      "e2e-webkit", "accessibility"})
        self.assertEqual(set(matrix.select(tests)[0]), set(tests))

    def test_wrong_input_is_refused(self):
        good = entry("a")
        for bad in (
            [], {}, {"tests": []}, {"tests": [good], "more": 1}, {"tests": [1]}, {"tests": [good, good]},
            {"tests": [{"name": "a", "command": "x"}]},
            *({"tests": [{**good, **change}]} for change in (
                {"extra": 1}, {"name": "../a"}, {"name": "-a"}, {"name": 1}, {"name": "a\n"}, {"command": ""}, {"command": " "},
                {"command": "--day 9"}, {"command": ["ls"]}, {"command": "a\0b"}, {"command": "\ud800"}, {"command": "x" * 65001},
                {"paths": []}, {"paths": "src"}, {"paths": ["/etc"]}, {"paths": ["../x"]}, {"paths": ["./x"]}, {"paths": [""]},
                {"paths": [1]}, {"after": ["b"]}, {"after": "a"}, {"after": [[]]}, {"after": ["a"]}, {"required": "no"})),
            {"tests": [entry("a", ["b"]), entry("b", ["a"])]},
        ):
            with self.subTest(bad=str(bad)[:100]), self.assertRaises(ValueError):
                matrix.parse(json.dumps(bad))
        for text in ("", "{", '{"tests": [], "tests": ' + json.dumps([good]) + "}"):
            with self.subTest(text=text), self.assertRaises(ValueError):
                matrix.parse(text)

    def test_secret_is_refused_and_not_repeated(self):
        with self.assertRaises(ValueError) as caught:
            tests_of({**entry("a"), "command": "API_KEY=hunter2 test"})
        self.assertNotIn("hunter2", str(caught.exception))


class Select(unittest.TestCase):
    def test_patterns(self):
        for pattern, path, expected in (
            ("src", "src/a/b.ts", True), ("src", "src2/a.ts", False), ("src/a.ts", "src/a.ts", True),
            ("src/*.ts", "src/a.ts", True), ("src/**/*.ts", "src/a.ts", True), ("src/**/*.ts", "src/x/y/a.ts", True),
            ("**/a.ts", "a.ts", True), ("**/a.ts", "x/a.ts", True), ("**/a.ts", "xa.ts", False), ("**", "x/y", True),
            ("app/[id]/p.tsx", "app/[id]/p.tsx", True), ("a?c", "abc", True), ("a.c", "abc", False), ("*.sql", "a.sqlx", False),
        ):
            with self.subTest(pattern=pattern, path=path):
                self.assertEqual(matrix._matches(pattern, path), expected)

    def test_many_wildcards_take_no_time(self):
        code = "import sys; sys.path.insert(0, sys.argv[1]); import fcc_turbo_matrix as m; print(m._matches('**/*a' * 12 + 'b', 'a/' * 60))"
        done = subprocess.run([sys.executable, "-c", code, str(BIN)], capture_output=True, text=True, timeout=10)
        self.assertEqual(done.stdout, "False\n")

    def test_changed_takes_dependencies_along(self):
        tests = tests_of(entry("a", required=False), entry("b", ["a"]), entry("c", ["b"]), entry("d"))
        chosen, uncovered = matrix.select(tests, ["src/c/x", "README.md"])
        self.assertEqual(list(chosen), ["a", "b", "c"])
        self.assertEqual(chosen["c"], "changed: src/c/x")
        self.assertEqual(uncovered, ["README.md"])
        self.assertEqual(matrix.select(tests, []), ({}, []))

    def test_final_takes_required_and_their_dependencies(self):
        tests = tests_of(entry("a", required=False), entry("b", ["a"]), entry("c", required=False))
        self.assertEqual(list(matrix.select(tests)[0]), ["a", "b"])

    def test_changed_path_that_could_match_nothing_is_refused(self):
        for path in ("/src/a", "../a", "./src/a", "", "src//a"):
            with self.subTest(path=path), self.assertRaises(ValueError):
                matrix.select(tests_of(entry("a")), [path])


class Judge(unittest.TestCase):
    def test_only_a_matching_line_of_the_dispatcher_counts(self):
        line = f"[fcc-cloud] {SHA} exit=%d (3 s in the cloud)\n"
        for code, notes, expected in (
            (0, line % 0, "passed"), (1, line % 1, "failed"), (75, line % 75, "failed"), (75, "", "no-place"),
            (96, "", "no-result"), (0, "", "unknown"), (1, "", "unknown"), (0, line % 1, "unknown"), (1, line % 0, "unknown"),
            (96, line % 0, "unknown"), (0, line % 0 * 2, "unknown"), (0, "x " + line % 0, "unknown"), (-9, "", "unknown"),
        ):
            with self.subTest(code=code, notes=notes):
                self.assertEqual(matrix.judge(code, notes)[0], expected)


class Cli(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.tmp = Path(folder.name).resolve()
        self.root = self.tmp / "repo with space"
        self.root.mkdir()
        self.git("init", "-q")
        self.head = self.commit()
        (self.tmp / "logs").mkdir()
        # The real program next to a fake fcc-worker: the way it finds its dispatcher is tested too.
        for name in ("fcc_turbo_matrix.py", "fcc_quality.py"):
            (self.tmp / name).write_bytes((BIN / name).read_bytes())
        (self.tmp / "fcc-worker").write_text(FAKE.replace(SHA, self.head[:12]))
        (self.tmp / "fcc-worker").chmod(0o755)
        self.manifest = self.tmp / "matrix.json"
        self.answers()

    def git_environment(self):
        env = {key: value for key, value in os.environ.items() if not key.startswith("GIT_")}
        env.update(GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_SYSTEM=os.devnull)
        return env

    def git(self, *args):
        return subprocess.run(["git", "-C", str(self.root), "-c", "user.name=t", "-c", "user.email=t@localhost", *args],
                              env=self.git_environment(), capture_output=True, text=True, check=True).stdout.strip()

    def commit(self):
        self.git("commit", "-q", "--allow-empty", "-m", "x")
        return self.git("rev-parse", "HEAD")

    def answers(self, **answers):
        (self.tmp / "answers.json").write_text(json.dumps({"run " + name: answer for name, answer in answers.items()}))

    def command(self, *args):
        return [sys.executable, str(self.tmp / "fcc_turbo_matrix.py"), str(self.manifest), "-d", str(self.root), *args]

    def environment(self, **more):
        # The fake worker also commits to the throwaway repo. Keep it independent
        # of the cloud host's signing helper, just like the setup commit.
        env = self.git_environment()
        env.pop("FCC_TEST_DOOR", None)
        return {**env, "TMPDIR": str(self.tmp / "logs"), **more}

    def go(self, entries, *args, stdin=b"", env=None):
        self.write(entries)
        done = subprocess.run(self.command(*args), input=stdin, capture_output=True, env=self.environment(**(env or {})), timeout=60)
        report = json.loads(done.stdout) if done.stdout else None
        return done.returncode, report, done.stderr.decode()

    def write(self, entries):
        self.manifest.write_text(json.dumps({"tests": entries}))
        self.manifest.chmod(0o600)

    def calls(self, kind="start"):
        path = self.tmp / "calls"
        lines = [json.loads(line) for line in path.read_text().splitlines()] if path.exists() else []
        return [args for got, args in lines if got == kind]

    def statuses(self, report):
        return {test["name"]: test["status"] for test in report["tests"]}

    def test_plan_is_the_default_and_starts_nothing(self):
        code, report, _ = self.go([entry("a"), entry("b")], "--changed", "src/b")
        self.assertEqual((code, report["mode"], [test["name"] for test in report["tests"]]), (0, "plan", ["b"]))
        self.assertEqual(report["tests"][0]["argv"], [str(self.tmp / "fcc-worker"), "test", "-d", str(self.root), "run b"])
        self.assertEqual(self.calls(), [])

    def test_run_forwards_the_exact_command_and_never_runs_it(self):
        mark = self.tmp / "ran-here"
        command = f"touch '{mark}'; echo \"$HOME\" $(touch {mark}) *\n # ünï"
        code, report, _ = self.go([{**entry("a"), "command": command}], "--final", "--run")
        self.assertEqual((code, report["exit"], self.statuses(report)), (0, 0, {"a": "passed"}))
        self.assertEqual(self.calls(), [["test", "-d", str(self.root), command]])
        self.assertFalse(mark.exists())
        self.assertIn("output of touch", (Path(report["logs"]) / "a.out").read_text())

    def test_a_failure_blocks_what_waits_and_nothing_else(self):
        self.answers(a=[1, None, 0])
        code, report, _ = self.go([entry("c", ["b"]), entry("b", ["a"]), entry("a"), entry("d")], "--final", "--run", "-j", "1")
        self.assertEqual(code, 1)
        self.assertEqual(self.statuses(report), {"a": "failed", "b": "blocked", "c": "blocked", "d": "passed"})

    def test_without_a_trustworthy_answer_nothing_new_starts(self):
        for answer, status, expected in (([75, "no place", 0], "no-place", 75), ([96, "no result", 0], "no-result", 96),
                                         ([0, "looks good", 0], "unknown", 96), ([7, "", 0], "unknown", 96)):
            with self.subTest(status=status, answer=answer):
                (self.tmp / "calls").unlink(missing_ok=True)
                self.answers(a=answer)
                code, report, _ = self.go([entry("a"), entry("b", ["a"]), entry("c")], "--final", "--run", "-j", "1")
                self.assertEqual(code, expected)
                self.assertEqual(self.statuses(report), {"a": status, "b": "blocked", "c": "not-started"})
                self.assertEqual(len(self.calls()), 1)

    def test_missing_dispatcher_is_no_result(self):
        (self.tmp / "fcc-worker").unlink()
        code, report, _ = self.go([entry("a"), entry("b")], "--final", "--run")
        self.assertEqual((code, self.statuses(report)), (96, {"a": "unknown", "b": "not-started"}))

    def test_parallel_up_to_the_bound_and_dependencies_first(self):
        self.answers(**{name: [0, None, .5] for name in "abcd"})
        code, _, _ = self.go([entry("e", list("abcd")), *map(entry, "abcd")], "--final", "--run", "-j", "2")
        self.assertEqual(code, 0)
        now = most = 0
        order = [json.loads(line) for line in (self.tmp / "calls").read_text().splitlines()]
        for kind, _args in order:
            now += 1 if kind == "start" else -1
            most = max(most, now)
        self.assertEqual(most, 2)
        self.assertEqual([args[-1] for _, args in order[-2:]], ["run e", "run e"])

    def test_results_of_different_commits_do_not_pass_together(self):
        self.answers(b=[0, "[fcc-cloud] ba9876543210 exit=0 (1 s in the cloud)", 0])
        self.assertEqual(self.go([entry("a"), entry("b")], "--final", "--run")[0], 96)
        self.assertEqual(self.go([entry("a"), entry("b")], "--final", "--run", env={"FCC_TEST_DOOR": "x"})[0], 96)
        self.assertEqual(self.go([entry("b")], "--final", "--run", env={"FCC_TEST_DOOR": "x"})[0], 96)

    def test_stop_reaches_the_dispatcher(self):
        self.answers(a=[0, None, 50])
        self.write([entry("a"), entry("b", ["a"])])
        with subprocess.Popen(self.command("--final", "--run"), stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                              env=self.environment()) as process:
            end = time.monotonic() + 20
            while not self.calls() and time.monotonic() < end:
                time.sleep(.05)
            process.send_signal(signal.SIGTERM)
            report = json.loads(process.communicate(timeout=40)[0])
        self.assertEqual(process.returncode, 130)
        self.assertEqual(self.statuses(report), {"a": "interrupted", "b": "not-started"})
        self.assertEqual(len(self.calls("term")), 1)

    def test_manifest_from_a_git_tree_is_refused(self):
        self.write([entry("a")])
        alias = self.tmp / "alias"
        alias.symlink_to(self.manifest)
        with self.assertRaises(ValueError):
            matrix.load(alias)
        inside = self.root / "deep" / "matrix.json"
        inside.parent.mkdir()
        inside.write_text(json.dumps({"tests": [entry("a")]}))
        link = self.tmp / "link.json"
        link.symlink_to(inside)
        hard = self.tmp / "hard.json"
        hard.hardlink_to(inside)
        for self.manifest in (inside, link, hard):
            done = subprocess.run(self.command("--final", "--run"), capture_output=True, text=True, env=self.environment())
            self.assertEqual((done.returncode, done.stdout), (2, ""))
            self.assertIn("hard links" if self.manifest == hard else "git working tree", done.stderr)
        self.assertEqual(self.calls(), [])

    def test_changed_paths_from_stdin(self):
        code, report, _ = self.go([entry("a"), entry("b")], "--changed0", stdin=b"src/a/x y\n\xc3\xa9\0other\xff\0")
        self.assertEqual((code, [test["name"] for test in report["tests"]], len(report["uncovered"])), (0, ["a"], 1))
        self.assertEqual(self.go([entry("a")], "--changed0", stdin=b"src/a\n")[0], 2)

    def test_everything_after_changed_is_a_path(self):
        for args in (("--changed", "src/a", "--run"), ("--changed=src/a", "--run"),
                     ("--changed", "src/a", "--run", "--final", "-j", "99", "--")):
            with self.subTest(args=args):
                code, report, _ = self.go([entry("a")], *args)
                self.assertEqual((code, report["mode"]), (0, "plan"))
                self.assertIn("--run", report["uncovered"])
        self.assertEqual(self.calls(), [])
        self.assertEqual(self.go([entry("a")], "--run", "--changed", "src/a")[1]["mode"], "run")
        self.assertEqual(len(self.calls()), 1)

    def test_second_result_after_a_long_line_is_seen(self):
        log, line = self.tmp / "long.log", "[fcc-cloud] 0123456789ab exit=0 ("
        log.write_text(line + "x" * 5000 + ")\n")
        self.assertEqual(matrix.judge(0, matrix.proof(log))[0], "passed")
        log.write_text(line + "x" * 5000 + ")\n" + line + "1 s)\n")
        self.assertEqual(matrix.judge(0, matrix.proof(log))[0], "unknown")

    def test_manifest_others_could_have_written_is_refused(self):
        self.write([entry("a")])
        for mode in (0o620, 0o602):
            self.manifest.chmod(mode)
            with self.subTest(mode=oct(mode)), self.assertRaisesRegex(ValueError, "others can write"):
                matrix.load(str(self.manifest))
        self.manifest.chmod(0o644)
        self.assertEqual(list(matrix.load(str(self.manifest))), ["a"])
        with mock.patch.object(matrix.os, "geteuid", return_value=os.geteuid() + 1), \
                self.assertRaisesRegex(ValueError, "of yours|exchange a folder"):
            matrix.load(str(self.manifest))
        above = self.tmp / "above"
        (above / "mine").mkdir(parents=True)
        inner = above / "mine" / "matrix.json"
        inner.write_bytes(self.manifest.read_bytes())
        inner.chmod(0o600)
        for mode, safe in ((0o775, False), (0o757, False), (0o1777, True), (0o755, True)):
            above.chmod(mode)
            with self.subTest(above=oct(mode)):
                if safe:
                    self.assertEqual(list(matrix.load(str(inner))), ["a"])
                else:
                    with self.assertRaisesRegex(ValueError, "exchange a folder"):
                        matrix.load(str(inner))
        pipe = self.tmp / "pipe"
        os.mkfifo(pipe)
        for other in (pipe, self.tmp):
            with self.subTest(other=other), self.assertRaisesRegex(ValueError, "regular file"):
                matrix.load(str(other))

    def test_result_for_another_commit_than_head_is_unknown(self):
        self.answers(a=[0, "[fcc-cloud] ba9876543210 exit=0 (1 s in the cloud)", 0])
        code, report, _ = self.go([entry("a"), entry("b", ["a"])], "--final", "--run")
        self.assertEqual((code, self.statuses(report)), (96, {"a": "unknown", "b": "blocked"}))
        self.assertEqual(report["head"], self.head)

    def test_head_that_moves_during_the_run_proves_nothing(self):
        (self.tmp / "act-run-a").write_text(
            "import subprocess\nsubprocess.run(['git', '-C', sys.argv[3], '-c', 'user.name=t', '-c', 'user.email=t@localhost',"
            " 'commit', '-q', '--allow-empty', '-m', 'y'], check=True)\n")
        for env in ({}, {"FCC_TEST_DOOR": "x"}):
            with self.subTest(env=env):
                (self.tmp / "fcc-worker").write_text(FAKE.replace(SHA, self.git("rev-parse", "HEAD")[:12]))
                code, _, notes = self.go([entry("a")], "--final", "--run", env=env)
                self.assertEqual(code, 96)
                self.assertIn("HEAD of ROOT has moved", notes)

    def test_each_start_is_bound_to_the_approved_commit(self):
        # Like cmd_check of fcc-cloud: it refuses another commit than the approved one.
        worker = self.tmp / "fcc-worker"
        worker.write_text(worker.read_text().replace('note("start")\n', """
import subprocess
now = subprocess.run(["git", "-C", sys.argv[3], "rev-parse", "HEAD"], capture_output=True, text=True).stdout.strip()
if os.environ.get("FCC_CLOUD_APPROVED_SHA", now) != now: sys.exit(96)
note("start")
"""))
        (self.tmp / "act-run-a").write_text(
            "subprocess.run(['git', '-C', sys.argv[3], '-c', 'user.name=t', '-c', 'user.email=t@localhost',"
            " 'commit', '-q', '--allow-empty', '-m', 'y'], check=True)\n")
        code, report, _ = self.go([entry("a"), entry("b", ["a"])], "--final", "--run")
        self.assertEqual((code, self.statuses(report)), (96, {"a": "passed", "b": "no-result"}))
        self.assertEqual([call[-1] for call in self.calls()], ["run a"])

    def test_dispatcher_gets_no_git_overrides(self):
        (self.tmp / "act-run-a").write_text(
            "(here / 'env').write_text(' '.join(name for name in os.environ if name.startswith('GIT_')))\n")
        foreign = {name: str(self.tmp / "elsewhere") for name in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR")}
        code, report, notes = self.go([entry("a")], "--final", "--run", env=foreign)
        self.assertEqual((code, report and report["head"]), (0, self.head), notes)
        self.assertEqual(set((self.tmp / "env").read_text().split()), {"GIT_CONFIG_GLOBAL", "GIT_CONFIG_SYSTEM"})

    def test_long_log_is_not_held_in_memory(self):
        loud = self.tmp / "loud"
        loud.write_text(f"""#!/usr/bin/env python3
import sys
for _ in range(64): sys.stderr.write("x" * (1 << 20))
print("[fcc-cloud] {SHA} exit=1 (not at the start of a line)", file=sys.stderr)
for _ in range(2): print("y" * 9000, file=sys.stderr)
print("[fcc-cloud] {SHA} exit=0 (1 s in the cloud)", file=sys.stderr)
""")
        loud.chmod(0o755)
        tracemalloc.start()
        self.addCleanup(tracemalloc.stop)
        with mock.patch.object(matrix, "WORKER", str(loud)):
            results = matrix.run(tests_of(entry("a")), ["a"], str(self.root), 1, self.tmp / "logs")
        self.assertEqual(results["a"]["status"], "passed")
        self.assertLess(tracemalloc.get_traced_memory()[1], 8 << 20)

    def test_root_without_a_commit_starts_nothing(self):
        self.root = self.tmp / "plain"
        self.root.mkdir()
        self.assertEqual(self.go([entry("a")], "--final", "--run", env={"GIT_CEILING_DIRECTORIES": str(self.tmp)})[:2], (2, None))
        self.assertEqual(self.calls(), [])

    def test_missing_log_is_no_result(self):
        for kind in ("out", "err"):
            with self.subTest(kind=kind):
                (self.tmp / "act-run-a").write_text(
                    f"import glob\nfor log in glob.glob(os.environ['TMPDIR'] + '/*/a.{kind}'): os.unlink(log)\n")
                code, report, notes = self.go([entry("a"), entry("b", ["a"])], "--final", "--run")
                self.assertEqual((code, self.statuses(report)), (96, {"a": "unknown", "b": "blocked"}))
                self.assertNotIn("Traceback", notes)

    def test_stop_starts_nothing_more(self):
        stop = []
        real = subprocess.Popen

        def start(*args, **more):
            stop.append(True)
            return real([sys.executable, "-c", "import time; time.sleep(30)"], **more)

        with mock.patch.object(matrix.subprocess, "Popen", start):
            results = matrix.run(tests_of(entry("a"), entry("b")), ["a", "b"], str(self.root), 2, self.tmp / "logs",
                                 lambda: bool(stop))
        self.assertEqual({name: result["status"] for name, result in results.items()},
                         {"a": "interrupted", "b": "not-started"})

    def test_wrong_use(self):
        for args in ((), ("--final", "--changed", "x"), ("--final", "-j", "0"), ("--final", "-j", "17"),
                     ("--final", "-d", str(self.tmp / "none")), ("--run", "--changed", "other"), ("--changed",),
                     ("--chang", "src/a"), ("--final", "--ru"), ("--example",)):
            with self.subTest(args=args):
                self.assertEqual(self.go([entry("a")], *args)[:2], (2, None))
        self.assertEqual(self.calls(), [])


if __name__ == "__main__":
    unittest.main()
