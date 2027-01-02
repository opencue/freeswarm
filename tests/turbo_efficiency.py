"""Offline cloud efficiency summary fixtures."""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

CLI = Path(__file__).resolve().parents[1] / "bin" / "fcc_turbo_efficiency.py"
sys.path.insert(0, str(CLI.parent))
from fcc_turbo_efficiency import MAX_RECORD, human, summarize

FIRST = "USAGE messages=2 output=20 input=10 cache_write=30 cache_read=40"
SECOND = "USAGE messages=1 output=2 input=1 cache_write=3 cache_read=4"


def job(root, job_id, record, state=None, usage=(), queued=False):
    folder = root / job_id
    folder.mkdir()
    (folder / "job").write_text(record)
    (folder / "task").write_text("SECRET-PROMPT")
    if state:
        (folder / "state").write_text(state + "\n")
    if queued:
        (folder / "queued").touch()
    if usage:
        (folder / "usage").write_text("".join(line + "\n" for line in usage))


def run(*args):
    return subprocess.run([sys.executable, str(CLI), *args], capture_output=True, text=True)


with tempfile.TemporaryDirectory() as temp:
    root = Path(temp)
    empty = summarize(root / "missing", max_tokens=5)
    assert empty["jobs"] == 0 and empty["tokens"] is None and empty["success_rate"] is None
    assert empty["cost"] is None and empty["budgets"]["tokens"]["exceeded"] is None
    assert "unknown" in human(empty)

    head = "name=SECRET-NAME\nconfig=/home/SECRET-ACCOUNT\nmodel=sonnet\nstarted=100\n"
    # Two rounds; a launch that had to be tried again (two `started`, one session) is one attempt.
    done = "1231-000000-a-0001"
    job(root, done, head + "started=105\nstarted=110\nsession=SECRET-S1\nround=2\nsession=\nqueued_at=200\nstarted=200\n"
        "started=230\nsession=SECRET-S2\n", "done", [FIRST, SECOND])
    (root / done / "usage-sessions").write_text(f"SECRET-S1 {FIRST}\nSECRET-S2 {SECOND}\n")
    job(root, "1231-000000-b-0002", head + "started=120\nsession=x\n", "failed")
    job(root, "1231-000000-c-0003", head.replace("sonnet", "someone@example.com"), queued=True)
    job(root, "1231-000000-host-0004", "kind=host\nmodel=haiku\n")
    (root / ".usage-2026-12-31").write_text(
        f"sonnet {done} {FIRST[6:]}\n"                         # the same record as in the folder
        f"opus 1231-000000-gone-0005 {SECOND[6:]}\n"           # a cleaned job
        "opus not-an-id input=1\nbroken\n")

    report = summarize(root)
    assert report["jobs"] == 4 and report["test_records_skipped"] == 1
    assert report["states"]["done"] == report["states"]["failed"] == report["states"]["queued"] == 1
    assert report["states"]["unknown"] == 1 and report["success_rate"] == 0.5
    assert report["attempts"] == 3 and report["attempts_unknown_jobs"] == 1
    assert report["queue_latency_seconds"] == {"samples": 3, "mean": 20.0, "median": 20, "max": 30}
    assert report["tokens"] == {"input": 12, "output": 24, "cache_write": 36, "cache_read": 48, "total": 120}
    assert report["cached_units"] == 48
    assert report["tokens_per_successful_task"] == {
        "measured_tasks": 1, "input": 11, "output": 22, "cache_write": 33, "cache_read": 44, "total": 110}
    assert sorted(report["by_model"]) == ["opus", "sonnet", "unknown"]
    assert report["by_model"]["opus"]["attempts"] is None
    assert report["by_model"]["unknown"]["tokens"] is None
    assert report["budgets"] is None

    # A failed job without its report: the total is only a lower bound.
    budgets = summarize(root, max_tokens=1000, max_cached=10)["budgets"]
    assert budgets["tokens"]["exceeded"] is None and budgets["tokens"]["remaining"] is None
    assert budgets["cached_units"]["exceeded"] is True

    for args in (["--root", temp], ["--root", temp, "--json", "--max-tokens", "1"]):
        result = run(*args)
        assert result.returncode == 0, result.stderr
        for private in ("SECRET", "example.com", "1231-000000", temp):
            assert private not in result.stdout, private
    assert json.loads(result.stdout)["budgets"]["tokens"]["exceeded"] is True

with tempfile.TemporaryDirectory() as temp:
    job(Path(temp), "1231-000000-a-0001", "model=sonnet\nstarted=1\nstarted=2\nsession=x\n", "done", [FIRST])
    budget = summarize(temp, max_tokens=100)["budgets"]["tokens"]
    assert budget == {"limit": 100, "used": 100, "usage_complete": True, "remaining": 0, "exceeded": False}

