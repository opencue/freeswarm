"""Local-only board fixture: no real account, login, worker or network."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

board = Path(__file__).resolve().parents[1] / "bin/fcc_board.py"
with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp) / "workers"
    root.mkdir()
    env = dict(HOME=tmp, PATH=os.defpath, FCC_WORKER_DIR=str(root))

    def run(*options):
        report = subprocess.check_output([sys.executable, "-I", board, *options], env=env, text=True)
        assert "PRIVATE" not in report and "\x1b" not in report
        return report

    def worker(name, model, code=None, extra=""):
        job = root / name
        job.mkdir()
        (job / "meta").write_text(f"session=PRIVATE\ndir=/PRIVATE/shop\nmodel={model}\ntask_class=read\n{extra}")
        (job / "prompt.txt").write_text("PRIVATE")
        (job / "pid").write_text(str(os.getpid()))
        if code is not None:
            (job / "start.mark").touch()
            (job / "exit").write_text(str(code))
            os.utime(job / "start.mark", (100, 100))
            os.utime(job / "exit", (105, 105))
        return job

    assert not json.loads(run("--json"))["total"]
    done = worker("finished", "free/one", 0, "check_result=pass")
    (done / "out.json").write_text(
        '{"usage":{"input_tokens":10,"output_tokens":4}}\n'
        '{"type":"item.completed","item":{"type":"file_change","status":"completed","changes":[{"path":"PRIVATE"}]}}\n'
        '{"usage":{"input_tokens":12,"output_tokens":6}}\n{"broken"')
    worker("failed", "free/two", 1, "check_result=fail\nreason=write-failed")
    retry = worker("retried", "free/two", 0)
    (retry / "attempts.log").write_text("12:01 lane=fcc reason=failed\n12:02 lane=fcc reason=ok")
    worker("paid", "claude", 0, "account=codex:PRIVATE\ntask_class=debug")
    (worker("waiting", "free/three") / "queued").touch()
    worker("live", "free/three", extra="session=PRIVATE2")
    (root / "alias").symlink_to(done)
    flow = root / ".flows" / "sample"
    flow.mkdir(parents=True)
    (flow / "state.json").write_text(json.dumps({"mode": "graph", "jobs": {
        "PRIVATE": {"status": "blocked", "rescue": True}, "other": {"status": "done", "worker": "PRIVATE", "rescue": True}}}))

    data = json.loads(run("--json"))
    # Both unfinished records point to this test runner, not their detached worker.
    assert data["total"] == {"done": 3, "failed": 1, "uncertain": 2}
    assert len(data["groups"]) == 2 and data["flows"][0]["counts"] == {"done": 1, "blocked": 1}
    assert data["flows"][0]["rescued"] == 1 and "rescued:1" in run()
    assert data["flows"][0]["rescue_counts"] == {"blocked": 1, "done": 1} and "rescue[" in run()
    states = ("pending", "running", "failed", "done")
    jobs = {s: {"status": s, "rescue": True} for s in states}
    jobs["ordinary"] = {"status": "done"}
    (flow/"state.json").write_text(json.dumps({"mode": "graph", "jobs": jobs}))
    summary = json.loads(run("--json"))["flows"][0]
    assert summary["rescued"] == 1 and summary["rescue_counts"] == dict.fromkeys(states, 1)
    line = next(line for line in run().splitlines() if line.startswith("flow sample "))
    assert "rescued:1" in line
    assert set(line.split("rescue[")[1].split("]")[0].split()) == {"pending:1", "running:1", "failed:1"}
    ranks = {r["model"]: r for r in data["rankings"]}
    assert ranks["Codex"]["task_class"] == "debug" and ranks["mixed/retry"]["retries"] == 1
    assert ranks["free/one"]["tokens"] == 18 and ranks["free/one"]["edits"] == 1
    assert ranks["free/one"]["passed"] == 1 and ranks["free/one"]["mean_seconds"] == 5
    assert ranks["free/two"]["edit_errors"] == ranks["free/two"]["failed"] == 1
    assert data["rankings"][-1]["success_pct"] == 0 and not data["capacity"]["quota"]
    account = Path(tmp) / ".claude-accounts/PRIVATE"
    account.mkdir(parents=True)
    (account / ".credentials.json").write_text("{}")
    (root / ".quota-PRIVATE").write_text("ok 23")
    report = run()
    assert "shop #" in report and "claude 77%" in report
    with (flow/"state.json").open("wb") as stream:
        stream.truncate(17 * 1024 * 1024)
    assert json.loads(run("--json"))["flows"][0]["error"] == "checkpoint too large"
