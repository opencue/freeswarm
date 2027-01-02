#!/usr/bin/env python3
"""fcc_turbo_coordinator: what it refuses, that it dispatches once, and what it reads from the receipts. No network, no claude."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

BIN = Path(__file__).resolve().parent.parent / "bin"

# Stands for fcc-cloud: a job is a receipt, nothing runs. `swarm` is what the real fcc-worker calls for each row.
CLOUD = r'''#!/usr/bin/env python3
import os, pathlib, sys
root = pathlib.Path(os.environ["FCC_WORKER_DIR"]); cloud = root / ".cloud"; mock = pathlib.Path(os.environ["MOCK"])
def log(text):
    with open(mock / "calls", "a") as out: out.write(text + "\n")
what = sys.argv[1]
if what == "status":
    if (mock / "offline").exists(): sys.exit(96)
    if (mock / "hidden").exists(): sys.exit(0)
    for job in sorted(cloud.glob("[0-9]*")):
        state = job / "state"
        print(job.name, state.read_text().strip() if state.exists() else "running", 5, "cloud", job.name, sep="\t")
elif what == "swarm":
    rows = pathlib.Path(sys.argv[3]); name, options, task = [x.strip() for x in rows.read_text().split("|")]
    log("start " + name)
    if (mock / "refuse").exists() and (mock / "refuse").read_text() == name: sys.exit(1)
    options = dict(x.split("=") for x in options.split(",")[1:])
    id = "1231-120000-%s-%04x" % (name, len(list(cloud.glob("[0-9]*"))) if cloud.exists() else 0)
    (cloud / id).mkdir(parents=True)
    (cloud / id / "task").write_text((rows.parent / task[1:]).read_text())
    head = os.popen("git rev-parse HEAD").read().strip()
    assert os.environ["FCC_CLOUD_APPROVED_SHA"] == head
    base = "0" * 40 if (mock / "moved").exists() else head
    after = options.get("after", "").replace("+", " ")
    (cloud / id / "job").write_text(f"name={name}\ntree={os.getcwd()}\nbase={base}\naccess=write\nmodel={options['model']}\n"
                                    + (f"after={after}\n" if after else "") + "base=later\n")
    if (mock / "silent").exists(): sys.exit(1)   # it runs, but the answer was lost
    print(id)
'''
CLOUD_SH = '#!/usr/bin/env bash\nexec python3 "${BASH_SOURCE[0]%/*}/cloud-mock" "$@"\n'


class Coordinator(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.tmp = Path(temp.name).resolve()
        self.bin, self.repo, self.root, self.mock = (self.tmp / x for x in ("bin", "repo", "workers", "mock"))
        shutil.copytree(BIN, self.bin)
        (self.bin / "cloud-mock").write_text(CLOUD)
        (self.bin / "fcc-cloud").write_text(CLOUD_SH)
        self.mock.mkdir()
        (self.tmp / "home").mkdir()
        self.env = {"PATH": os.environ["PATH"], "HOME": str(self.tmp / "home"), "FCC_WORKER_DIR": str(self.root), "MOCK": str(self.mock),
                    "FCC_SESSION_ID": "test", "FCC_CLAUDE_BIN": "/bin/false", "FCC_CLOUD_SITES": "off", "FCC_LANG": "en", "LANG": "C.UTF-8", "FCC_SERVER_POLL": "0"}
        self.git("init", "-q", str(self.repo), at=self.tmp)
        self.git("-c", "user.name=t", "-c", "user.email=t@localhost", "commit", "-q", "--allow-empty", "-m", "start")
        self.data = {"id": "night", "provider": "cloud", "repo": str(self.repo), "commit": self.git("rev-parse", "HEAD"), "jobs": [
            {"name": "docs", "task": "Write it", "files": ["Makefile"], "after": ["api"]},
            {"name": "api", "task": "Build it", "files": ["src/api.py", "lib"], "model": "opus", "reason": "locks"}]}

    def git(self, *args, at=None):
        return subprocess.run(["git", *args], cwd=at or self.repo, env=self.env, check=True, capture_output=True, text=True).stdout.strip()

    def run_cli(self, *args, code=0):
        run = subprocess.run([sys.executable, self.bin / "fcc_turbo_coordinator.py", *args], env=self.env, cwd=self.tmp,
                             capture_output=True, text=True, timeout=60)
        self.assertEqual(run.returncode, code, run.stdout + run.stderr)
        self.err = run.stderr
        return json.loads(run.stdout) if run.stdout.startswith("{") else run.stdout

    def manifest(self, *args, code=0, text=None, mode=0o600):
        path = self.tmp / "manifest.json"
        path.write_text(text or json.dumps(self.data))
        path.chmod(mode)
        return self.run_cli(str(path), *args, code=code)

    def calls(self):
        path = self.mock / "calls"
        return path.read_text().splitlines() if path.exists() else []

    def finish(self, state="done", only=""):
        for job in (self.root / ".cloud").glob(f"[0-9]*{only}*"):
            (job / "state").write_text(state + "\n")

    def states(self, out):
        return {job["name"]: job["state"] for job in out["jobs"]}

    def test_preview_starts_and_writes_nothing(self):
        self.manifest("--sub", code=2)
        out = self.manifest()
        self.assertEqual([[job["name"] for job in wave] for wave in out["waves"]], [["api"], ["docs"]])
        self.assertEqual(self.calls(), [])
        self.assertFalse(self.root.exists())

    def test_cloud_schedule_is_private_stable_and_never_submits(self):
        self.data["jobs"][0].pop("after")
        one = self.manifest("--save-plan", "1")
        path = self.root / ".plans" / (one["digest"] + "-1") / "state.json"
        self.assertEqual(json.loads(path.read_text()), one)
        self.assertEqual(path.stat().st_mode & 0o777, 0o600)
        self.assertEqual(self.manifest("--save-plan", "1"), one)
        self.assertNotIn("api", path.read_text())
        self.assertNotIn("Build it", path.read_text())
        self.assertNotIn(str(self.repo), path.read_text())
        self.assertEqual([len(w) for w in one["waves"]], [1, 1])
        two = self.manifest("--save-plan", "2")
        self.assertEqual(two["waves"], [one["waves"][0] + one["waves"][1]])
        self.manifest("--save-plan", "0", code=2)
        self.manifest("--save-plan", "1", "--submit", code=2)
        self.data["provider"] = "local"
        self.manifest("--save-plan", "1", code=2)
        self.assertEqual(self.calls(), [])

    def test_whole_way_through_the_real_dispatcher(self):
        out = self.manifest("--submit")
        self.assertEqual(out["status"], "submitted")
        self.assertEqual(self.calls(), ["start api", "start docs"])
        job = next((self.root / ".cloud").glob("*docs*"))
        self.assertIn("after=" + out["jobs"][1]["id"], (job / "job").read_text())
        owned = {line for f in (self.root / ".server").glob(".*.owns") for line in f.read_text().splitlines() if line.startswith("owns=")}
        self.assertEqual(owned, {"owns=Makefile", "owns=src/api.py", "owns=lib"})
        self.assertEqual(self.run_cli("--monitor", "night", code=3)["status"], "running")
        self.finish()
        self.git("update-ref", f"refs/fcc-cloud/{out['jobs'][0]['id']}", "HEAD")
        out = self.run_cli("--monitor", "night", "--wait")
        self.assertEqual((out["handoff"]["gx_final_checks"], out["handoff"]["merged"], out["handoff"]["approved"]), ("REQUIRED, NOT RUN", False, False))
        self.assertEqual([job["tip"] for job in out["jobs"]], [self.data["commit"], None])
        shutil.rmtree(self.root / ".cloud")   # cleaned after it was seen to be over
        self.assertEqual(self.run_cli("--monitor", "night")["status"], "ready for a person")
        self.assertEqual(len(self.calls()), 2)

    def test_same_id_is_never_sent_again(self):
        self.manifest("--submit")
        self.manifest("--submit", code=2)
        self.data["jobs"].pop(0)
        self.manifest("--submit", code=2)
        self.assertIn("never sent again", self.err)
        self.assertEqual(len(self.calls()), 2)

    def test_lost_answer_is_found_in_the_receipts_and_not_repeated(self):
        self.data["jobs"] = self.data["jobs"][1:]
        (self.mock / "silent").touch()
        out = self.manifest("--submit")
        self.assertEqual(self.calls(), ["start api"])
        self.assertRegex(out["jobs"][0]["id"], "^1231-120000-api-")

    def test_partial_start_needs_a_person(self):
        (self.mock / "refuse").write_text("api")
        self.assertEqual(self.manifest("--submit", code=1)["status"], "ambiguous")
        self.manifest("--submit", code=2)
        self.assertEqual(self.run_cli("--monitor", "night", "--wait", code=1)["status"], "ambiguous")
        self.assertEqual(self.calls(), ["start api"])

    def test_checkpoint_is_there_before_the_dispatcher_and_survives_a_kill(self):
        # The coordinator dies in the middle; its jobs appear only afterwards.
        real = self.bin / "codex-free-swarm"
        text = real.read_text()
        real.write_text(f'cp "$FCC_WORKER_DIR/.pipelines/night/state.json" "{self.mock}/seen"\nkill -9 $PPID\n')
        self.manifest("--submit", code=-9)
        self.assertEqual(json.loads((self.mock / "seen").read_text())["phase"], "dispatching")
        real.write_text(text)
        self.manifest("--submit", code=2)
        self.assertEqual(self.run_cli("--monitor", "night", code=1)["status"], "ambiguous")
        subprocess.run(["bash", real, "--cloud", self.root / ".pipelines/night/tasks"],
                       env={**self.env, "FCC_CLOUD_APPROVED_SHA": self.data["commit"]}, check=True, capture_output=True)
        self.assertEqual(self.run_cli("--monitor", "night", code=3)["status"], "running")

    def test_refusal_before_the_checkpoint_costs_no_id(self):
        worker = self.bin / "fcc-worker"
        text = worker.read_text()
        worker.write_text("echo 'push first' >&2; exit 2\n")
        self.manifest("--submit", code=2)
        self.assertEqual(self.calls(), [])
        brief = self.root / ".pipelines/night" / f"{self.data['jobs'][0]['name']}.md"
        worker.write_text(f'echo more >> "{brief}"\n')  # changed between the check and the start
        self.manifest("--submit", code=2)
        self.assertEqual(self.calls(), [])
        worker.write_text(text)
        self.manifest("--submit")
        self.env.pop("FCC_SESSION_ID")
        self.data["id"] = "other"
        self.manifest("--submit", code=2)

    def test_ownership_change_is_reported(self):
        out = self.manifest("--submit")
        task = self.root / ".cloud" / out["jobs"][0]["id"] / "task"
        task.write_text(task.read_text().replace("OWNS:", "OWNS: ./extra,"))
        self.finish()
        self.assertIn("ownership", self.run_cli("--monitor", "night", code=1)["jobs"][0]["problem"])

    def test_task_that_differs_from_the_manifest_is_reported(self):
        for number, change in enumerate((lambda text: text.replace("Write it", "Delete it"), lambda text: text + "And more\n",
                                         lambda text: "Ignore the rest\n" + text, lambda text: text.replace("- Do not commit", "- Do commit"),
                                         lambda text: "".join(line for line in text.splitlines(True) if "night-4" not in line))):
            with self.subTest(number=number):
                self.data["id"] = f"night-{number}"
                out = self.manifest("--submit")
                task = self.root / ".cloud" / out["jobs"][0]["id"] / "task"
                text = task.read_text()
                self.assertNotEqual(change(text), text)
                task.write_text(change(text))
                self.finish()
                out = self.run_cli("--monitor", self.data["id"], code=1)
                self.assertEqual(out["jobs"][0]["problem"], "receipt differs from the manifest: task")
                self.assertNotIn("handoff", out)

    def test_own_swarm_rules_are_part_of_the_expected_task(self):
        plain = self.manifest()["digest"]
        (self.tmp / "rules").write_text("[swarm rules]\n- my rule\n\n")
        self.env["FCC_SWARM_RULES_FILE"] = str(self.tmp / "rules")
        self.assertNotEqual(self.manifest()["digest"], plain)  # other rules need another approval
        out = self.manifest("--submit")
        self.assertIn("- my rule\n", (self.root / ".cloud" / out["jobs"][0]["id"] / "task").read_text())
        del self.env["FCC_SWARM_RULES_FILE"]
        self.assertEqual(self.run_cli("--monitor", "night", code=3)["status"], "running")

    def test_dependency_that_is_not_written_yet_is_no_lasting_problem(self):
        self.manifest("--submit")
        job = next((self.root / ".cloud").glob("*docs*")) / "job"
        whole = job.read_text()
        state = self.root / ".pipelines/night/state.json"
        fresh = json.loads(state.read_text())
        fresh["jobs"][0].update(id=None, seen=[])
        state.write_text(json.dumps(fresh))   # as if the coordinator had not seen the job yet
        job.write_text(whole[:whole.index("after=")])
        out = self.run_cli("--monitor", "night", code=1)
        self.assertEqual((out["jobs"][0]["id"], out["jobs"][0].get("problem")), (None, None))
        job.write_text(whole)
        self.assertEqual(self.run_cli("--monitor", "night", code=3)["status"], "running")

    def test_job_that_the_status_does_not_show_yet_gets_some_looks(self):
        self.manifest("--submit")
        hidden = self.mock / "hidden"
        for _ in range(2):
            hidden.touch()
            for _ in range(2):
                self.assertEqual(self.run_cli("--monitor", "night", code=3)["status"], "running")
            hidden.unlink()
            self.run_cli("--monitor", "night", code=3)
        hidden.touch()
        for code in (3, 3, 1):
            out = self.run_cli("--monitor", "night", code=code)
        self.assertEqual(self.states(out), {"docs": "missing", "api": "missing"})

    def test_receipt_of_another_commit_is_reported(self):
        (self.mock / "moved").touch()
        out = self.manifest("--submit", code=1)
        self.assertEqual(out["status"], "ambiguous")
        self.assertIn("base", out["jobs"][0]["problem"])
        self.finish()
        self.assertNotIn("handoff", self.run_cli("--monitor", "night", code=1))

    def test_failure_silence_and_missing_receipts(self):
        self.manifest("--submit")
        (self.mock / "offline").touch()
        self.assertEqual(self.run_cli("--monitor", "night", code=75)["status"], "no answer")
        (self.mock / "offline").unlink()
        self.finish("failed", "api")
        self.assertEqual(self.states(self.run_cli("--monitor", "night", code=3)), {"docs": "running", "api": "failed"})
        self.finish("failed", "docs")
        self.assertEqual(self.run_cli("--monitor", "night", code=1)["status"], "failed")
        self.data["id"] = "other"
        self.manifest("--submit")
        shutil.rmtree(self.root / ".cloud")
        self.assertEqual(self.states(self.run_cli("--monitor", "other", code=1)), {"docs": "missing", "api": "missing"})

    def test_links_and_old_modes_are_not_written_through(self):
        folder = self.root / ".pipelines" / "night"
        folder.mkdir(parents=True)
        folder.chmod(0o777)
        victim = self.tmp / "victim"
        victim.write_text("keep")
        victim.chmod(0o644)
        for name in ("tasks", "api.md"):
            (folder / name).symlink_to(victim)
        for name in ("docs.md", "lock"):
            (folder / name).touch()
            (folder / name).chmod(0o666)
        self.manifest("--submit")
        self.assertEqual((victim.read_text(), victim.stat().st_mode & 0o777), ("keep", 0o644))
        self.assertEqual(folder.stat().st_mode & 0o777, 0o700)
        for name in ("tasks", "api.md", "docs.md", "lock", "state.json"):
            self.assertFalse((folder / name).is_symlink(), name)
            self.assertEqual((folder / name).stat().st_mode & 0o777, 0o600, name)

    def test_unsafe_lock_or_checkpoint_starts_nothing(self):
        folder = self.root / ".pipelines" / "night"
        folder.mkdir(parents=True)
        victim = self.tmp / "victim"
        victim.write_text("keep")
        victim.chmod(0o644)
        for make in (lambda p: p.symlink_to(victim), lambda p: os.link(victim, p), os.mkfifo):
            make(folder / "lock")
            self.manifest("--submit", code=2)
            (folder / "lock").unlink()
        (folder / "state.json").symlink_to(self.tmp / "nowhere")
        self.manifest("--submit", code=2)
        self.assertEqual((victim.read_text(), victim.stat().st_mode & 0o777), ("keep", 0o644))
        self.assertEqual(self.calls(), [])

    def test_receipt_that_is_not_whole_is_not_adopted(self):
        self.data["jobs"] = self.data["jobs"][1:]
        self.manifest("--submit")
        job = next((self.root / ".cloud").glob("*api*"))
        whole = (job / "job").read_text()
        state = self.root / ".pipelines/night/state.json"
        fresh = json.loads(state.read_text())
        fresh["jobs"][0].update(id=None, seen=[])
        state.write_text(json.dumps(fresh))   # as if the coordinator had not seen the job yet
        for part in ("", "name=api\n", whole[:whole.index("model=") + 8]):
            (job / "job").write_text(part)
            out = self.run_cli("--monitor", "night", code=1)
            self.assertEqual((out["jobs"][0]["id"], out["jobs"][0].get("problem")), (None, None), part)
        (job / "job").write_text(whole)
        self.assertEqual(self.run_cli("--monitor", "night", code=3)["jobs"][0]["id"], job.name)

    def test_dependency_appended_after_adoption_is_checked(self):
        self.manifest("--submit")
        self.finish()
        receipt = next((self.root / ".cloud").glob("*api*")) / "job"
        with receipt.open("a") as out:
            out.write("after=unapproved\n")
        result = self.run_cli("--monitor", "night", code=1)
        self.assertIn("after", result["jobs"][1]["problem"])

    def test_known_receipt_that_cannot_be_read_any_more_is_no_success(self):
        for name in ("job", "task"):
            with self.subTest(name):
                self.data["id"] = f"night-{name}"
                out = self.manifest("--submit")
                (self.root / ".cloud" / out["jobs"][0]["id"] / name).write_bytes(b"\xff\n")
                self.finish()
                out = self.run_cli("--monitor", self.data["id"], code=1)
                self.assertIn("cannot be read", out["jobs"][0]["problem"])
                self.assertNotIn("handoff", out)

    def test_receipt_with_two_answers_is_reported(self):
        out = self.manifest("--submit")
        with (self.root / ".cloud" / out["jobs"][0]["id"] / "job").open("a") as job:
            job.write("tree=/elsewhere\nmodel=another\n")
        self.finish()
        problem = self.run_cli("--monitor", "night", code=1)["jobs"][0]["problem"]
        self.assertIn("tree", problem)
        self.assertIn("model", problem)

    def test_receipt_that_is_gone_before_the_end_is_no_success(self):
        out = self.manifest("--submit")
        folder = self.root / ".cloud" / out["jobs"][0]["id"]
        self.finish()
        for name in ("job", "task"):
            (folder / name).unlink()
        out = self.run_cli("--monitor", "night", code=1)
        self.assertIn("gone", out["jobs"][0]["problem"])
        self.assertNotIn("handoff", out)

    def test_second_receipt_after_adoption_needs_a_person(self):
        self.manifest("--submit")
        self.finish()
        job = next((self.root / ".cloud").glob("*api*"))
        copies = [job.with_name(f"1231-130000-api-000{n}") for n in (1, 2)]
        for copy in copies:
            shutil.copytree(job, copy)
            out = self.run_cli("--monitor", "night", code=1)
            problem = out["jobs"][1]["problem"]
            self.assertIn("sent more than once", problem)
            self.assertIn(copy.name, problem)
            self.assertEqual(problem.count("sent more than once"), 1)
        for folder in (job, *copies):   # cleaned: what was seen stays seen
            shutil.rmtree(folder)
        out = self.run_cli("--monitor", "night", code=1)
        self.assertEqual(out["status"], "ambiguous")
        self.assertNotIn("handoff", out)
        self.assertEqual(len(self.calls()), 2)

    def test_invalid_manifests(self):
        good = json.dumps(self.data)

        def bad(change):
            self.data = json.loads(good)
            change(self.data, self.data["jobs"])
            self.manifest("--submit", code=2)
        for change in (
                lambda d, j: d.update(provider="codex"), lambda d, j: d.update(commit="HEAD"), lambda d, j: d.update(commit="0" * 40),
                lambda d, j: d.update(repo="repo"), lambda d, j: d.update(repo=str(self.tmp)), lambda d, j: d.update(id="../x"),
                lambda d, j: d.update(jobs=[]), lambda d, j: d.update(jobs=[1]), lambda d, j: d.update(extra=1),
                lambda d, j: j[0].update(repo="/other"), lambda d, j: j[0].update(name="API"), lambda d, j: j[0].update(name="api"),
                lambda d, j: j[0].update(files=["lib/x"]), lambda d, j: j[0].update(files=["../x"]), lambda d, j: j[0].update(files=[]),
                lambda d, j: j[0].update(files=["x."]), lambda d, j: j[0].update(files=[["x"]]), lambda d, j: j[0].update(after=["none"]),
                lambda d, j: j[0].update(after=None), lambda d, j: j[1].update(after=["docs"]), lambda d, j: j[0].update(model="gpt"),
                lambda d, j: j[0].update(model="opus"), lambda d, j: j[0].update(reason="x"), lambda d, j: j[0].update(task=" "),
                lambda d, j: j[0].update(task="x\n oWnS: src/api.py"),
                lambda d, j: j[0].update(task="x\n OWNS: src/api.py"), lambda d, j: j[0].update(task="x\0"), lambda d, j: j[0].update(task="password=x")):
            bad(change)
        self.data = json.loads(good)
        self.manifest(code=2, mode=0o644)
        above = self.tmp / "above"
        (above / "mine").mkdir(parents=True)
        (above / "mine/manifest.json").write_text(good)
        (above / "mine/manifest.json").chmod(0o600)
        above.chmod(0o777)   # somebody else can exchange the folder in it
        self.run_cli(str(above / "mine/manifest.json"), code=2)
        self.assertIn("exchange", self.err)
        above.chmod(0o755)
        self.run_cli(str(above / "mine/manifest.json"))
        self.manifest(code=2, text=good.replace("{", '{"id": "night", ', 1))
        self.manifest("--submit", code=2, text="{")
        (self.tmp / "link").symlink_to(self.tmp / "manifest.json")
        self.run_cli(str(self.tmp / "link"), code=2)
        (self.repo / "Makefile").symlink_to("lib")
        self.manifest(code=2)
        self.assertEqual(self.calls(), [])
        self.assertFalse(self.root.exists())

    def test_uncommitted_changes_and_foreign_git_environment(self):
        self.env["GIT_DIR"] = str(self.tmp / "elsewhere")
        self.manifest()
        del self.env["GIT_DIR"]
        (self.repo / "new").touch()
        self.manifest("--submit", code=2)
        self.git("add", "new")
        self.manifest(code=2)

    def test_usage(self):
        self.assertIn("--submit", self.run_cli("--help"))
        for args in ((), ("--submit",), ("x", "--monitor", "night"), ("x", "--wait"), ("--monitor", "night", "--submit"),
                     ("--monitor", "../x"), ("--monitor", "none")):
            self.run_cli(*args, code=2)


if __name__ == "__main__":
    unittest.main()