with tempfile.TemporaryDirectory() as temp:
    root = Path(temp)
    same, host, check = "1231-000000-a-0001", "1231-000000-host-0004", "1231-000000-test-00aa-0004"
    job(root, same, "kind=job\nmodel=sonnet\nstarted=1\nstarted=2\nsession=x\nstarted=3\nsession=y\n", "done",
        [FIRST, FIRST])
    job(root, host, "kind=host\nmodel=haiku\n")
    # The books repeat the folder's two reports; tests and machines never count, with or without a folder.
    (root / ".usage-2026-12-30").write_text(f"sonnet {same} {FIRST[6:]}\n")
    (root / ".usage-2026-12-31").write_text("".join(f"sonnet {name} {FIRST[6:]}\n" for name in (
        same, host, check, "1231-000000-host-0009")))
    identities = root / same / "usage-sessions"
    identities.write_text(f"x {FIRST}\nx {FIRST}\n")
    assert summarize(root)["usage_complete_jobs"] == 0
    identities.write_text(f"x {FIRST}\ny {FIRST}\n")
    report = summarize(root)
    assert report["jobs"] == 1 and report["test_records_skipped"] == 1
    assert report["tokens"]["total"] == 200 and report["usage_complete_jobs"] == 1
    # A cleaned job keeps both attempts, also when they used the same.
    (root / ".usage-2026-12-31").write_text(f"sonnet 1231-000000-gone-0005 {SECOND[6:]}\n" * 2)
    assert summarize(root)["by_model"]["sonnet"]["tokens"]["total"] == 220

# Pipes, links and oversized files are not read, and what they hide is not counted as nothing.
def budget_of(root):
    return summarize(root, max_tokens=1000)["budgets"]["tokens"]


HEAD = "model=sonnet\nstarted=1\nstarted=2\nsession=x\n"
with tempfile.TemporaryDirectory() as temp:
    root = Path(temp)
    job(root, "1231-000000-a-0001", HEAD, "done", [FIRST])
    assert budget_of(root)["exceeded"] is False
    other = root / "1231-000000-b-0002"
    for name in ("job", "state", "usage", "usage-sessions"):
        job(root, other.name, HEAD, "done", [FIRST])
        (other / name).unlink(missing_ok=True)
        os.mkfifo(other / name)
        done = subprocess.run([sys.executable, str(CLI), "--root", temp], capture_output=True, timeout=20)
        assert done.returncode == 0, (name, done.stderr)
        shutil.rmtree(other)
    os.mkfifo(root / ".usage-2026-12-31")
    assert budget_of(root)["exceeded"] is None
    (root / ".usage-2026-12-31").unlink()
    (root / ".usage-2026-12-31").write_bytes(b"\n" * (MAX_RECORD + 1))
    assert budget_of(root)["exceeded"] is None
    for text in ("opus 1231-000000-gone-0005 input=\n", "broken\n", f"sonnet 1231-000000-a-0001 {FIRST[6:]}"):
        (root / ".usage-2026-12-31").write_text(text)
        assert budget_of(root)["exceeded"] is None, text
    (root / ".usage-2026-12-31").unlink()
    other.symlink_to(root / "1231-000000-a-0001")
    assert budget_of(root)["exceeded"] is None
    other.unlink()
    # A finished job with no readable or a cut-off record, or no session in it.
    for record in (None, "", "model=sonnet\nsess", "model=sonnet\n"):
        job(root, other.name, record or "", "done")
        if record is None:
            (other / "job").unlink()
        found = summarize(root, max_tokens=1000)
        assert found["attempts_unknown_jobs"] == 1 and found["budgets"]["tokens"]["remaining"] is None, record
        shutil.rmtree(other)

with tempfile.TemporaryDirectory() as temp:
    root = Path(temp)
    for number, model in enumerate(("/home/user/private", "sk-ant-abc123", "claude-sonnet-5-6", "opus[1m]")):
        job(root, f"1231-000000-a-000{number}", f"model={model}\n", queued=True)
    assert sorted(summarize(root)["by_model"]) == ["claude-sonnet-5-6", "opus[1m]", "unknown"]

with tempfile.TemporaryDirectory() as temp:
    root = Path(temp)
    job(root, "1231-000000-a-0001", "started=100\ntime=60\n")
    job(root, "1231-000000-b-0002", f"started={int(time.time())}\ntime=60\n")
    states = summarize(root)["states"]
    assert states["running"] == 1 and states["unknown"] == 1

assert run("--help").returncode == 0
assert run("--max-tokens", "-1").returncode == 2
